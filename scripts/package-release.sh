#!/usr/bin/env zsh
set -euo pipefail

VERSION="${1:-1.0.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="/tmp/insom-release-derived"
DIST="$ROOT_DIR/dist"

cd "$ROOT_DIR"
xcodegen generate

xcodebuild \
  -project Insom.xcodeproj \
  -scheme Insom \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  MARKETING_VERSION="$VERSION" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  clean build

APP_PATH="$DERIVED/Build/Products/Release/Insom.app"
rm -rf "$DIST"
mkdir -p "$DIST"

ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$DIST/Insom.zip"
hdiutil create -volname "Insom" -srcfolder "$APP_PATH" -ov -format UDZO "$DIST/Insom.dmg"
(cd "$DIST" && shasum -a 256 Insom.zip Insom.dmg > checksums.txt)

echo "Packaged v$VERSION into $DIST:"
ls -lh "$DIST"
