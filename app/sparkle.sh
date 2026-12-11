#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Sourced by build.sh and tests/run.sh, from app/. Sets SPARKLE_DIR.
# Sparkle (MIT, https://github.com/sparkle-project/Sparkle) updates the app in place
# from the appcast (appcast.xml at the repository root). It is never committed: the
# release archive is downloaded once into build/, checked against its pinned SHA-256.
SPARKLE_VERSION="2.10.1"
SPARKLE_SHA256="1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27"
SPARKLE_DIR="build/Sparkle-$SPARKLE_VERSION"
if [ ! -d "$SPARKLE_DIR/Sparkle.framework" ]; then
  echo "▸ Downloading Sparkle $SPARKLE_VERSION…"
  ARCHIVE="build/Sparkle-$SPARKLE_VERSION.tar.xz"
  curl -fsSL -o "$ARCHIVE" \
    "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
  echo "$SPARKLE_SHA256  $ARCHIVE" | shasum -a 256 -c --quiet \
    || { echo "✗ Sparkle archive checksum mismatch"; rm -f "$ARCHIVE"; exit 1; }
  rm -rf "$SPARKLE_DIR" && mkdir -p "$SPARKLE_DIR"
  tar -xJf "$ARCHIVE" -C "$SPARKLE_DIR"
  rm -f "$ARCHIVE"
fi
