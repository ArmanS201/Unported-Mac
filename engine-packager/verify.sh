#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Verify a built "Game Porting Toolkit.app": layout, dylib resolution, wine prefix
# creation, 64/32-bit execution, and D3D11/D3D12 running through D3DMetal.
# Usage: ./verify.sh [path/to/Game Porting Toolkit.app | archive.tar.xz]
#        (default: newest out/game-porting-toolkit-*.tar.xz)
set -uo pipefail
HERE=${0:A:h}
APP=${1:-$(ls -t $HERE/out/game-porting-toolkit-*.tar.xz 2>/dev/null | head -1)}
if [[ $APP == *.tar.xz ]]; then
    XTMP=$(mktemp -d /tmp/unported-verify-app.XXXX); trap 'rm -rf $XTMP' EXIT
    tar -xJf $APP -C $XTMP; APP="$XTMP/Game Porting Toolkit.app"
fi
R="$APP/Contents/Resources/wine"
FAIL=0
pass() { print -P "%F{green}PASS%f $*"; }
fail() { print -P "%F{red}FAIL%f $*"; FAIL=1; }
check() { local d=$1; shift; if eval "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi; }

print "== Layout (Gcenx-compatible)"
check "Cocoa launcher"            "[[ -x '$APP/Contents/MacOS/wine' ]]"
check "start/bin/winehelp"        "[[ -x '$APP/Contents/Resources/start/bin/winehelp' ]]"
check "wine64 entry point"        "[[ -x '$R/bin/wine64' && -x '$R/bin/wineserver' ]]"
check "D3DMetal.framework"        "[[ -d '$R/lib/external/D3DMetal.framework' && -f '$R/lib/external/libd3dshared.dylib' ]]"
check "nvapi builtin (nvapi.dll)"  "[[ -f '$R/lib/wine/x86_64-windows/nvapi.dll' && -e '$R/lib/wine/x86_64-unix/nvapi.so' ]]"
for m in d3d10 d3d11 d3d12 dxgi nvapi64 nvngx; do
    check "$m.so -> libd3dshared"  "[[ \$(readlink '$R/lib/wine/x86_64-unix/$m.so') == ../../external/libd3dshared.dylib && -e '$R/lib/wine/x86_64-unix/$m.so' ]]"
    check "$m.dll from GPTK"       "[[ -f '$R/lib/wine/x86_64-windows/$m.dll' ]]"
done
check "GStreamer.framework"       "[[ -d '$R/lib/GStreamer.framework/Libraries' ]]"
check "wine-mono / wine-gecko"    "ls '$R/share/wine/mono'/wine-mono-* && ls '$R/share/wine/gecko'/wine-gecko-*x86_64"

print "== Mach-O dependency resolution"
python3 - "$R" <<'EOF' && pass "all @rpath/@loader_path deps resolve" || fail "unresolved dylib deps (see above)"
import os, subprocess, sys
root = sys.argv[1]; bad = 0
for d, _, files in os.walk(os.path.join(root, "lib/wine/x86_64-unix")):
    for f in files:
        p = os.path.join(d, f); real = os.path.realpath(p); here = os.path.dirname(p)
        out = subprocess.run(["otool", "-l", p], capture_output=True, text=True).stdout.split("\n")
        rpaths = [l.split()[1] for i, l in enumerate(out) if l.strip().startswith("path ") and "LC_RPATH" in out[i-2]]
        rpaths = [r.replace("@loader_path", os.path.dirname(real) if "external" in real else here) for r in rpaths]
        for l in subprocess.run(["otool", "-L", p], capture_output=True, text=True).stdout.split("\n")[1:]:
            dep = l.strip().split(" (")[0]
            if dep.startswith("@rpath/"):
                if not any(os.path.exists(os.path.join(r, dep[7:])) for r in rpaths + [os.path.dirname(real)]):
                    print("  unresolved:", f, dep); bad += 1
sys.exit(1 if bad else 0)
EOF

print "== Test programs"
# The .exe are not in Git: built here from test/*.c with the llvm-mingw of build.sh,
# again whenever a source is newer than its .exe.
MINGW_CC=${WORK:-$HOME/Library/Caches/unported-engine}/llvm-mingw/bin/x86_64-w64-mingw32-clang
typeset -A TEST_LIBS=(
    d3dtest   "-ld3d11 -ld3d12 -ldxgi -lgdi32 -luser32 -ldxguid"
    hudswap   "-ld3d11 -ldxgi -luser32 -ldxguid"
    xprocswap "-ld3d11 -ldxgi -luser32 -ldxguid"
    jitgstest ""
)
for t in ${(k)TEST_LIBS}; do
    src=$HERE/test/$t.c exe=$HERE/test/$t.exe
    [[ -f $exe && ! $src -nt $exe ]] && continue
    [[ -x $MINGW_CC ]] || { fail "$t.exe missing and no llvm-mingw ($MINGW_CC): run ./build.sh first"; continue; }
    opt=-O2; [[ $t == jitgstest ]] && opt=-O1
    check "build $t.exe" "'$MINGW_CC' $opt '$src' -o '$exe' ${TEST_LIBS[$t]}"
done

print "== Runtime"
export WINEPREFIX=$(mktemp -d /tmp/unported-verify.XXXX) WINEDEBUG=-all,err+winediag
W="$R/bin/wine64"
"$W" wineboot -i >/dev/null 2>&1; "$R/bin/wineserver" -w
check "prefix created"            "[[ -f '$WINEPREFIX/system.reg' && -d '$WINEPREFIX/drive_c/windows/system32' ]]"
print "   $("$W" --version)"
check "64-bit cmd.exe"            "'$W' cmd /c echo ok | grep -q ok"
check "32-bit (wow64) cmd.exe"    "'$W' 'C:\\windows\\syswow64\\cmd.exe' /c echo ok | grep -q ok"
check "nvapi64/nvngx in system32" "[[ -f '$WINEPREFIX/drive_c/windows/system32/nvngx.dll' && -f '$WINEPREFIX/drive_c/windows/system32/nvapi64.dll' ]]"
LOG=$WINEPREFIX/d3dtest.log
DYLD_PRINT_LIBRARIES=1 "$W" "$HERE/test/d3dtest.exe" > $LOG 2>&1
grep -E '^(DXGI|D3D11|D3D12|RESULT)' $LOG | sed 's/^/   /'
"$W" cmd /c echo ok > $WINEPREFIX/diag.log 2>&1
check "no winediag errors (gnutls, freetype...)" "! grep -E 'err:winediag' $LOG $WINEPREFIX/diag.log"
grep -h 'err:winediag' $LOG $WINEPREFIX/diag.log | sort -u | sed 's/^/   /'
check "D3D11 + D3D12 smoke test"  "grep -q 'RESULT: PASS' $LOG"
check "D3DMetal.framework loaded"  "grep -q 'D3DMetal.framework/Versions/A/D3DMetal' $LOG"
check "adapter is D3DMetal's"     "grep -q 'DXGI adapter: AMD Compatibility Mode' $LOG"
# JIT code (Mono, .NET, V8...) must see the TEB through %gs like PE modules do (patch 0006)
JITLOG=$WINEPREFIX/jitgstest.log
"$W" "$HERE/test/jitgstest.exe" > $JITLOG 2>&1
grep -E 'WRONG|^RESULT' $JITLOG | sed 's/^/   /'
check "TEB readable from JIT code (Unity/Mono last error)" "grep -q 'RESULT: PASS' $JITLOG"
# A swapchain created on a window of another process must reach that window (patch 0007:
# Chromium/Electron GPU processes). The trace proves the owner was asked to show the
# renderer's layer; what is on screen cannot be checked from here.
XPLOG=$WINEPREFIX/xprocswap.log
WINEDEBUG=-all,trace+macdrv "$W" "$HERE/test/xprocswap.exe" > $XPLOG 2>&1
grep -E '^(CHILD|RESULT)' $XPLOG | sed 's/^/   /'
check "swapchain on another process' window" "grep -q 'RESULT: PASS' $XPLOG && grep -q 'host_remote_layer hwnd' $XPLOG"
# Same case, swapchain re-created with Apple's Metal HUD on (patch 0008): the HUD used to
# crash the main thread of the rendering process, which then froze (white or frozen
# window in Chromium/Electron apps). The test's watchdog turns a freeze into HANG.
HUDLOG=$WINEPREFIX/hudswap.log
MTL_HUD_ENABLED=1 "$W" "$HERE/test/hudswap.exe" x > $HUDLOG 2>&1
grep -E '^(HANG|RESULT)' $HUDLOG | sed 's/^/   /'
check "re-created swapchain with the Metal HUD on" "grep -q 'RESULT: PASS' $HUDLOG"
"$R/bin/wineserver" -k 2>/dev/null; rm -rf $WINEPREFIX

(( FAIL )) && { print -P "%F{red}VERIFY FAILED%f"; exit 1; }
print -P "%F{green}ALL CHECKS PASSED%f"
