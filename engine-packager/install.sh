#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Install out/ build in place of Gcenx's game-porting-toolkit cask: same cask token,
# same app path, same binaries (wine64, wine64-preloader, wineserver) linked in brew's bin.
# Usage: ./install.sh [extra brew options, e.g. --appdir=/path]
#        ./install.sh --uninstall   (removes ours; then `brew install --cask gcenx/wine/game-porting-toolkit` to go back)
set -euo pipefail
HERE=${0:A:h}
TAP=local/unported

if [[ ${1:-} == --uninstall ]]; then
    brew uninstall --cask $TAP/game-porting-toolkit
    exit 0
fi

[[ -f $HERE/out/game-porting-toolkit.rb ]] || { print "run ./build.sh first"; exit 1; }
brew tap | grep -qx $TAP || brew tap-new --no-git $TAP >/dev/null
mkdir -p "$(brew --repo $TAP)/Casks"
cp $HERE/out/game-porting-toolkit.rb "$(brew --repo $TAP)/Casks/"

# Replace Gcenx's cask if installed (any tap, same token)
if brew list --cask 2>/dev/null | grep -qx game-porting-toolkit; then
    print "Removing installed game-porting-toolkit cask (wine prefixes are kept)"
    brew uninstall --cask game-porting-toolkit
fi
brew install --cask --no-quarantine $TAP/game-porting-toolkit "$@"
