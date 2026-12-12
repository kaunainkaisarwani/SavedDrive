#!/bin/bash
# Builds SavedDrive and installs it to /Applications, replacing an older copy. Then opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
DEST=/Applications/SavedDrive.app
osascript -e 'quit app id "io.github.saveddrive.app"' 2>/dev/null || true
pkill -x SavedDrive 2>/dev/null || true
pkill -x SavedDriveFinder 2>/dev/null || true
rm -rf "$DEST"
ditto build/SavedDrive.app "$DEST"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
open "$DEST"
echo "INSTALLED: $DEST"
