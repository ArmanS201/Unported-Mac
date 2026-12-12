#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build Unported.app fresh and package it into a distributable, compressed .dmg
# (the app + an /Applications drop target). With UNPORTED_SIGN_IDENTITY and
# UNPORTED_NOTARY_PROFILE set, it is signed, notarized and written to appcast.xml for
# Sparkle; otherwise it is ad-hoc signed: see the printed instructions.
set -euo pipefail

cd "$(dirname "$0")"

# 1) Bump the build number. Every packaged .dmg must carry a distinct
#    CFBundleVersion, otherwise two different builds ship as the same version and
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

# The appcast announces LSMinimumSystemVersion, and Sparkle only offers an update to Macs
# at or above it. If the binary was compiled for a newer macOS than Info.plist says
# (build.sh's TARGET raised alone), Macs in between would install an app that cannot
# launch. Stop here instead.
PLIST_MIN="$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" "$APP/Contents/Info.plist")"
BIN_MIN="$(vtool -show-build "$APP/Contents/MacOS/Unported" | awk '/minos/{print $2; exit}')"
if [ "$BIN_MIN" != "$PLIST_MIN" ]; then
  echo "✗ The binary needs macOS $BIN_MIN but Info.plist says $PLIST_MIN: make them match (build.sh TARGET, Info.plist)."
  exit 1
fi
echo "    ✓ macOS $PLIST_MIN or later (binary and Info.plist agree)"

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

# Sign the disk image itself too, not only the app inside it: Apple recommends it, and
# Gatekeeper then accepts the .dmg on its own (spctl -t open). Before notarization, so
# the ticket covers the signed image.
if [ -n "${UNPORTED_SIGN_IDENTITY:-}" ]; then
  echo "▸ Signing the disk image…"
  codesign --force --sign "$UNPORTED_SIGN_IDENTITY" --timestamp "$DMG"
  codesign --verify --strict "$DMG"
fi

# 3) Notarize. Apple scans the .dmg and, once it passes, we staple the ticket
#    *into* the .dmg so it opens even on a Mac that's offline. Skipped when no
#    credentials profile is configured, with a loud warning, because an
#    un-notarized .dmg is the exact failure this whole path exists to fix.
if [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo "▸ Apple notarization (may take a few minutes)…"
  xcrun notarytool submit "$DMG" \
    --keychain-profile "$UNPORTED_NOTARY_PROFILE" \
    --wait
  echo "▸ Stapling the ticket…"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
else
  echo "⚠️  UNPORTED_NOTARY_PROFILE not set: the .dmg is NOT notarized."
  echo "   It will bounce endlessly in the Dock on another Mac."
fi

# 4) Verify by observation: mount the finished .dmg and confirm the app inside it
#    still has a valid signature, then detach.
echo "▸ Verifying the packaged app (mounting the .dmg)…"
MNT="$(mktemp -d /tmp/unported-dmg-verify.XXXXXX)"
hdiutil attach -nobrowse -quiet -mountpoint "$MNT" "$DMG"
codesign --verify --strict "$MNT/Unported.app" && echo "    ✓ valid signature inside the .dmg"
# The verdict that actually predicts what happens on someone else's Mac: a plain
# codesign --verify passes for ad-hoc too, so it alone proves nothing about
# distributability. spctl is what Gatekeeper itself will answer.
if spctl -a -vvv -t exec "$MNT/Unported.app" 2>&1 | grep -q "accepted"; then
  echo "    ✓ Gatekeeper accepts the app: it will open on another Mac"
else
  echo "    ⚠️  Gatekeeper REJECTS the app: it will bounce in the Dock elsewhere"
fi
hdiutil detach -quiet "$MNT"
if spctl -a -t open --context context:primary-signature -vv "$DMG" 2>&1 | grep -q "accepted"; then
  echo "    ✓ Gatekeeper accepts the .dmg itself"
else
  echo "    ⚠️  Gatekeeper does not accept the .dmg itself (unsigned or not notarized)"
fi
rmdir "$MNT" 2>/dev/null || true

# 5) Appcast: the entry Sparkle reads in the installed apps (appcast.xml at the
#    repository root, SUFeedURL in Info.plist). Written only for a Developer ID signed,
#    notarized .dmg: an update must open on every Mac. The .dmg gets an EdDSA signature
#    from the private key in this Mac's keychain (Sparkle's generate_keys, account below);
#    the public half is SUPublicEDKey. Lose that key and installed apps can no longer
#    be updated: keep a backup (generate_keys --account … -x <file>) somewhere safe.
SPARKLE_ACCOUNT="io.github.armans201.unported"
APPCAST="../appcast.xml"
if [ -n "${UNPORTED_SIGN_IDENTITY:-}" ] && [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo "▸ Signing the .dmg for Sparkle and writing the appcast…"
  source ./sparkle.sh
  ED="$("$SPARKLE_DIR/bin/sign_update" --account "$SPARKLE_ACCOUNT" "$DMG")"
  [[ "$ED" == *'sparkle:edSignature="'* && "$ED" == *'length="'* ]] \
    || { echo "✗ sign_update gave no signature: $ED"; exit 1; }
  TAG="v$VERSION"
  RELEASES="https://github.com/ArmanS201/Unported-Mac/releases"
  MIN_OS="$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" Info.plist)"
  cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<!-- Written by app/package.sh: the newest version, read by Sparkle in installed apps. -->
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Unported</title>
    <link>$RELEASES</link>
    <item>
      <title>Unported $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$RELEASES/tag/$TAG</sparkle:fullReleaseNotesLink>
      <enclosure url="$RELEASES/download/$TAG/$(basename "$DMG")" type="application/octet-stream" $ED />
    </item>
  </channel>
</rss>
XML
  xmllint --noout "$APPCAST"
  echo "    ✓ appcast.xml: $VERSION (build $BUILD), release tag $TAG"
else
  echo "⚠️  appcast.xml NOT updated: only a Developer ID signed, notarized .dmg is offered as an update."
fi

SIZE="$(du -h "$DMG" | cut -f1)"
echo ""
echo "✓ Packaged: $DMG  (version $VERSION build $BUILD, $SIZE)"
shasum -a 256 "$DMG"
echo ""
echo "On the OTHER Mac (Apple silicon, macOS 15 or later):"
echo "  1. Open the .dmg and drag Unported.app to Applications."
if [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo "  2. Launch Unported normally (Developer ID + notarized: no xattr, no Open menu needed)."
elif [ -n "${UNPORTED_SIGN_IDENTITY:-}" ]; then
  echo "  2. Signed with Developer ID but NOT notarized: right-click → Open on first launch."
else
  echo "  2. Ad-hoc signature: xattr -dr com.apple.quarantine /Applications/Unported.app, then right-click → Open."
fi
echo "  3. On first launch, Unported downloads the engine from the GitHub releases; Astris and the cores are downloaded on demand."
if [ -n "${UNPORTED_SIGN_IDENTITY:-}" ] && [ -n "${UNPORTED_NOTARY_PROFILE:-}" ]; then
  echo ""
  echo "To offer it as an update to installed apps:"
  echo "  1. Draft release v$VERSION on GitHub with $(basename "$DMG") attached."
  echo "  2. Commit appcast.xml; publishing the release and pushing the commit go together."
fi
