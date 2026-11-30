#!/bin/sh
# Build build/Finch-<version>.dmg from build/Finch.app.
set -eu
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
./scripts/bundle.sh
STAGE=$(mktemp -d)
cp -R build/Finch.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "build/Finch-$VERSION.dmg"
hdiutil create -volname Finch -srcfolder "$STAGE" -ov -format UDZO "build/Finch-$VERSION.dmg" >/dev/null
rm -rf "$STAGE"
echo "Built build/Finch-$VERSION.dmg"
