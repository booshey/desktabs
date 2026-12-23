#!/bin/bash
# Write dist/appcast.xml, the signed feed that tells installed copies of DeskTabs about dist/DeskTabs.zip.
# Usage: ./scripts/make-appcast.sh <tag> [release-notes.md]   (after package-release.sh)
# Signs with the key in SPARKLE_PRIVATE_KEY, or without that, the one generate_keys saved in your keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?usage: make-appcast.sh <tag> [release-notes.md]}"
NOTES="${2:-}"
RELEASES="https://github.com/booshey/desktabs/releases"

FEED="build/appcast"
rm -rf "$FEED" dist/appcast.xml
mkdir -p "$FEED"
cp dist/DeskTabs.zip "$FEED/"
if [ -n "$NOTES" ]; then cp "$NOTES" "$FEED/DeskTabs.md"; fi

ARGS=(
  --download-url-prefix "$RELEASES/download/$TAG/"
  --full-release-notes-url "$RELEASES"
  --link "$RELEASES/tag/$TAG"
  --embed-release-notes
  -o "$FEED/appcast.xml"
)
TOOL=.build/artifacts/sparkle/Sparkle/bin/generate_appcast
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  "$TOOL" --ed-key-file - "${ARGS[@]}" "$FEED" <<<"$SPARKLE_PRIVATE_KEY"
else
  "$TOOL" "${ARGS[@]}" "$FEED"
fi

# generate_appcast only warns when the key doesn't match the app's SUPublicEDKey, and leaves the signature out.
if ! grep -q 'sparkle:edSignature=' "$FEED/appcast.xml"; then
  echo "error: the update isn't signed: the private key doesn't match SUPublicEDKey in Resources/Info.plist" >&2
  exit 1
fi
mv "$FEED/appcast.xml" dist/appcast.xml
rm -rf "$FEED"
echo "Wrote dist/appcast.xml"
