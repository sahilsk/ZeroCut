#!/bin/sh
# Makes dist/ZeroCut-<version>.dmg: ZeroCut.app plus a link to Applications, ready to drag and drop.
set -e
cd "$(dirname "$0")/.."
VERSION="${1:-dev}"
[ -d ZeroCut.app ] || ./build-app.sh
mkdir -p dist
STAGE=$(mktemp -d)
ditto ZeroCut.app "$STAGE/ZeroCut.app"
ln -s /Applications "$STAGE/Applications"
OUT="dist/ZeroCut-$VERSION.dmg"
hdiutil create -volname "ZeroCut" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT" >/dev/null
echo "Made $OUT"
