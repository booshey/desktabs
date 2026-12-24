#!/bin/bash
# Build and package DeskTabs.app as a drag-to-Applications .dmg, .zip, and SHA256SUMS.txt.
# Usage: ./scripts/package-release.sh [tag]   (e.g. ./scripts/package-release.sh v0.2.0)
# Without a tag, uses the one on the current commit.
#
# To notarize, set SIGN_IDENTITY (a Developer ID Application certificate) and an App Store Connect API key:
#   NOTARY_KEY_PATH   path to the AuthKey_XXXXXXXXXX.p8 file
#   NOTARY_KEY_ID     the key's ID
#   NOTARY_ISSUER_ID  the issuer ID shown above the list of keys
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-$(git describe --tags --exact-match 2>/dev/null || true)}"
# A suffix marks a prerelease (see bundle.sh and release.yml).
if [[ ! "$TAG" =~ ^v[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; then
  echo "error: \"$TAG\" is not a release tag; use one like v0.2.0 or v0.2.0-beta.1" >&2
  exit 1
fi

# Without the key, the released app couldn't update itself, and everyone would have to download the next one by hand.
if ! /usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" Resources/Info.plist >/dev/null 2>&1; then
  echo "error: Resources/Info.plist has no SUPublicEDKey (see \"Update signing key\" in RELEASING.md)" >&2
  exit 1
fi

NOTARIZE=
if [ -n "${NOTARY_KEY_PATH:-}${NOTARY_KEY_ID:-}${NOTARY_ISSUER_ID:-}" ]; then
  for name in SIGN_IDENTITY NOTARY_KEY_PATH NOTARY_KEY_ID NOTARY_ISSUER_ID; do
    if [ -z "${!name:-}" ]; then
      echo "error: notarizing needs $name" >&2
      exit 1
    fi
  done
  NOTARIZE=1
  NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
fi

# Submit a file to Apple and wait for the verdict. Prints Apple's log if it isn't accepted.
notarize() {
  local result status id
  echo "Notarizing $1…"
  # Judge by the status, not the exit code: notarytool can exit 0 for a rejected submission.
  result="$(xcrun notarytool submit "$1" "${NOTARY_AUTH[@]}" --wait --timeout 30m --output-format json)" || true
  status="$(plutil -extract status raw -o - - <<<"$result" 2>/dev/null)" || status=
  if [ "$status" != "Accepted" ]; then
    echo "error: Apple did not notarize $1 (status: ${status:-none})" >&2
    echo "$result" >&2
    if id="$(plutil -extract id raw -o - - <<<"$result" 2>/dev/null)"; then
      xcrun notarytool log "$id" "${NOTARY_AUTH[@]}" >&2 || true
    fi
    exit 1
  fi
}

# Attach the notarization ticket so the file opens offline, then check what users' Macs will check.
staple() {
  xcrun stapler staple "$1"
  xcrun stapler validate "$1"
  codesign --verify --strict --check-notarization -R=notarized --verbose=2 "$1"
}

./scripts/bundle.sh "${TAG#v}"

APP="build/DeskTabs.app"
DIST="dist"
STAGE="build/dmg-stage"
# No version in the names, so releases/latest/download/DeskTabs.dmg always gets the newest release.
DMG_PATH="$DIST/DeskTabs.dmg"
ZIP_PATH="$DIST/DeskTabs.zip"

rm -rf "$DIST" "$STAGE"
mkdir -p "$DIST" "$STAGE"

# 1. Notarize the app before packaging it, so the copies in the zip and the DMG both carry the ticket
if [ -n "$NOTARIZE" ]; then
  NOTARY_ZIP="build/DeskTabs-notarize.zip"
  ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
  notarize "$NOTARY_ZIP"
  rm -f "$NOTARY_ZIP"
  staple "$APP"
fi

# 2. Zip archive (preserves macOS bundle metadata & symlinks)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

# 3. Drag-to-Applications DMG with custom Finder window layout
if [ ! -f Resources/dmg-background.tiff ]; then
  swift scripts/make-dmg-bg.swift
fi
cp -R "$APP" "$STAGE/DeskTabs.app"
cp LICENSE "$STAGE/LICENSE.txt"
ln -s /Applications "$STAGE/Applications"
mkdir -p "$STAGE/.background"
cp Resources/dmg-background.tiff "$STAGE/.background/background.tiff"

VOL_NAME="DeskTabs $TAG"
RW_DMG="build/DeskTabs-rw.dmg"
# Cosmetic problems with the DMG. They're reported at the end, where they won't scroll out of sight.
DMG_WARNINGS=()
rm -f "$RW_DMG" "$DMG_PATH"

SIZE_MB="$(du -sm "$STAGE" | awk '{print $1 + 20}')"
hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE" \
  -fs HFS+ \
  -format UDRW \
  -size "${SIZE_MB}m" \
  -ov \
  "$RW_DMG"

DEVICE=""
cleanup_dmg() {
  if [ -n "$DEVICE" ]; then
    hdiutil detach "$DEVICE" -quiet 2>/dev/null || hdiutil detach "$DEVICE" -force -quiet 2>/dev/null || true
    DEVICE=""
  fi
  rm -f "$RW_DMG"
}
trap cleanup_dmg EXIT

ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEVICE="$(awk '/Apple_HFS/ { print $1; exit }' <<<"$ATTACH_OUT")"
MOUNT_DIR="$(awk -F'\t' '/\/Volumes\// { print $NF; exit }' <<<"$ATTACH_OUT")"

# The artwork has room for two icons, so the license stays in the DMG but out of the window.
chflags hidden "$MOUNT_DIR/LICENSE.txt"

# Style the Finder window (660x400 content + 28pt title bar) and position icons over the background artwork.
style_dmg_window() {
  osascript - "$VOL_NAME" <<'APPLESCRIPT'
on run argv
  set volName to item 1 of argv
  tell application "Finder"
    tell disk volName
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {200, 120, 860, 548}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 108
      set text size of viewOptions to 13
      set background picture of viewOptions to file ".background:background.tiff"
      set position of item "DeskTabs.app" of container window to {175, 204}
      set position of item "Applications" of container window to {485, 204}
      close
      open
      update without registering applications
      delay 2
      close
    end tell
  end tell
end run
APPLESCRIPT
}

# Finder scripting times out now and then, mostly on CI runners, so try a few times.
# The layout is cosmetic: if Finder never cooperates, ship a plain DMG with a warning instead of no release.
STYLED=
for attempt in 1 2 3; do
  if style_dmg_window; then
    STYLED=1
    break
  fi
  echo "Finder didn't lay out the DMG window (attempt $attempt of 3)" >&2
  sleep 5
done
if [ -z "$STYLED" ]; then
  DMG_WARNINGS+=("the DMG has no custom window layout: Finder scripting failed (see the osascript errors above)")
fi

# Volume icon. It goes on after the Finder step: v0.2.2-beta.1 set it before, and shipped without one,
# with the icon file gone from the volume. SetFile and GetFileInfo come with the Xcode command line tools.
if ! command -v SetFile >/dev/null 2>&1; then
  DMG_WARNINGS+=("the DMG has no volume icon: SetFile isn't installed (xcode-select --install)")
elif ! { cp Resources/AppIcon.icns "$MOUNT_DIR/.VolumeIcon.icns" \
  && SetFile -c icnC "$MOUNT_DIR/.VolumeIcon.icns" \
  && SetFile -a C "$MOUNT_DIR" \
  && [[ "$(GetFileInfo -a "$MOUNT_DIR")" == *C* ]]; }; then
  # GetFileInfo prints the volume's flags as letters; a capital C is the custom-icon flag.
  DMG_WARNINGS+=("the DMG has no volume icon: it couldn't be set on the volume")
fi

# Finder can keep the volume busy for a moment after its window closes.
sync
for attempt in 1 2 3 4 5; do
  if hdiutil detach "$DEVICE"; then
    break
  fi
  if [ "$attempt" = 5 ]; then
    hdiutil detach "$DEVICE" -force
  fi
  sleep 2
done
DEVICE=""
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH"
rm -f "$RW_DMG"
trap - EXIT

if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi
if [ -n "$NOTARIZE" ]; then
  notarize "$DMG_PATH"
  staple "$DMG_PATH"
fi

# 4. Checksums (last: stapling changes the DMG)
(
  cd "$DIST"
  shasum -a 256 DeskTabs.dmg DeskTabs.zip > SHA256SUMS.txt
)

rm -rf "$STAGE"
echo "Packaged release artifacts in $DIST/:"
ls -lh "$DIST"
for warning in ${DMG_WARNINGS[@]+"${DMG_WARNINGS[@]}"}; do
  echo "warning: $warning" >&2
  # Shows on the workflow run's summary page.
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning::$warning"; fi
done
if [ -z "$NOTARIZE" ]; then
  echo "warning: not notarized; macOS will block these files on other Macs" >&2
fi
