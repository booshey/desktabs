#!/bin/bash
# Build and package DeskTabs.app as a drag-to-Applications .dmg, .zip, and SHA256SUMS.txt.
# Usage: ./scripts/package-release.sh [tag]   (e.g. ./scripts/package-release.sh v0.2.0)
# Without a tag, uses the one on the current commit.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-$(git describe --tags --exact-match 2>/dev/null || true)}"
# The app has to be able to compare this with its own version (see ReleaseVersion.swift).
if [[ ! "$TAG" =~ ^v[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; then
  echo "error: \"$TAG\" is not a release tag; use one like v0.2.0 or v0.2.0-beta.1" >&2
  exit 1
fi

./scripts/bundle.sh "${TAG#v}"

APP="build/DeskTabs.app"
DIST="dist"
STAGE="build/dmg-stage"
DMG_PATH="$DIST/DeskTabs-$TAG.dmg"
ZIP_PATH="$DIST/DeskTabs-$TAG.zip"

rm -rf "$DIST" "$STAGE"
mkdir -p "$DIST" "$STAGE"

# 1. Zip archive (preserves macOS bundle metadata & symlinks)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

# 2. Drag-to-Applications DMG
cp -R "$APP" "$STAGE/DeskTabs.app"
cp LICENSE "$STAGE/LICENSE.txt"
ln -s /Applications "$STAGE/Applications"
hdiutil create \
  -volname "DeskTabs $TAG" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

# 3. Checksums
(
  cd "$DIST"
  shasum -a 256 "DeskTabs-$TAG.dmg" "DeskTabs-$TAG.zip" > SHA256SUMS.txt
)

rm -rf "$STAGE"
echo "Packaged release artifacts in $DIST/:"
ls -lh "$DIST"
