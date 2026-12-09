#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build "Game Porting Toolkit.app" (same layout as Gcenx's game-porting-toolkit
# releases) from:
#   - Apple's GPTK dmg (D3DMetal + redist dlls)
#   - CodeWeavers' CrossOver wine sources (newest wine carrying the D3DMetal hooks)
#   - a Gcenx GPTK release (GCENX_TAG), used only as runtime skeleton
#     (Cocoa launcher, start scripts, icon, x86_64 dylibs, GStreamer.framework)
#
# Usage: ./build.sh /path/to/Game_Porting_Toolkit_X.Y_beta_Z.dmg [version-label]
# Versions: versions.env. Env overrides: CX_VERSION, LLVM_MINGW_TAG, GCENX_TAG, GST_VERSION, WORK, JOBS, CASK_URL
set -euo pipefail

HERE=${0:A:h}
GPTK_DMG=${1:?usage: build.sh <gptk.dmg> [version-label]}
# work dir outside Desktop/Documents: iCloud sync would upload ~6 GB and add xattrs that break codesign
WORK=${WORK:-$HOME/Library/Caches/unported-engine}
OUT=$HERE/out
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}
mkdir -p $WORK/dl $OUT
log() { print -P "%F{cyan}==> $*%f"; }

# ---------------------------------------------------------------- versions
# Pinned in versions.env (an update is a deliberate edit there); env vars override.
source $HERE/versions.env
# The downloads and their unpacked trees are cached under fixed names: when a version
# changes, drop what came from the old one, or the old one would be reused silently.
STAMP=$WORK/versions.stamp
if [[ -f $STAMP ]]; then
    source $STAMP
    if [[ $stamp_cx != $CX_VERSION ]]; then
        log "CrossOver $stamp_cx -> $CX_VERSION: dropping cached sources and build"
        rm -rf $WORK/dl/cx.tar.gz $WORK/wine-src $WORK/build
    fi
    if [[ $stamp_llvm != $LLVM_MINGW_TAG ]]; then
        log "llvm-mingw $stamp_llvm -> $LLVM_MINGW_TAG: dropping cached compiler and build"
        rm -rf $WORK/dl/llvm-mingw.tar.xz $WORK/llvm-mingw $WORK/build
    fi
    if [[ $stamp_gcenx != $GCENX_TAG ]]; then
        log "Gcenx $stamp_gcenx -> $GCENX_TAG: dropping cached skeleton"
        rm -rf $WORK/dl/gcenx.tar.xz $WORK/skel
    fi
fi
print "stamp_cx=$CX_VERSION\nstamp_llvm=$LLVM_MINGW_TAG\nstamp_gcenx=$GCENX_TAG" > $STAMP
log "CrossOver sources $CX_VERSION, llvm-mingw $LLVM_MINGW_TAG, Gcenx skeleton $GCENX_TAG"

# ---------------------------------------------------------------- host tools
for f in bison flex pkgconf gettext freetype gnutls sdl2-compat; do
    brew list --formula $f >/dev/null 2>&1 || brew install $f
done
BREW=$(brew --prefix)
export PATH="$BREW/opt/bison/bin:$BREW/opt/flex/bin:$BREW/opt/gettext/bin:$PATH:$WORK/llvm-mingw/bin"

# ---------------------------------------------------------------- GPTK redist
log "Extracting D3DMetal from $GPTK_DMG"
MNT1=$(hdiutil attach -nobrowse -readonly "$GPTK_DMG" | awk -F'\t' '/\/Volumes\//{print $NF}')
EVAL_DMG=$(ls "$MNT1"/Evaluation*.dmg)
# Gcenx naming: "4.0-beta2", "4.0", ...
GPTK_LABEL=${2:-$(basename "$EVAL_DMG" .dmg | sed -E 's/.*games //; s/ beta /-beta/; s/ /-/g')}
MNT2=$(hdiutil attach -nobrowse -readonly "$EVAL_DMG" | awk -F'\t' '/\/Volumes\//{print $NF}')
rm -rf $WORK/redist && ditto "$MNT2/redist" $WORK/redist
ditto "$MNT2/License.rtf" $WORK/redist/License.rtf
hdiutil detach -quiet "$MNT2"; hdiutil detach -quiet "$MNT1"
log "GPTK version label: $GPTK_LABEL"

# ---------------------------------------------------------------- downloads
cd $WORK/dl
dl() { [[ -s $2 ]] && return 0; curl -fL --retry 5 --retry-all-errors -C - -o $2.part "$1" && mv -f $2.part $2; }
dl https://media.codeweavers.com/pub/crossover/source/crossover-sources-$CX_VERSION.tar.gz cx.tar.gz
dl https://github.com/mstorsjo/llvm-mingw/releases/download/$LLVM_MINGW_TAG/llvm-mingw-$LLVM_MINGW_TAG-ucrt-macos-universal.tar.xz llvm-mingw.tar.xz
[[ -s gcenx.tar.xz ]] || gh release download $GCENX_TAG -R Gcenx/game-porting-toolkit -p '*.tar.xz' -O gcenx.tar.xz

cd $WORK
[[ -d llvm-mingw ]] || { mkdir llvm-mingw && tar -xJf dl/llvm-mingw.tar.xz -C llvm-mingw --strip-components 1; }
if [[ ! -d skel ]]; then
    log "Unpacking Gcenx skeleton"
    mkdir skel && tar -xJf dl/gcenx.tar.xz -C skel
fi
SKEL="$WORK/skel/Game Porting Toolkit.app"
SKLIB="$SKEL/Contents/Resources/wine/lib"
# GStreamer headers must match the GStreamer.framework shipped in the skeleton
GST_VERSION=${GST_VERSION:-$(plutil -extract CFBundleShortVersionString raw "$SKLIB/GStreamer.framework/Versions/1.0/Resources/Info.plist" | cut -d. -f1-3)}
log "GStreamer $GST_VERSION (from Gcenx skeleton)"
# The devel pkg is ~700 MB on a slow, throttled server: only fetched when gst-inc is missing.
# Any GStreamer 1.x + GLib header set works in its place (see README, "When something breaks").
if [[ ! -d gst-inc ]]; then
    dl https://gstreamer.freedesktop.org/data/pkg/osx/$GST_VERSION/gstreamer-1.0-devel-$GST_VERSION-universal.pkg dl/gst-devel.pkg
    log "Collecting GStreamer headers"
    rm -rf gst-pkg; pkgutil --expand-full dl/gst-devel.pkg gst-pkg >/dev/null
    mkdir gst-inc
    for h in gst-pkg/*.pkg/Payload/Headers; do ditto "$h" gst-inc; done
    rm -rf gst-pkg
fi

# ---------------------------------------------------------------- wine sources
SRC=$WORK/wine-src
if [[ ! -f $SRC/.patched ]]; then
    log "Unpacking CrossOver wine"
    rm -rf $SRC cx && mkdir cx && tar -xzf dl/cx.tar.gz -C cx sources/wine
    mv cx/sources/wine $SRC && rm -rf cx
    for p in $HERE/patches/*.patch(N); do log "patch $p:t"; patch -d $SRC -p1 < $p; done
    touch $SRC/.patched
fi

# ---------------------------------------------------------------- configure/build
# x86_64 dylibs to link against (same ones that get bundled)
DEPS=$WORK/deps; rm -rf $DEPS; mkdir -p $DEPS
rsync -a --exclude /wine --exclude /external "$SKLIB/" $DEPS/
GSTLIB=$DEPS/GStreamer.framework/Versions/1.0/lib
# CrossOver wine requires Vulkan: use the x86_64 MoltenVK shipped inside GStreamer.framework
ln -sf GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib $DEPS/libMoltenVK.dylib
# Paths compiled into the binaries must not reveal the builder's machine (the engine is
# published): sources are seen as /build/..., the install prefix is /opt/wine (Wine finds
# its files relative to its own binaries; the prefix is only a fallback), and the linker
# drops the work folder from the object paths it records.
PREFIX=/opt/wine
BUILD=$WORK/build; DESTDIR_ROOT=$WORK/destdir; STAGE=$DESTDIR_ROOT$PREFIX
NEUTRAL="-ffile-prefix-map=$WORK=/build"
CONFIG_ID="prefix=$PREFIX;neutral-paths-v1"
export MACOSX_DEPLOYMENT_TARGET=14.0
export CC="/usr/bin/clang -arch x86_64" CXX="/usr/bin/clang++ -arch x86_64" OBJC="/usr/bin/clang -arch x86_64"
export CFLAGS="-O2 $NEUTRAL -Wno-incompatible-function-pointer-types -Wno-deprecated-declarations"
export CROSSCFLAGS="-O2 $NEUTRAL -Wno-error=incompatible-pointer-types -Wno-error=int-conversion"
export LDFLAGS="-L$DEPS -Wl,-oso_prefix,$WORK/ -Wl,-rpath,@loader_path/../../ -Wl,-rpath,@loader_path/../../external"
export PKG_CONFIG_LIBDIR=/nonexistent
export FREETYPE_CFLAGS="-I$BREW/include/freetype2" FREETYPE_LIBS="-L$DEPS -lfreetype"
export GNUTLS_CFLAGS="-I$BREW/include" GNUTLS_LIBS="-L$DEPS -lgnutls"
export SDL2_CFLAGS="-I$BREW/include/SDL2" SDL2_LIBS="-L$DEPS -lSDL2"
export GSTREAMER_CFLAGS="-I$WORK/gst-inc" \
       GSTREAMER_LIBS="-L$GSTLIB -Wl,-rpath,@loader_path/../../GStreamer.framework/Libraries -lgstvideo-1.0 -lgstaudio-1.0 -lgsttag-1.0 -lgstbase-1.0 -lgstreamer-1.0 -lgobject-2.0 -lglib-2.0 -lintl"

# A build tree configured with other paths or flags is thrown away, not reused.
[[ -f $BUILD/.config_id && $(<$BUILD/.config_id) == $CONFIG_ID ]] || rm -rf $BUILD
mkdir -p $BUILD && cd $BUILD
if [[ ! -f Makefile ]]; then
    log "Configuring wine"
    # Gcenx dylibs have slash-less install ids, which configure's soname parser
    # mangles: give it the sonames explicitly (same ones Gcenx's builds dlopen)
    export ac_cv_lib_soname_freetype=$(basename $(readlink -f $DEPS/libfreetype.dylib))
    export ac_cv_lib_soname_gnutls=$(basename $(readlink -f $DEPS/libgnutls.dylib))
    $SRC/configure --build=x86_64-apple-darwin --host=x86_64-apple-darwin \
        --prefix=$PREFIX --enable-archs=i386,x86_64 \
        --disable-tests --disable-winedbg --disable-winemenubuilder \
        --without-alsa --without-capi --with-coreaudio --with-cups --without-dbus \
        --without-ffmpeg --without-fontconfig --with-freetype --without-gettext --without-gettextpo \
        --without-gphoto --with-gnutls --without-gssapi --with-gstreamer --without-inotify \
        --without-krb5 --with-mingw --without-netapi --with-opencl --without-opengl --without-oss \
        --with-pcap --with-pthread --without-pulse --without-sane --with-sdl --without-udev \
        --without-usb --without-v4l2 --with-vulkan --without-wayland --without-x \
        > configure.log 2>&1 || { tail -30 configure.log; exit 1; }
    grep -E '^configure: (WARNING|error)' configure.log || true
    print -r -- $CONFIG_ID > .config_id
fi
if grep -E '^#define SONAME_.*(compatibility|[[:space:]]lib)' include/config.h; then
    print "bad SONAME in config.h"; rm -f Makefile; exit 1
fi
log "Building wine ($JOBS jobs)"
# Gcenx dylibs have leaf install names; sfnt2fon (run by make from $BUILD) finds freetype via cwd
ln -sf $DEPS/libfreetype.6.dylib $BUILD/libfreetype.dylib
make -j$JOBS > build.log 2>&1 || { grep -E 'error:|\*\*\*' build.log | grep -v Wno-error | head -30 || true; exit 1; }
rm -rf $DESTDIR_ROOT; make install-lib DESTDIR=$DESTDIR_ROOT > install.log 2>&1


# ---------------------------------------------------------------- assemble app
# assemble/sign/pack outside $OUT: iCloud-synced folders (Desktop) add FinderInfo xattrs that break codesign
APP="$WORK/app/Game Porting Toolkit.app"
log "Assembling $APP"
rm -rf "$WORK/app"; mkdir -p "$APP/Contents/Resources/wine"
ditto "$SKEL/Contents/MacOS" "$APP/Contents/MacOS"
ditto "$SKEL/Contents/Resources/start" "$APP/Contents/Resources/start"
cp "$SKEL/Contents/Resources/gptk.icns" "$SKEL/Contents/PkgInfo" "$APP/Contents/Resources/" 2>/dev/null || true
mv "$APP/Contents/Resources/PkgInfo" "$APP/Contents/PkgInfo"
R="$APP/Contents/Resources/wine"
ditto $STAGE/bin $R/bin; ditto $STAGE/lib $R/lib; ditto $STAGE/share/wine $R/share/wine
rm -rf $R/share/wine/{mono,gecko}
# Gcenx launcher, start scripts and cask expect wine64 / wine64-preloader / wineserver
# (wine 11 on macOS has no preloader anymore: wine64-preloader is an alias of wine)
ln -sf wine $R/bin/wine64
ln -sf wine $R/bin/wine64-preloader
# runtime dylibs + GStreamer from the skeleton
ditto $DEPS $R/lib
# D3DMetal: lib/external + override wine's d3d dlls (as Gcenx does)
ditto $WORK/redist/lib/external $R/lib/external
for d in x86_64-unix x86_64-windows; do
    for f in $WORK/redist/lib/wine/$d/*(N); do rm -f $R/lib/wine/$d/$f:t; cp -a $f $R/lib/wine/$d/; done
done
# MetalFX (DLSS -> MetalFX) files in place, like Gcenx. D3DMetal only uses them with
# D3DM_ENABLE_METALFX=1, which the Unported app sets (MetalFXDLSS.swift).
ln -sf ../../external/libd3dshared.dylib $R/lib/wine/x86_64-unix/nvngx.so
cp $R/lib/wine/x86_64-windows/nvngx-on-metalfx.dll $R/lib/wine/x86_64-windows/nvngx.dll
# Wine 11 looks up the builtin of nvapi64.dll under the name nvapi.dll. Without it nvapi64
# fails to initialise, D3DMetal deletes NGXCore\FullPath and games grey DLSS out.
cp $R/lib/wine/x86_64-windows/nvapi64.dll $R/lib/wine/x86_64-windows/nvapi.dll
ln -sf ../../external/libd3dshared.dylib $R/lib/wine/x86_64-unix/nvapi.so
# wine-mono / wine-gecko matching this wine
MONO=$(sed -nE 's/#define MONO_VERSION "(.*)"/\1/p' $SRC/dlls/appwiz.cpl/addons.c)
GECKO=$(sed -nE 's/#define GECKO_VERSION "(.*)"/\1/p' $SRC/dlls/appwiz.cpl/addons.c)
mkdir -p $R/share/wine/mono $R/share/wine/gecko
cd $WORK/dl
dl https://dl.winehq.org/wine/wine-mono/$MONO/wine-mono-$MONO-x86.tar.xz mono-$MONO.tar.xz
for a in x86 x86_64; do dl https://dl.winehq.org/wine/wine-gecko/$GECKO/wine-gecko-$GECKO-$a.tar.xz gecko-$GECKO-$a.tar.xz; done
tar -xJf mono-$MONO.tar.xz -C $R/share/wine/mono
for a in x86 x86_64; do tar -xJf gecko-$GECKO-$a.tar.xz -C $R/share/wine/gecko; done
# Info.plist
cp "$SKEL/Contents/Info.plist" "$APP/Contents/Info.plist"
for k in CFBundleShortVersionString CFBundleVersion; do plutil -replace $k -string "$GPTK_LABEL" "$APP/Contents/Info.plist"; done
cp $WORK/redist/License.rtf "$APP/Contents/Resources/D3DMetal-License.rtf"
# Licenses and sources of everything else in the engine (LGPL, MPL, Apache...): the
# archive is published, so its notices travel with it.
L="$APP/Contents/Resources/licenses"; mkdir -p $L
cp $HERE/THIRD-PARTY-NOTICES.txt $L/
for f in COPYING.LIB LICENSE AUTHORS; do cp $SRC/$f $L/Wine-$f; done
cat > $L/SOURCES.txt <<EOS
Sources of this engine (game-porting-toolkit-$GPTK_LABEL)

Wine: CrossOver $CX_VERSION sources, $(cat $SRC/VERSION)
  https://media.codeweavers.com/pub/crossover/source/crossover-sources-$CX_VERSION.tar.gz
  plus the patches in engine-packager/patches of https://github.com/ArmanS201/Unported-Mac
$(cd $HERE/patches && for f in *.patch(N); do print "    $f  sha256 $(shasum -a 256 $f | cut -d' ' -f1)"; done)
wine-mono $MONO
  https://dl.winehq.org/wine/wine-mono/$MONO/wine-mono-$MONO-src.tar.xz
wine-gecko $GECKO
  https://dl.winehq.org/wine/wine-gecko/$GECKO/wine-gecko-$GECKO-src.tar.xz
Runtime libraries and GStreamer.framework $GST_VERSION: Gcenx release $GCENX_TAG
  https://github.com/Gcenx/game-porting-toolkit/releases/tag/$GCENX_TAG
D3DMetal: Apple Game Porting Toolkit $GPTK_LABEL (binary only, Apple license)
  https://developer.apple.com/games/game-porting-toolkit/
EOS

# ad-hoc signature (needed on Apple Silicon for every Mach-O we touched)
log "Signing"
xattr -cr "$APP"
# Apple's files (lib/external, and the redist .so copied over wine's) keep Apple's own
# signature: they are not modified, and their license forbids modifying them.
find "$APP/Contents/Resources/wine" -path "$R/lib/external" -prune -o -type f \( -name '*.so' -o -name '*.dylib' \) -print0 \
  | xargs -0 codesign -f -s - 2>/dev/null
for f in $WORK/redist/lib/wine/x86_64-unix/*(N); do cp -a $f $R/lib/wine/x86_64-unix/; done
codesign -f -s - $R/bin/*(.) 2>/dev/null || true
codesign -f -s - "$APP"

# Refuse to pack an engine that still names this machine's folders (user name, disk).
LEAKS=$(grep -rlaF -e "$WORK" -e "$HOME" -e "$HERE" "$APP" 2>/dev/null | head -5 || true)
[[ -z $LEAKS ]] || { print "paths of this machine left in the engine:\n$LEAKS"; exit 1; }

# ---------------------------------------------------------------- archive
TARBALL=$OUT/game-porting-toolkit-$GPTK_LABEL.tar.xz
log "Packing $TARBALL"
tar -C $WORK/app -cf - "Game Porting Toolkit.app" | xz -T0 -9 > $TARBALL
(cd $OUT && shasum -a 256 ${TARBALL:t} | tee ${TARBALL:t}.sha256)   # relative path: out/ can move
rm -rf "$OUT/Game Porting Toolkit.app"   # the archive is the deliverable
# Homebrew cask: Gcenx's cask with our version/url/sha256 (CASK_URL to point to a hosted copy)
# Default URL: the project's release, so the cask never holds a path of this machine.
CASK_URL=${CASK_URL:-https://github.com/ArmanS201/Unported-Mac/releases/download/engine-$GPTK_LABEL/${TARBALL:t}}
gh api repos/Gcenx/homebrew-wine/contents/Casks/game-porting-toolkit.rb -q .content | base64 -d \
  | sed -E "s|^  version \".*\"|  version \"$GPTK_LABEL\"|; s|^  sha256 \".*\"|  sha256 \"$(shasum -a 256 $TARBALL | cut -d' ' -f1)\"|; s|^  url \".*\"|  url \"$CASK_URL\"|" \
  > $OUT/game-porting-toolkit.rb
print "wine: $(cat $SRC/VERSION) (CrossOver $CX_VERSION) | D3DMetal: GPTK $GPTK_LABEL" > $OUT/BUILDINFO.txt
log "Done. Verify with: $HERE/verify.sh"
