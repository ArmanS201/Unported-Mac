#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build Unported.app fresh and package it into a distributable, compressed .dmg
# (the app + an /Applications drop target). The app is ad-hoc signed: on another
# Mac, clear quarantine once after copying — see the printed instructions.
set -euo pipefail

cd "$(dirname "$0")"

# 1) Bump the build number. Every packaged .dmg must carry a distinct
#    CFBundleVersion, otherwise two différent builds ship as the same version and
#    become impossible to tell apart after the fact. Done BEFORE build.sh so the
#    number lands in the bundle we're about to package.
PREV_BUILD="$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" Info.plist)"
NEXT_BUILD=$((PREV_BUILD + 1))
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $NEXT_BUILD" Info.plist
echo "▸ Build $PREV_BUILD → $NEXT_BUILD"

# 2) Always package a fresh build so the .dmg can't ship stale bits.
./build.sh

APP="build/Unported.app"
VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)"
BUILD="$NEXT_BUILD"
VOLNAME="Unported $VERSION"
DMG="build/Unported-$VERSION.dmg"
STAGING="build/dmg-staging"

echo "▸ Verifying the app's signature…"
codesign --verify --strict "$APP"

echo "▸ Staging bundle…"
rm -rf "$STAGING" "$DMG"
mkdir -p "$STAGING"
# ditto preserves the bundle's symlinks AND its code signature (plain cp -R can
# strip the extended attributes the signature lives in).
ditto "$APP" "$STAGING/Unported.app"
ln -s /Applications "$STAGING/Applications"

echo "▸ Creating compressed disk image…"
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGING" \
  -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGING"

# 3) Notarize. Apple scans the .dmg and, once it passes, we staple the ticket
#    *into* the .dmg so it opens even on a Mac that's offline. Skipped when no
#    credentials profile is configured — with a loud warning, because an
#    un-notarized .dmg is the exact failure this whole path exists to fix.
if [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo "▸ Notarisation Apple (peut prendre quelques minutes)…"
  xcrun notarytool submit "$DMG" \
    --keychain-profile "$UNPORTED_NOTARY_PROFILE" \
    --wait
  echo "▸ Agrafage du ticket…"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
else
  echo "⚠️  UNPORTED_NOTARY_PROFILE non défini — .dmg NON notarisé."
  echo "   Il rebondira sans fin dans le Dock sur un autre Mac."
fi

# 4) Verify by observation: mount the finished .dmg and confirm the app inside it
#    still has a valid signature, then detach.
echo "▸ Verifying the packaged app (mounting the .dmg)…"
MNT="$(mktemp -d /tmp/unported-dmg-verify.XXXXXX)"
hdiutil attach -nobrowse -quiet -mountpoint "$MNT" "$DMG"
codesign --verify --strict "$MNT/Unported.app" && echo "    ✓ signature valide dans le .dmg"
# The verdict that actually predicts what happens on someone else's Mac: a plain
# codesign --verify passes for ad-hoc too, so it alone proves nothing about
# distributability. spctl is what Gatekeeper itself will answer.
if spctl -a -vvv -t exec "$MNT/Unported.app" 2>&1 | grep -q "accepted"; then
  echo "    ✓ Gatekeeper accepte l'app — ouvrable sur un autre Mac"
else
  echo "    ⚠️  Gatekeeper REJETTE l'app — elle rebondira dans le Dock ailleurs"
fi
hdiutil detach -quiet "$MNT"
rmdir "$MNT" 2>/dev/null || true

SIZE="$(du -h "$DMG" | cut -f1)"
echo ""
echo "✓ Packagé : $DMG  (version $VERSION build $BUILD, $SIZE)"
shasum -a 256 "$DMG"
echo ""
echo "Sur l'AUTRE Mac (Apple Silicon, macOS 26+) :"
echo "  1. Ouvre le .dmg, glisse Unported.app dans Applications."
if [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo "  2. Lance Unported normalement (Developer ID + notarisé — aucun xattr ni menu Ouvrir)."
elif [ -n "${UNPORTED_SIGN_IDENTITY:-}" ]; then
  echo "  2. Signé Developer ID mais NON notarisé : clic droit → Ouvrir au 1er lancement."
else
  echo "  2. Signature ad-hoc : xattr -dr com.apple.quarantine /Applications/Unported.app, puis clic droit → Ouvrir."
fi
echo "  3. Au 1er lancement, Unported télécharge le moteur depuis les releases GitHub ; Astris et les cores se téléchargent à la demande."
