#!/bin/bash
# Build Desktab.app into build/ and sign it.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Desktab
APP=build/Desktab.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Desktab" "$APP/Contents/MacOS/Desktab"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
elif security find-identity -v -p codesigning | grep -q "Desktab Dev"; then
  codesign --force --sign "Desktab Dev" "$APP"
elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
  codesign --force --sign "SwipeTile Dev" "$APP"
else
  echo "warning: no \"Desktab Dev\" identity (run scripts/make-dev-cert.sh); signing ad-hoc — Accessibility will reset on each rebuild" >&2
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
