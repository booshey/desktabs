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
# The app has to be able to compare this with its own version (see ReleaseVersion.swift).
if [[ ! "$TAG" =~ ^v[0-9]+(\.[0-9]+){1,2}(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; then
  echo "error: \"$TAG\" is not a release tag; use one like v0.2.0 or v0.2.0-beta.1" >&2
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

# 3. Drag-to-Applications DMG
cp -R "$APP" "$STAGE/DeskTabs.app"
cp LICENSE "$STAGE/LICENSE.txt"
ln -s /Applications "$STAGE/Applications"
hdiutil create \
  -volname "DeskTabs $TAG" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH"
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
if [ -z "$NOTARIZE" ]; then
  echo "warning: not notarized; macOS will block these files on other Macs" >&2
fi
