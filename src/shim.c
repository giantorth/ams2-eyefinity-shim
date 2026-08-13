/*
 * amd_ags_x64.dll shim for Automobilista 2 under Proton/Wine on AMD.
 *
 * Why this exists
 * ---------------
 * AMS2 (AMS2.exe / AMS2AVX.exe) statically imports agsInit + agsGetEyefinityConfigInfo
 * from amd_ags_x64.dll and decides whether to enable true triple-screen rendering from
 * the AGSEyefinityInfo it gets back.
 *
 * On Windows, AMD's real amd_ags_x64.dll answers that by dynamically loading
 * atiadlxx.dll and calling ADL2_Display_SLSMapConfig_Get. Under Proton there is no
 * atiadlxx.dll, and Wine's builtin amd_ags_x64 implements the call as:
 *     *numDisplaysInfo = <total displays>;
 *     memset(eyefinityInfo, 0, 24);
 *     memset(displaysInfo, 0, numDisplays * 44);
 *     return AGS_SUCCESS;
 * i.e. it SUCCEEDS but reports iSLSActive = 0. AMS2 trusts that and logs
 * "Found %d displays - not usable for triple screen", then falls back to one
 * stretched wide view.
 *
 * This shim forwards every other AGS export to a copy of Wine's builtin
 * (ams2_ags_real.dll) and replaces only agsGetEyefinityConfigInfo with a
 * synthesized Eyefinity SLS topology describing the real monitor layout.
 *
 * Struct layouts below were derived from the binaries, not from a header:
 *   - AMD's shipped amd_ags_x64.dll: caller display array stride = 0x2c (44),
 *     eyefinity zero-fill = 3 QWORDs (24), 5 args (rcx,edx,r8,r9,stack).
 *   - Wine's builtin: zeroes 24 bytes of eyefinityInfo, memsets
 *     numDisplays * 0x2c of displaysInfo. Two independent binaries agree.
 */

#include <windows.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

/* ---- AGS types (AGS 5.1.x, sizes verified against both binaries) ---- */

typedef struct AGSRect
{
    int iXOffset;
    int iYOffset;
    int iWidth;
    int iHeight;
} AGSRect;

typedef struct AGSEyefinityInfo
{
    int iSLSActive;               /* 0x00 */
    int iSLSGridWidth;            /* 0x04 */
    int iSLSGridHeight;           /* 0x08 */
    int iSLSWidth;                /* 0x0c */
    int iSLSHeight;               /* 0x10 */
    int iBezelCompensatedDisplay; /* 0x14 */
} AGSEyefinityInfo;               /* 0x18 = 24 */

typedef struct AGSDisplayInfo
{
    int     iGridXCoord;        /* 0x00 */
    int     iGridYCoord;        /* 0x04 */
    AGSRect displayRect;        /* 0x08 */
    AGSRect displayRectVisible; /* 0x18 */
    int     iPreferredDisplay;  /* 0x28 */
} AGSDisplayInfo;               /* 0x2c = 44 */

/* Compile-time guard: if these ever stop matching the binaries, fail loudly
 * rather than silently corrupting the caller's stack. */
typedef char ags_size_check_eyefinity[(sizeof(AGSEyefinityInfo) == 24) ? 1 : -1];
typedef char ags_size_check_display  [(sizeof(AGSDisplayInfo)   == 44) ? 1 : -1];

/* AGSReturnCode: 6 == AGS_ADL_FAILURE in the shipped DLL, which pins the enum. */
#define AGS_SUCCESS 0

#define MAX_DISPLAYS 16

/* ---- Configuration ---- */

static int g_loaded      = 0;
static int g_numDisplays = 3;
static int g_gridWidth   = 3;
static int g_gridHeight  = 1;
static int g_screenW     = 2560;
static int g_screenH     = 1440;
static int g_preferred   = 1;   /* index of the centre panel */
static int g_bezelComp   = 0;
static int g_logging     = 1;

static char g_iniPath[MAX_PATH];
static char g_logPath[MAX_PATH];

static void shim_log(const char *fmt, ...)
{
    va_list ap;
    FILE *f;

    if (!g_logging)
        return;

    f = fopen(g_logPath, "a");
    if (!f)
        return;

    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

/* Build a path to <dir of this DLL>/<name>. The game's CWD is not reliably the
 * install dir, so anchor on the module rather than on GetCurrentDirectory. */
static void path_beside_module(HMODULE mod, const char *name, char *out)
{
    char *slash;

    out[0] = '\0';
    if (!GetModuleFileNameA(mod, out, MAX_PATH))
        return;

    slash = strrchr(out, '\\');
    if (slash)
        slash[1] = '\0';
    else
        out[0] = '\0';

    strncat(out, name, MAX_PATH - strlen(out) - 1);
}

static void load_config(void)
{
    if (g_loaded)
        return;
    g_loaded = 1;

    g_numDisplays = GetPrivateProfileIntA("triples", "NumDisplays",  g_numDisplays, g_iniPath);
    g_gridWidth   = GetPrivateProfileIntA("triples", "GridWidth",    g_gridWidth,   g_iniPath);
    g_gridHeight  = GetPrivateProfileIntA("triples", "GridHeight",   g_gridHeight,  g_iniPath);
    g_screenW     = GetPrivateProfileIntA("triples", "ScreenWidth",  g_screenW,     g_iniPath);
    g_screenH     = GetPrivateProfileIntA("triples", "ScreenHeight", g_screenH,     g_iniPath);
    g_preferred   = GetPrivateProfileIntA("triples", "Preferred",    g_preferred,   g_iniPath);
    g_bezelComp   = GetPrivateProfileIntA("triples", "BezelComp",    g_bezelComp,   g_iniPath);
    g_logging     = GetPrivateProfileIntA("triples", "Log",          g_logging,     g_iniPath);

    if (g_numDisplays < 1)            g_numDisplays = 1;
    if (g_numDisplays > MAX_DISPLAYS) g_numDisplays = MAX_DISPLAYS;
    if (g_gridWidth   < 1)            g_gridWidth   = 1;
    if (g_gridHeight  < 1)            g_gridHeight  = 1;

    shim_log("[ags-shim] config: %d displays, grid %dx%d, panel %dx%d, preferred %d, bezelComp %d",
             g_numDisplays, g_gridWidth, g_gridHeight, g_screenW, g_screenH,
             g_preferred, g_bezelComp);
}

/* ---- The one call we actually override ---- */

int agsGetEyefinityConfigInfo(void *context,
                              int deviceIndex,
                              AGSEyefinityInfo *eyefinityInfo,
                              int *numDisplaysInfo,
                              AGSDisplayInfo *displaysInfo)
{
    int i;

    load_config();

    shim_log("[ags-shim] agsGetEyefinityConfigInfo(ctx=%p, dev=%d, eyefinity=%p, num=%p, displays=%p)",
             context, deviceIndex, (void *)eyefinityInfo, (void *)numDisplaysInfo,
             (void *)displaysInfo);

    /* The game uses the standard two-pass pattern: first call with
     * displaysInfo == NULL to learn the count, then again with a buffer. */
    if (numDisplaysInfo)
        *numDisplaysInfo = g_numDisplays;

    if (eyefinityInfo)
    {
        eyefinityInfo->iSLSActive               = 1;
        eyefinityInfo->iSLSGridWidth            = g_gridWidth;
        eyefinityInfo->iSLSGridHeight           = g_gridHeight;
        eyefinityInfo->iSLSWidth                = g_screenW * g_gridWidth;
        eyefinityInfo->iSLSHeight               = g_screenH * g_gridHeight;
        eyefinityInfo->iBezelCompensatedDisplay = g_bezelComp;
    }

    if (displaysInfo)
    {
        for (i = 0; i < g_numDisplays; i++)
        {
            AGSDisplayInfo *d = &displaysInfo[i];
            int gx = i % g_gridWidth;
            int gy = i / g_gridWidth;

            d->iGridXCoord = gx;
            d->iGridYCoord = gy;

            d->displayRect.iXOffset = gx * g_screenW;
            d->displayRect.iYOffset = gy * g_screenH;
            d->displayRect.iWidth   = g_screenW;
            d->displayRect.iHeight  = g_screenH;

            /* No bezel compensation, so the visible rect is the full rect. */
            d->displayRectVisible = d->displayRect;

            d->iPreferredDisplay = (i == g_preferred) ? 1 : 0;
        }
    }

    shim_log("[ags-shim] -> reported SLS %dx%d (grid %dx%d), %d displays, AGS_SUCCESS",
             g_screenW * g_gridWidth, g_screenH * g_gridHeight,
             g_gridWidth, g_gridHeight, g_numDisplays);

    return AGS_SUCCESS;
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    (void)reserved;

    if (reason == DLL_PROCESS_ATTACH)
    {
        DisableThreadLibraryCalls(inst);
        path_beside_module(inst, "ams2_triples.ini", g_iniPath);
        path_beside_module(inst, "ams2_triples.log", g_logPath);
    }

    return TRUE;
}
