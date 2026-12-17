#!/bin/bash
# Build and package Desktab.app as a drag-to-Applications .dmg, .zip, and SHA256SUMS.txt.
# Usage: ./scripts/package-release.sh [tag]   (e.g. ./scripts/package-release.sh v0.2.0)
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-$(git describe --tags --exact-match 2>/dev/null || echo "v0.1.0")}"
VERSION="${TAG#v}"

./scripts/bundle.sh

APP="build/Desktab.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"

# Re-sign after updating Info.plist so the signature covers the stamped version.
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
elif security find-identity -v -p codesigning | grep -q "Desktab Dev"; then
  codesign --force --sign "Desktab Dev" "$APP"
else
  codesign --force --sign - "$APP"
fi

DIST="dist"
STAGE="build/dmg-stage"
DMG_PATH="$DIST/Desktab-$TAG.dmg"
ZIP_PATH="$DIST/Desktab-$TAG.zip"

rm -rf "$DIST" "$STAGE"
mkdir -p "$DIST" "$STAGE"

# 1. Zip archive (preserves macOS bundle metadata & symlinks)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

# 2. Drag-to-Applications DMG
cp -R "$APP" "$STAGE/Desktab.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create \
  -volname "Desktab $TAG" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

# 3. Checksums
(
  cd "$DIST"
  shasum -a 256 "Desktab-$TAG.dmg" "Desktab-$TAG.zip" > SHA256SUMS.txt
)

rm -rf "$STAGE"
echo "Packaged release artifacts in $DIST/:"
ls -lh "$DIST"
