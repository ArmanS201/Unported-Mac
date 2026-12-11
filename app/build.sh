#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build Unported.app as a standalone macOS 26 app bundle (no Xcode project required).
set -euo pipefail

cd "$(dirname "$0")"

# The macOS 27 SDK turns SwiftUI's @State & co. into macros whose plugin ships
# only inside Xcode, not in the Command Line Tools. If xcode-select points at the
# CLT, borrow the newest installed Xcode (release preferred over beta).
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == *CommandLineTools* ]]; then
  for x in /Applications/Xcode.app /Applications/Xcode\ [0-9]*.app /Applications/Xcode*.app; do
    [[ -d "$x/Contents/Developer" && "$x" != *beta* ]] && { export DEVELOPER_DIR="$x/Contents/Developer"; break; }
  done
  [[ -z "${DEVELOPER_DIR:-}" ]] && for x in /Applications/Xcode*.app; do
    [[ -d "$x/Contents/Developer" ]] && { export DEVELOPER_DIR="$x/Contents/Developer"; break; }
  done
  [[ -n "${DEVELOPER_DIR:-}" ]] && echo "▸ Toolchain: $DEVELOPER_DIR"
fi
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET="arm64-apple-macosx26.0"
APP="build/Unported.app"
BIN="build/Unported"

echo "▸ Collecting sources…"
SOURCES=$(find Unported -name '*.swift' | sort)
echo "$SOURCES" | sed 's/^/    /'

mkdir -p build

# Sparkle, the in-place updater (downloaded and checked by sparkle.sh).
source ./sparkle.sh

echo "▸ Compiling Vulkan bridge (C)…"
xcrun clang -c -target "$TARGET" -isysroot "$SDK" -O2 \
  Unported/Engine/vk/vkbridge.c -o build/vkbridge.o

echo "▸ Compiling (target $TARGET)…"
# Always Apple's toolchain (`xcrun`): a bare `swiftc` resolves to swiftly's
# open-source Swift when it is on PATH, and that one cannot read the macOS 27
# SDK's swiftinterfaces (`unknown argument: '-target-arch-variant'`, then a
# spurious "no such module 'CryptoKit'").
# shellcheck disable=SC2086
xcrun swiftc \
  -target "$TARGET" \
  -sdk "$SDK" \
  -O \
  -import-objc-header Unported/Engine/vk/vkbridge.h \
  -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers \
  -framework Metal -framework QuartzCore \
  -F "$SPARKLE_DIR" -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$BIN" \
  build/vkbridge.o \
  $SOURCES

echo "▸ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Unported"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$SPARKLE_DIR/LICENSE" "$APP/Contents/Resources/Sparkle-LICENSE.txt"

# Localizations: English is the source language (Info.plist and the Swift strings),
# fr.lproj holds the French translation. macOS picks one from the user's languages.
for LPROJ in Resources/*.lproj; do
  [ -d "$LPROJ" ] && cp -R "$LPROJ" "$APP/Contents/Resources/"
done

ICON_SRC="Resources/AppIcon.png"
ICON_COMPOSER="Resources/AppIcon.icon"
if [ -d "$ICON_COMPOSER" ]; then
  # Icon Composer source (macOS 26+ Liquid Glass icon). actool renders every
  # appearance into Assets.car and also emits a legacy AppIcon.icns fallback.
  # The copy in Resources/ pins a dark fill for all appearances (the app
  # uses the dark version only); the original design stays at the repo root.
  echo "▸ Compiling Icon Composer icon (actool)…"
  ICON_OUT="build/icon-out"
  rm -rf "$ICON_OUT"; mkdir -p "$ICON_OUT"
  xcrun actool --output-format human-readable-text --errors --warnings \
    --app-icon AppIcon --include-all-app-icons \
    --platform macosx --minimum-deployment-target 26.0 --target-device mac \
    --output-partial-info-plist "$ICON_OUT/partial.plist" \
    --compile "$ICON_OUT" "$ICON_COMPOSER" >/dev/null
  cp "$ICON_OUT/Assets.car" "$ICON_OUT/AppIcon.icns" "$APP/Contents/Resources/"
  rm -rf "$ICON_OUT"
elif [ -f "$ICON_SRC" ]; then
  echo "▸ Generating app icon…"
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  # Apple's required iconset members (base + @2x retina variants).
  sips -z 16   16   "$ICON_SRC" --out "$ICONSET/icon_16x16.png"      >/dev/null
  sips -z 32   32   "$ICON_SRC" --out "$ICONSET/icon_16x16@2x.png"   >/dev/null
  sips -z 32   32   "$ICON_SRC" --out "$ICONSET/icon_32x32.png"      >/dev/null
  sips -z 64   64   "$ICON_SRC" --out "$ICONSET/icon_32x32@2x.png"   >/dev/null
  sips -z 128  128  "$ICON_SRC" --out "$ICONSET/icon_128x128.png"    >/dev/null
  sips -z 256  256  "$ICON_SRC" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
  sips -z 256  256  "$ICON_SRC" --out "$ICONSET/icon_256x256.png"    >/dev/null
  sips -z 512  512  "$ICON_SRC" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
  sips -z 512  512  "$ICON_SRC" --out "$ICONSET/icon_512x512.png"    >/dev/null
  sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$ICONSET"
fi
# Keep the full-res PNG inside the bundle so the app can show its own logo.
[ -f "$ICON_SRC" ] && cp "$ICON_SRC" "$APP/Contents/Resources/AppIcon.png"

# Signing. Two modes:
#   • UNPORTED_SIGN_IDENTITY set → real Developer ID signature + hardened runtime +
#     entitlements. Required for notarization, i.e. for the app to open on
#     someone else's Mac without them running xattr by hand.
#   • unset → ad-hoc, fine for local iteration but rejected by Gatekeeper
#     anywhere else (the process is killed at exec → endless Dock bouncing).
# Failures are fatal in Developer ID mode: silently shipping an unsigned app is
# exactly the bug we're trying to stop.
if [ -n "${UNPORTED_SIGN_IDENTITY:-}" ]; then
  echo "▸ Signing with Developer ID ($UNPORTED_SIGN_IDENTITY)…"
  # Sparkle's helpers first, inside out (Sparkle's documented order), then the app.
  SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  sign() { codesign --force --sign "$UNPORTED_SIGN_IDENTITY" --options runtime --timestamp "$@"; }
  sign "$SPK/XPCServices/Installer.xpc"
  sign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
  sign "$SPK/Autoupdate"
  sign "$SPK/Updater.app"
  sign "$APP/Contents/Frameworks/Sparkle.framework"
  codesign --force --sign "$UNPORTED_SIGN_IDENTITY" \
    --options runtime \
    --entitlements Unported.entitlements \
    --timestamp \
    "$APP"
  codesign --verify --strict --deep "$APP"
else
  echo "▸ Ad-hoc signing (local only: the app will not open on another Mac)…"
  codesign --force --deep --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true
fi

# Re-register with LaunchServices so Finder/Dock pick up the (possibly updated)
# app icon instead of a stale cache from an earlier iconless build.
LSREG="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
[ -x "$LSREG" ] && "$LSREG" -f "$APP" >/dev/null 2>&1 || true

echo "✓ Built $APP"
