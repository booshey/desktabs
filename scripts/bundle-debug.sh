#!/bin/bash
# Build a debug Desktab into build/DesktabDebug.app.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c debug --product Desktab
APP=build/DesktabDebug.app
PLIST="$APP/Contents/Info.plist"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c debug --show-bin-path)/Desktab" "$APP/Contents/MacOS/Desktab"
cp Resources/Info.plist "$PLIST"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.tanner.desktab.debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Desktab Debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Desktab Debug" "$PLIST" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string Desktab Debug" "$PLIST"
if security find-identity -v -p codesigning | grep -q "Desktab Dev"; then
  codesign --force --sign "Desktab Dev" "$APP"
elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
  codesign --force --sign "SwipeTile Dev" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
