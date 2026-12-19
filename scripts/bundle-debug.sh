#!/bin/bash
# Build a debug DeskTabs into build/DeskTabsDebug.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c debug --product DeskTabs
APP=build/DeskTabsDebug.app
PLIST="$APP/Contents/Info.plist"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c debug --show-bin-path)/DeskTabs" "$APP/Contents/MacOS/DeskTabs"
cp Resources/Info.plist "$PLIST"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.desktabs.debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName DeskTabs Debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName DeskTabs Debug" "$PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string DeskTabs Debug" "$PLIST"
if security find-identity -v -p codesigning | grep -q '"DeskTabs"'; then
  codesign --force --sign "DeskTabs" "$APP"
elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
  codesign --force --sign "SwipeTile Dev" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
