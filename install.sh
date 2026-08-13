#!/usr/bin/env bash
#
# Install / remove the AMS2 AGS Eyefinity shim.
#
#   ./install.sh             install (idempotent)
#   ./install.sh --status    show current state
#   ./install.sh --remove    restore the stock AMD DLL
#
# Re-run install after any AMS2 update or Steam "verify integrity of game
# files" - both restore the stock amd_ags_x64.dll and undo the shim.
#
# Overrides (both optional):
#   GAME_DIR=/path/to/Automobilista 2
#   PROTON_DIR=/path/to/proton-build      (the dir containing files/lib/...)

set -euo pipefail

APPID=1066890
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHIM="$HERE/amd_ags_x64.dll"

STEAM_ROOT="${STEAM_ROOT:-$HOME/.local/share/Steam}"
[[ -d "$STEAM_ROOT" ]] || STEAM_ROOT="$HOME/.steam/root"

die() { echo "error: $*" >&2; exit 1; }

# ---------------------------------------------------------------- game dir --
# Steam spreads games over several libraries; read them out of
# libraryfolders.vdf rather than assuming the default one.
steam_libraries() {
    echo "$STEAM_ROOT"
    local vdf="$STEAM_ROOT/steamapps/libraryfolders.vdf"
    [[ -f "$vdf" ]] && grep -oP '"path"\s+"\K[^"]+' "$vdf" 2>/dev/null || true
}

find_game_dir() {
    [[ -n "${GAME_DIR:-}" ]] && { echo "$GAME_DIR"; return; }
    local lib manifest installdir
    while read -r lib; do
        [[ -n "$lib" ]] || continue
        manifest="$lib/steamapps/appmanifest_$APPID.acf"
        [[ -f "$manifest" ]] || continue
        installdir=$(grep -oP '"installdir"\s+"\K[^"]+' "$manifest" | head -1)
        [[ -n "$installdir" ]] || continue
        [[ -d "$lib/steamapps/common/$installdir" ]] || continue
        echo "$lib/steamapps/common/$installdir"
        return
    done < <(steam_libraries)
}

# ------------------------------------------------------------- proton dir --
# The shim forwards every other AGS export to a copy of Wine's builtin, so we
# need a builtin amd_ags_x64.dll. Prefer the Proton actually mapped to AMS2;
# any recent build works, since that DLL is a self-contained PE.
proton_from_mapping() {
    local cfg="$STEAM_ROOT/config/config.vdf"
    [[ -f "$cfg" ]] || return 0
    python3 - "$cfg" "$APPID" <<'PY' 2>/dev/null || true
import re, sys
cfg, appid = sys.argv[1], sys.argv[2]
s = open(cfg, encoding='utf-8', errors='replace').read()
i = s.find('"CompatToolMapping"')
if i < 0:
    raise SystemExit
seg, depth, end = s[i:], 0, 0
for j, c in enumerate(seg):
    if c == '{':
        depth += 1
    elif c == '}':
        depth -= 1
        if depth == 0:
            end = j
            break
for m in re.finditer(r'"(\d+)"\s*\{([^}]*)\}', seg[:end]):
    if m.group(1) == appid:
        name = re.search(r'"name"\s+"([^"]*)"', m.group(2))
        if name:
            print(name.group(1))
PY
}

find_proton_dir() {
    [[ -n "${PROTON_DIR:-}" ]] && { echo "$PROTON_DIR"; return; }

    local name lib d
    name=$(proton_from_mapping)

    # Custom tools live in compatibilitytools.d under the mapping name.
    if [[ -n "$name" ]]; then
        for d in "$STEAM_ROOT/compatibilitytools.d/$name" \
                 "$HOME/.steam/root/compatibilitytools.d/$name"; do
            [[ -f "$d/files/lib/wine/x86_64-windows/amd_ags_x64.dll" ]] && { echo "$d"; return; }
        done
    fi

    # Otherwise (or if that mapping is a Valve Proton like "proton_11", whose
    # directory name differs from the mapping key) fall back to the newest
    # builtin we can find anywhere.
    while read -r lib; do
        [[ -n "$lib" ]] || continue
        find "$lib/steamapps/common" "$STEAM_ROOT/compatibilitytools.d" \
             "$HOME/.steam/root/compatibilitytools.d" \
             -maxdepth 6 -path "*/files/lib/wine/x86_64-windows/amd_ags_x64.dll" \
             -printf '%T@ %p\n' 2>/dev/null
    done < <(steam_libraries) | sort -rn | head -1 | cut -d' ' -f2- | \
        sed 's|/files/lib/wine/x86_64-windows/amd_ags_x64.dll$||'
}

# -------------------------------------------------------------------- main --
GAME="$(find_game_dir)"
[[ -n "$GAME" && -d "$GAME" ]] || die "could not locate the AMS2 install (set GAME_DIR=)"

case "${1:-}" in
--status)
    echo "game:   $GAME"
    if [[ -f "$GAME/amd_ags_x64.dll.amdorig" ]]; then
        echo "state:  SHIM INSTALLED"
        [[ -f "$GAME/ams2_triples.ini" ]] && { echo "config:"; sed 's/^/        /' "$GAME/ams2_triples.ini"; }
        [[ -f "$GAME/ams2_triples.log" ]] && { echo "last log lines:"; tail -4 "$GAME/ams2_triples.log" | sed 's/^/        /'; }
    else
        echo "state:  not installed (stock amd_ags_x64.dll in place)"
    fi
    exit 0
    ;;
--remove)
    if [[ -f "$GAME/amd_ags_x64.dll.amdorig" ]]; then
        mv -f "$GAME/amd_ags_x64.dll.amdorig" "$GAME/amd_ags_x64.dll"
        echo "restored stock amd_ags_x64.dll"
    else
        echo "no backup found; use Steam -> Verify integrity of game files" >&2
    fi
    rm -f "$GAME/ams2_ags_real.dll" "$GAME/ams2_triples.ini" "$GAME/ams2_triples.log"
    echo "shim removed. Drop WINEDLLOVERRIDES=\"amd_ags_x64=n,b\" from the launch options."
    exit 0
    ;;
esac

[[ -f "$SHIM" ]] || die "$SHIM not built - run 'make' first"

PROTON="$(find_proton_dir)"
[[ -n "$PROTON" ]] || die "could not locate a Proton build with a builtin amd_ags_x64.dll (set PROTON_DIR=)"
WINE_AGS="$PROTON/files/lib/wine/x86_64-windows/amd_ags_x64.dll"
[[ -f "$WINE_AGS" ]] || die "no builtin AGS at $WINE_AGS"

echo "game:   $GAME"
echo "proton: $PROTON"

# Preserve the stock AMD DLL exactly once, so re-running never captures the
# shim itself as the "original".
if [[ ! -f "$GAME/amd_ags_x64.dll.amdorig" ]]; then
    cp -a "$GAME/amd_ags_x64.dll" "$GAME/amd_ags_x64.dll.amdorig"
    echo "backed up stock amd_ags_x64.dll -> amd_ags_x64.dll.amdorig"
fi

install -m644 "$WINE_AGS" "$GAME/ams2_ags_real.dll"
install -m644 "$SHIM"     "$GAME/amd_ags_x64.dll"

if [[ ! -f "$GAME/ams2_triples.ini" ]]; then
    cat > "$GAME/ams2_triples.ini" <<'INI'
[triples]
; Monitor grid reported to AMS2 as an Eyefinity SLS topology.
; Defaults describe 3 panels side by side at 2560x1440 -> 7680x1440.
NumDisplays=3
GridWidth=3
GridHeight=1
ScreenWidth=2560
ScreenHeight=1440
; Zero-based index of the centre panel (AMS2 treats it as primary).
Preferred=1
; 1 only if you want bezel-compensated reporting.
BezelComp=0
; Writes ams2_triples.log next to the DLL. Set 0 once it works.
Log=1
INI
    echo "wrote default ams2_triples.ini"
fi

cat <<EOF

installed.

Steam launch options must contain the DLL override, or Wine keeps preferring
its own builtin and the shim is never loaded:

  WINEDLLOVERRIDES="amd_ags_x64=n,b" %command%

Then set the in-game FOV to the CENTRE panel's horizontal FOV:

  fov = 2 * atan((panel_width / 2) / eye_distance)
EOF
