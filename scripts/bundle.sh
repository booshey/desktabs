#!/bin/bash
# Build DeskTabs.app into build/ and sign it.
# Usage: ./scripts/bundle.sh [version]
# With a version, builds for Apple Silicon and Intel and stamps the version into Info.plist (see package-release.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/app-bundle.sh
VERSION="${1:-}"
APP=build/DeskTabs.app
BUILD_ARGS=(-c release)
if [ -n "$VERSION" ]; then BUILD_ARGS+=(--arch arm64 --arch x86_64); fi
assemble_app "$APP" "${BUILD_ARGS[@]}"
if [ -n "$VERSION" ]; then
  # The build number is the commit count, so it goes up with every release. Needs full git history.
  # Updates are offered by build number, so a final release adds ".1" to beat a beta of the same commit.
  BUILD_NUMBER="$(git rev-list --count HEAD)"
  if [[ "$VERSION" != *-* ]]; then BUILD_NUMBER="$BUILD_NUMBER.1"; fi
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
else
  remove_update_feed "$APP"
fi
sign_app "$APP"
echo "Built $APP"
