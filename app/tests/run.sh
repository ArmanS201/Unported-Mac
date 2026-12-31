#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Compile and run Unported's pure-logic unit tests (no Xcode/SwiftPM needed).
set -euo pipefail
cd "$(dirname "$0")/.."

# Same toolchain rules as build.sh: a bare `swiftc` may resolve to swiftly's
# open-source Swift, which cannot read the macOS 27 SDK.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == *CommandLineTools* ]]; then
  for x in /Applications/Xcode.app /Applications/Xcode\ [0-9]*.app /Applications/Xcode*.app; do
    [[ -d "$x/Contents/Developer" && "$x" != *beta* ]] && { export DEVELOPER_DIR="$x/Contents/Developer"; break; }
  done
fi
SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET="arm64-apple-macosx15.0"
OUT="build/unported-tests"

mkdir -p build
source ./sparkle.sh
echo "▸ Building tests…"
# Only dependency-free source files belong here. main.swift must come last so the
# top-level test code is the executable's entry point.
xcrun swiftc -target "$TARGET" -sdk "$SDK" -O \
  -o "$OUT" \
  Unported/Engine/PureValidation.swift \
  Unported/Engine/DataStorage.swift \
  Unported/Engine/FullscreenFit.swift \
  Unported/Engine/MetalFXDLSS.swift \
  Unported/Engine/SteamClientLog.swift \
  Unported/Engine/SteamClientFocus.swift \
  Unported/Engine/WineHost.swift \
  Unported/Engine/WinePrefix.swift \
  Unported/Models/CustomLogo.swift \
  Unported/Engine/InstalledPrograms.swift \
  Unported/Engine/AntiCheat.swift \
  Unported/Engine/ExtensionManifest.swift \
  Unported/Engine/SwitchOwnership.swift \
  tests/main.swift

echo "▸ Running tests…"
"$OUT"

# The app always ships in English and French: every text of the interface must have
# its French line. The compiler lists the localizable texts of all the app's sources
# (one .stringsdata file per source); translations.swift compares them with fr.lproj.
echo "▸ Checking the French translation…"
STRINGS="build/strings"
rm -rf "$STRINGS" && mkdir -p "$STRINGS"
# shellcheck disable=SC2046
xcrun swiftc -c -Onone -wmo -target "$TARGET" -sdk "$SDK" \
  -import-objc-header Unported/Engine/vk/vkbridge.h \
  -F "$SPARKLE_DIR" \
  -emit-localized-strings -emit-localized-strings-path "$STRINGS" \
  -o "$STRINGS/all.o" \
  $(find Unported -name '*.swift' | sort)
xcrun swiftc -target "$TARGET" -sdk "$SDK" -O -o build/check-translations tests/translations.swift
build/check-translations "$STRINGS" Resources
