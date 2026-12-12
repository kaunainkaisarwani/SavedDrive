#!/bin/bash
# Makes the files for a GitHub release, in build/release/:
#   SavedDrive.zip (+ .sha256)          fixed name: what install.sh downloads via releases/latest
#   SavedDrive-<version>.zip (+ .sha256) the same app, named by version for people downloading by hand
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build.sh
VERSION=$(cat VERSION)
OUT=build/release
rm -rf "$OUT" && mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent build/SavedDrive.app "$OUT/SavedDrive.zip"
cp "$OUT/SavedDrive.zip" "$OUT/SavedDrive-$VERSION.zip"
( cd "$OUT" && for z in SavedDrive.zip "SavedDrive-$VERSION.zip"; do shasum -a 256 "$z" > "$z.sha256"; done )
cat "$OUT"/*.sha256
echo "PACKAGE OK: $OUT"
