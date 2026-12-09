#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Install an engine archive into the Unported app:
# ~/Library/Application Support/Unported/Engine/wine + .engine_version, the layout the app
# expects. The previous engine is kept as Engine-<old version>.backup.
# Usage: ./install-in-app.sh                 newest out/game-porting-toolkit-*.tar.xz
#        ./install-in-app.sh <archive.tar.xz> e.g. one downloaded from the project's releases
#        ./install-in-app.sh --restore       put the most recent Engine-*.backup back
# Accepts both archive layouts: "Game Porting Toolkit.app/…/wine" (engine-packager, Gcenx)
# and a flat "wine/ + .engine_version" (an archived copy of an installed engine).
set -euo pipefail
HERE=${0:A:h}
G="$HOME/Library/Application Support/Unported"

pgrep -f 'wineserver|wine64|Unported.app/Contents/MacOS' >/dev/null && { print "Quit the Unported app and any game/Steam first."; exit 1; }

if [[ ${1:-} == --restore ]]; then
    B=$(ls -td "$G"/Engine-*.backup 2>/dev/null | head -1)
    [[ -n $B ]] || { print "no local backup; install an engine archive instead"; exit 1; }
    rm -rf "$G/Engine"; mv "$B" "$G/Engine"
    print "Restored $(cat "$G/Engine/.engine_version")"; exit 0
fi

ARCHIVE=${1:-$(ls -t $HERE/out/game-porting-toolkit-*.tar.xz 2>/dev/null | head -1)}
[[ -f $ARCHIVE ]] || { print "no archive found: run ./build.sh first"; exit 1; }
if [[ -f $ARCHIVE.sha256 ]]; then
    (cd ${ARCHIVE:h} && shasum -a 256 -c ${ARCHIVE:t}.sha256 >/dev/null) || { print "checksum mismatch: $ARCHIVE"; exit 1; }
fi

TMP=$(mktemp -d "$G/Engine.installing.XXXX"); trap 'rm -rf "$TMP"' EXIT
tar -xJf $ARCHIVE -C $TMP
if [[ -d "$TMP/Game Porting Toolkit.app" ]]; then
    VERSION=$(plutil -extract CFBundleShortVersionString raw "$TMP/Game Porting Toolkit.app/Contents/Info.plist")
    NEW="$TMP/Game Porting Toolkit.app/Contents/Resources/wine"
else
    VERSION=$(cat "$TMP/.engine_version" 2>/dev/null || basename $ARCHIVE .tar.xz | sed 's/^game-porting-toolkit-//')
    NEW="$TMP/wine"
fi
[[ -x $NEW/bin/wine64 ]] || { print "not an engine archive (wine/bin/wine64 missing)"; exit 1; }

if [[ -d $G/Engine ]]; then
    OLD=$(cat "$G/Engine/.engine_version" 2>/dev/null || echo unknown)
    if [[ $OLD != $VERSION ]]; then
        rm -rf "$G/Engine-$OLD.backup"; mv "$G/Engine" "$G/Engine-$OLD.backup"
        print "Previous engine $OLD kept in Engine-$OLD.backup"
    else
        rm -rf "$G/Engine"
    fi
fi
mkdir -p "$G/Engine"
mv "$NEW" "$G/Engine/wine"
printf '%s' "$VERSION" > "$G/Engine/.engine_version"
print "Unported app engine: $VERSION ($("$G/Engine/wine/bin/wine64" --version))"
print "Note: the first launch upgrades each Wine prefix to this Wine version."
