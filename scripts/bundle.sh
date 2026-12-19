#!/bin/bash
# Build DeskTabs.app into build/ and sign it.
# Usage: ./scripts/bundle.sh [version]
# With a version, builds for Apple Silicon and Intel and stamps the version into Info.plist (see package-release.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-}"
BUILD_ARGS=(-c release)
if [ -n "$VERSION" ]; then BUILD_ARGS+=(--arch arm64 --arch x86_64); fi
swift build "${BUILD_ARGS[@]}" --product DeskTabs
APP=build/DeskTabs.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/DeskTabs" "$APP/Contents/MacOS/DeskTabs"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"
if [ -n "$VERSION" ]; then
  # The build number is the commit count, so it goes up with every release. Needs full git history.
  BUILD_NUMBER="$(git rev-list --count HEAD)"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
elif security find-identity -v -p codesigning | grep -q '"DeskTabs"'; then
  codesign --force --sign "DeskTabs" "$APP"
elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
  codesign --force --sign "SwipeTile Dev" "$APP"
else
  echo "warning: no \"DeskTabs\" identity (run scripts/make-dev-cert.sh); signing ad-hoc — Accessibility will reset on each rebuild" >&2
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
