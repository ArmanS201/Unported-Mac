# engine-packager

Builds a "Game Porting Toolkit" engine that is interchangeable with Gcenx's
([Gcenx/game-porting-toolkit](https://github.com/Gcenx/game-porting-toolkit)): same
`Game Porting Toolkit.app`, same tarball, same Homebrew cask. The difference: you choose the
version of Apple's Game Porting Toolkit (D3DMetal) and the Wine set in `versions.env`.
It is the engine of the Unported app (`app/` folder of this repository).

## Updating to a new Game Porting Toolkit version

1. **Download the dmg** "Game Porting Toolkit X.Y" from
   https://developer.apple.com/download/all/?q=game%20porting (Apple account required)
   into `~/Downloads`.
2. **Quit Unported**, Steam and any game.
3. **Build** (about 15 minutes, plus the downloads the first time):
   ```
   ./build.sh ~/Downloads/Game_Porting_Toolkit_X.Y.dmg
   ```
4. **Check** (about 1 minute, a test window opens and closes):
   ```
   ./verify.sh
   ```
   It must end with `ALL CHECKS PASSED`.
5. **Install into Unported**, either from the app's welcome screen when it can't reach the
   releases (*Utiliser mon propre moteur…*, then pick the archive in `out/`), or with:
   ```
   ./install-in-app.sh
   ```
   An older engine with a different version number is kept in
   `~/Library/Application Support/Unported/Engine-<version>.backup` (`--restore` to go
   back to it); one with the same number is replaced without a copy.
6. Restart the app and test Steam and a game. On first launch, each Wine prefix is
   upgraded to the new Wine version.

### Source versions

The engine's sources are pinned in `versions.env`: two builds made a month apart give the
same engine. An update is a deliberate change to that file, never an accident.

| Part | Source | Rule |
|---|---|---|
| D3DMetal + Apple DLLs | the dmg given as argument | all of `redist/lib` |
| Wine | CrossOver sources (codeweavers.com) | `CX_VERSION` in `versions.env` (26.3.0) |
| Windows compiler | llvm-mingw (GitHub) | `LLVM_MINGW_TAG` in `versions.env` (20261104, clang 23.1.5) |
| Launcher, scripts, icon, x86_64 dylibs, GStreamer | Gcenx's Game Porting Toolkit release | `GCENX_TAG` in `versions.env` (Game-Porting-Toolkit-3.0-3), used as is |
| GStreamer headers | gstreamer.freedesktop.org | same version as Gcenx's GStreamer |
| wine-mono / wine-gecko | dl.winehq.org | versions this Wine asks for |
| Version name | dmg name | Gcenx format: `4.0-beta2`, `4.0`… (2nd argument to force one) |

To move to another version (a newer CrossOver, for example): edit its line in
`versions.env`, then run `./build.sh` and `./verify.sh` as above. `build.sh` discards what
it kept from the previous version itself (download, unpacked folder, build). To try a
version without editing the file: `CX_VERSION=26.4.0 ./build.sh ...`.

### When something breaks

- **`patch` fails**: CrossOver changed the patched code. Open the file in
  `~/Library/Caches/unported-engine/wine-src`, apply the idea of the patch by hand, then
  regenerate the `.patch`, or delete it if CrossOver already fixes the problem.
- **`bad SONAME in config.h`**: a Gcenx dylib was renamed. Add an
  `ac_cv_lib_soname_<lib>=` next to the freetype and gnutls ones in `build.sh`.
- **`verify.sh` fails on a DLL**: Apple added or removed a DLL. Update the
  `for m in d3d10 d3d11 …` list in `verify.sh`.
- **Endless GStreamer download**: the headers package (700 MB) comes from a server
  throttled to about 100 kB/s. It is only downloaded when
  `~/Library/Caches/unported-engine/gst-inc` does not exist. Another source:
  `brew fetch glib gstreamer` (without installing), then copy into `gst-inc` the contents
  of `include/glib-2.0`, `lib/glib-2.0/include` and `include/gstreamer-1.0` from both
  archives.
- **Build error**: see `~/Library/Caches/unported-engine/build/build.log`. To restart from
  a clean configuration, delete `~/Library/Caches/unported-engine/build/Makefile`.
- **Start from scratch**: delete `~/Library/Caches/unported-engine` (about 6 GB).

## Files

| File | Role |
|---|---|
| `build.sh` | full build, output in `out/` |
| `versions.env` | pinned versions of CrossOver, llvm-mingw and Gcenx's skeleton, read by `build.sh` |
| `verify.sh` | checks: Gcenx layout, dylibs, prefix, 64/32-bit, `winediag` errors (gnutls, freetype), D3D11/D3D12 through D3DMetal, TEB readable from JIT code, rendering on another process's window, with and without the Metal HUD |
| `install-in-app.sh` | installs the engine into Unported, with a backup and `--restore` |
| `install.sh` | Homebrew variant: replaces the `gcenx/wine/game-porting-toolkit` cask with ours (local tap `local/unported`) |
| `patches/` | patches to CrossOver's Wine sources (see below), LGPL-2.1-or-later like Wine (`NOTICE.txt`, `LICENSE-LGPL-2.1.txt`) |
| `test/*.c` | Windows test programs; `verify.sh` compiles them to `.exe` (with the llvm-mingw of `build.sh`) when they are missing or older than their source. The `.exe` files are not in Git |
| `test/d3dtest.c` | D3D11 test (120 frames presented) and D3D12 |
| `test/jitgstest.c` | reads the TEB through `%gs` from code generated at run time (patch 0006) |
| `test/xprocswap.c` | D3D11 swapchain created by one process on another process's window (patch 0007) |
| `test/hudswap.c` | same case, swapchain re-created 4 times with the Metal HUD on; `x` or `same` (patch 0008) |
| `out/` | `game-porting-toolkit-<version>.tar.xz` (+ `.sha256`, contains `Game Porting Toolkit.app`), `game-porting-toolkit.rb` (cask), `BUILDINFO.txt` |

## Technical choices

- **CrossOver's Wine**: D3DMetal needs hooks that only exist in the CodeWeavers branch
  (`macdrv_functions` in winemac, `libd3dshared` in ntdll, fake nvapi/nvngx DLLs). The
  CrossOver 26.3 sources give Wine 11.0, against Wine 7.7 in Gcenx 3.0-3. On Wine 7.7,
  D3DMetal 4.0 does not even load.
- **Patch 0001**: loads `lib/external/libd3dshared.dylib` without the
  `CX_APPLEGPTK_LIBD3DSHARED_PATH` variable that the CrossOver launcher sets.
- **Patch 0002**: D3DMetal crashes when winemac has no data for the window (child
  windows, notably the one of the Chromium/CEF GPU process, hence the Steam client). The
  patch then describes the window from its "client surface". It prevents the crash but is
  not enough to show the Steam client (see 0003).
- **Patch 0003**: brings back in kernelbase the `hack_append_command_line` mechanism
  (Proton's table) that the Wine 7.7 engines (Gcenx 3.0-3) had and CrossOver 26.3 no
  longer has. Single entry: `steamwebhelper.exe` gets `--no-sandbox --in-process-gpu
  --disable-gpu` (except the crashpad handler). Without it, the Steam window stays black:
  the CEF GPU process draws into a window of another process, which winemac cannot do
  ("DC for window of other process: not implemented"). Steam does not accept
  `-cef-in-process-gpu`, and `-cef-disable-gpu-compositing` is not enough. The other
  entries of the old table are not kept: on this engine, `--in-process-gpu` (with or
  without `--use-gl=swiftshader`, `--disable-gpu`) stops the Paradox Launcher window from
  initializing ("Main window did not initialize properly"). Only add an entry after
  checking it.
- **Patch 0004**: `NtQueryDirectoryObject` (Unix side of ntdll) reads its BOOLEAN
  arguments as a single byte. PE code compiled by llvm-mingw writes `restart` (5th
  argument, on the stack) with a `movb` and leaves random high bytes, while clang on macOS
  assumes the argument is extended to 32 bits (`testl %r8d`). `restart` therefore looked
  true, the enumeration of `\DosDevices` never advanced and `GetLogicalDrives()` looped
  forever. Symptom: Steam stuck on "Logging in…" (WMI query `Win32_DiskPartition` during
  sign-in, `Schedule init returned 22` repeated in `connection_log.txt`). Only this
  function is changed: the other syscalls with a BOOLEAN in 5th or 6th position already
  read it as one byte.
- **Patch 0005**: mountmgr (DiskArbitration) only gives a drive letter to removable
  volumes mounted under `/Volumes/` (USB drives, DMGs opened from the Finder). macOS also
  reports Xcode simulator runtimes, cryptexes and images mounted elsewhere (under
  `/private/tmp`, for example) as removable; each became a drive in every prefix, and the
  links stayed after unmounting.
- **`nvapi.dll`**: Wine 11 looks for the builtin version of `nvapi64.dll` under the name
  `nvapi.dll` (trace `find_builtin_dll looking for "nvapi.dll"`), while Apple only ships
  `nvapi64.dll`. Without a `nvapi.dll` copy (+ `nvapi.so` link), nvapi64 does not
  initialize, D3DMetal clears `NGXCore\FullPath` and games grey out DLSS. `build.sh` adds
  both files; Unported also repairs engines already installed (`MetalFXDLSS.swift`).
- **Patch 0006**: declares to Rosetta, as a "non-native code region", the executable
  memory that programs allocate themselves (JIT code of Mono, .NET, V8…), which CrossOver
  only does for PE modules (CW HACK 22434). On macOS, `%gs` does not point to the TEB:
  Rosetta only resolves `%gs:` accesses against the TEB in declared regions; elsewhere
  only the fields Wine copies work (0x30, 0x58, 0x60, 0x1780). Mono's JIT reads
  `gs:[0x68]` (last error code) inline after each `SetLastError=true` P/Invoke: it got a
  random value, so `Marshal.GetLastWin32Error()` was wrong in every Unity/Mono game. Known
  symptom: Cities: Skylines II stopped at startup ("IOException: Success", end of a
  `FindNextFile` enumeration never recognized). Reproduced outside the game with 9 bytes
  of code in a `VirtualAlloc` page and with the game's `mono-2.0-bdwgc.dll`;
  `test/jitgstest.exe` checks it on every `verify.sh`. Known limit: a declared region
  cannot be removed (same behavior as CrossOver for an unloaded DLL).
- **Patch 0007**: shows a D3D swapchain created by one process on another process's
  window. This is what the GPU process of Chromium and Electron does when DirectComposition
  is missing (the case under Wine): it creates its D3D11 swapchain directly on the main
  process's window. D3DMetal then drew into a Metal layer of the GPU process, in a view
  that belongs to no Cocoa window: nothing appeared, with no error (white Paradox Launcher
  window, GeoGuessr). Now the drawing process publishes its layer tree in a `CAContext` and
  sends the identifier to the window's owner (`WM_MACDRV_HOST_REMOTE_LAYER`), which shows
  it through a `CALayerHost` in a client surface of its own, placed by win32u like any D3D
  surface. This is the mechanism browsers use on macOS; `CAContext` and `CALayerHost` are
  private QuartzCore classes. The published layer follows the swapchain's size, the only
  size the drawing process knows. Checked on screen with the Paradox Launcher;
  `test/xprocswap.exe` checks on every `verify.sh` that the owner receives the request
  (0 requests on 4.0-beta2, 1 with the patch). Limits: a window capture made without
  screen recording permission does not show content from another process (macOS hides
  it), so this test cannot check pixels; only the "another process's window" case is
  handled, not a child window created in the GPU process (Chromium's older scheme, still
  worked around for Steam by patch 0003).
- **Patch 0008**: removes Apple's Metal HUD from layers that belong to no Cocoa window
  (those of patch 0007). With `MTL_HUD_ENABLED=1`, which Unported sets by default in the
  whole Steam prefix, the HUD crashes the main thread of a process that draws into such a
  layer: a block sent to the main queue jumps to address 0. A 40-line Cocoa program
  reproduces it without Wine. Under Wine, that thread's signal handler never returns,
  every `OnMainThread()` waits forever and the GPU process freezes when it creates its
  next swapchain: the Paradox Launcher only showed a frame every 20 s, with the GPU
  process at 90-190 % CPU. The patch sets Apple's documented `developerHUDProperties`
  property with `mode` = `none` on those layers; games, whose layer is in a real window,
  keep the HUD. Launcher measured after the fix with the Steam prefix settings: 120 frames
  per second, GPU process at 4 %. `test/hudswap.exe x` (swapchain re-created 4 times on
  another process's window, HUD on) checks it on every `verify.sh`: stuck at the 2nd
  round without the patch, 4 rounds with it.
- **Gcenx compatibility**: `wine64` and `wine64-preloader` are aliases of `wine`
  (Wine 11 has no preloader on macOS anymore). Gcenx's cask and the app expect these names.
- **Vulkan**: enabled (CrossOver requires it), through the `libMoltenVK` of Gcenx's
  GStreamer.
- The work folder is outside the Desktop (`~/Library/Caches/unported-engine`): iCloud sync
  adds attributes that break `codesign`.

## Use outside the app

Unpack the archive first (`tar -xJf out/game-porting-toolkit-<version>.tar.xz`), then:

```
WINEPREFIX=~/my-prefix "Game Porting Toolkit.app/Contents/Resources/wine/bin/wine64" winecfg
```
D3DMetal variables: `D3DM_SUPPORT_DXR`, `ROSETTA_ADVERTISE_AVX`, `D3DM_ENABLE_METALFX`,
`D3DM_MTL4`, `D3DM_MAX_FPS`, `MTL_HUD_ENABLED=1` (see Apple's Read Me).

## Publishing an engine

The app looks for engines in this project's GitHub releases. To publish one, after
`verify.sh` has passed, create a release (tag `engine-<version>`, e.g. `engine-4.0-beta3`)
with both files of `out/` attached, unchanged:

- `game-porting-toolkit-<version>.tar.xz`
- `game-porting-toolkit-<version>.tar.xz.sha256`

`game-porting-toolkit.rb` (Homebrew cask) already points to that release; it is optional. The
build compiles neutral paths into the engine (`/build/...`, `/opt/wine`) and stops if the
assembled engine still contains the path of your home, work or project folder, so the
archive doesn't reveal your user name or folders.

The engine carries the licenses of what it bundles and the exact sources used, in
`Contents/Resources/licenses` (`THIRD-PARTY-NOTICES.txt`, Wine's `COPYING.LIB`, `SOURCES.txt`).
Wine is LGPL: mention in the release notes that its source is the CrossOver archive and the
patches listed in `SOURCES.txt`. Apple's files (D3DMetal, `libd3dshared.dylib`, the redist
`.so`) are shipped unmodified, with Apple's own signature.

The app ignores an archive without its `.sha256`, refuses one whose checksum doesn't match,
and offers the newest version as an update. Apple's license allows distributing the engine
for non-commercial purposes only: no paid download, donation or advertising tied to it.
