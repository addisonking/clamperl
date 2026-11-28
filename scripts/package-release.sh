#!/usr/bin/env zsh
set -euo pipefail

VERSION="${1:-1.0.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="/tmp/clamperl-release-derived"
DIST="$ROOT_DIR/dist"

cd "$ROOT_DIR"
xcodegen generate

xcodebuild \
  -project Clamperl.xcodeproj \
  -scheme Clamperl \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  MARKETING_VERSION="$VERSION" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  clean build

APP_PATH="$DERIVED/Build/Products/Release/Clamperl.app"
rm -rf "$DIST"
mkdir -p "$DIST"

ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$DIST/Clamperl.zip"
hdiutil create -volname "Clamperl" -srcfolder "$APP_PATH" -ov -format UDZO "$DIST/Clamperl.dmg"
(cd "$DIST" && shasum -a 256 Clamperl.zip Clamperl.dmg > checksums.txt)

echo "Packaged v$VERSION into $DIST:"
ls -lh "$DIST"
