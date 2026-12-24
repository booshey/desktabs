#!/bin/bash
# Build a debug DeskTabs into build/DeskTabsDebug.app.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/app-bundle.sh
APP=build/DeskTabsDebug.app
PLIST="$APP/Contents/Info.plist"
assemble_app "$APP" -c debug
remove_update_feed "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.desktabs.debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName DeskTabs Debug" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string DeskTabs Debug" "$PLIST"
sign_app "$APP"
echo "Built $APP"
