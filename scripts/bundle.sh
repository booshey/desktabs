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
# Sparkle installs updates. ditto keeps the framework's symlinks, which its signature depends on.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$SPARKLE"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$APP/Contents/Resources/LICENSE-Sparkle"
# Only sandboxed apps use its XPC services.
rm -rf "$SPARKLE/XPCServices" "$SPARKLE/Versions/B/XPCServices"
if [ -n "$VERSION" ]; then
  # The build number is the commit count, so it goes up with every release. Needs full git history.
  # Updates are offered by build number, so a final release adds ".1" to beat a beta of the same commit.
  BUILD_NUMBER="$(git rev-list --count HEAD)"
  if [[ "$VERSION" != *-* ]]; then BUILD_NUMBER="$BUILD_NUMBER.1"; fi
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
else
  # Without a feed, a development build doesn't offer to replace itself with the released app.
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist"
fi
# Sparkle's helpers and framework have to be signed before the app that contains them.
sign() {
  local item
  for item in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE" "$APP"; do
    codesign --force "$@" "$item"
  done
}
if [ -n "${SIGN_IDENTITY:-}" ]; then
  sign --options runtime --timestamp --sign "$SIGN_IDENTITY"
elif security find-identity -v -p codesigning | grep -q '"DeskTabs"'; then
  sign --sign "DeskTabs"
elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
  sign --sign "SwipeTile Dev"
else
  echo "warning: no \"DeskTabs\" identity (run scripts/make-dev-cert.sh); signing ad-hoc — Accessibility will reset on each rebuild" >&2
  sign --sign -
fi
echo "Built $APP"
