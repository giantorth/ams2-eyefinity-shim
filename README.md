# ams2-eyefinity-shim

Makes **Automobilista 2** use real triple-screen rendering under Proton/Wine on
AMD. Without it AMS2 falls back to one stretched wide view regardless of what
`triplescreensettings.xml` says.

## Why

AMS2 decides whether triples exist by calling `agsGetEyefinityConfigInfo` in
`amd_ags_x64.dll`. On Windows that reads the Eyefinity layout via
`atiadlxx.dll`, which doesn't exist under Proton — so Wine's builtin returns
success with `iSLSActive = 0`, and the game correctly believes there are no
triples. `AllowTripleScreen` is written from that result, so editing it by hand
does nothing.

## How it works

AMS2 statically imports 15 functions from `amd_ags_x64.dll`, so the shim ships
as a replacement for that file in the game folder and is loaded in place of
Wine's builtin via the `WINEDLLOVERRIDES` native override below. Fourteen of
those imports are **PE export forwarders** pointing at `ams2_ags_real.dll`, a
copy of Wine's builtin installed alongside — forwarders preserve the original
signatures at the loader level, so `agsInit` and the DX11 extension calls behave
exactly as they already did and the shim needs no ABI knowledge of them. Only
`agsGetEyefinityConfigInfo` is actually implemented: it reports an SLS topology
built from `ams2_triples.ini` (grid dimensions, panel size, per-display rects
and grid coordinates), handling the two-pass call pattern the game uses — first
with a null buffer to learn the display count, then again to fill it.

The two struct layouts that call depends on aren't published in any header AMS2
ships, so they were recovered from disassembly and cross-checked between AMD's
DLL and Wine's builtin, which agree. `src/shim.c` documents the derivation and
carries compile-time size assertions, so a wrong layout fails the build instead
of corrupting the caller's stack.

## Install

Needs `mingw-w64`.

```sh
make
./install.sh
```

Then add to the Steam launch options — without it Wine prefers its own builtin
and the shim never loads:

```
WINEDLLOVERRIDES="amd_ags_x64=n,b" %command%
```

Other targets: `make status`, `make uninstall`.

Re-run `./install.sh` after an AMS2 update or Steam *Verify integrity* — both
restore the stock DLL.

## Config

`ams2_triples.ini`, written next to the DLL. Defaults describe 3× 2560×1440:

```ini
[triples]
NumDisplays=3
GridWidth=3
GridHeight=1
ScreenWidth=2560
ScreenHeight=1440
Preferred=1     ; zero-based index of the centre panel
BezelComp=0
Log=1           ; writes ams2_triples.log; set 0 once working
```

## Verify

`AllowTripleScreen` in `triplescreensettings.xml` flips to `true`. It's
game-owned and `false` even in pristine defaults, so that's the real
confirmation. `ams2_triples.log` shows what was reported.

## FOV

Triples change what the FOV number means, so your old single-wide value will be
far too wide. Use the centre panel's horizontal FOV:

```
fov = 2 * atan((panel_width / 2) / eye_distance)
```

68.3 cm panels at 62.0 cm → **57.7°**. The slider is horizontal; FOV is global
per camera type (the per-car saved values are seat positions).

## Scope

Specific to AMS2's use of the AGS 5.x Eyefinity API. 