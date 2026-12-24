# Shared by bundle.sh and bundle-debug.sh, which source it from the repository root.

# assemble_app <app> <swift build arguments…>: build DeskTabs and put together an unsigned app.
assemble_app() {
  local app="$1" sparkle="$1/Contents/Frameworks/Sparkle.framework" package=.build/artifacts/sparkle/Sparkle
  shift
  swift build "$@" --product DeskTabs
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$(swift build "$@" --show-bin-path)/DeskTabs" "$app/Contents/MacOS/DeskTabs"
  cp Resources/Info.plist "$app/Contents/Info.plist"
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
  cp LICENSE "$app/Contents/Resources/LICENSE"
  # Sparkle installs updates. ditto keeps the framework's symlinks, which its signature depends on.
  ditto "$package/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$sparkle"
  cp "$package/LICENSE" "$app/Contents/Resources/LICENSE-Sparkle"
  # Only sandboxed apps use its XPC services.
  rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"
}

# Without a feed, a development build doesn't offer to replace itself with the released app.
remove_update_feed() {
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$1/Contents/Info.plist"
}

# sign_app <app>: sign with SIGN_IDENTITY for distribution, or else with a local development certificate.
sign_app() {
  local app="$1" sparkle="$1/Contents/Frameworks/Sparkle.framework" options item
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    options=(--options runtime --timestamp --sign "$SIGN_IDENTITY")
  elif security find-identity -v -p codesigning | grep -q '"DeskTabs"'; then
    options=(--sign "DeskTabs")
  elif security find-identity -v -p codesigning | grep -q "SwipeTile Dev"; then
    options=(--sign "SwipeTile Dev")
  else
    echo "warning: no \"DeskTabs\" identity (run scripts/make-dev-cert.sh); signing ad-hoc — Accessibility will reset on each rebuild" >&2
    options=(--sign -)
  fi
  # Sparkle's helpers and framework have to be signed before the app that contains them.
  for item in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$app"; do
    codesign --force "${options[@]}" "$item"
  done
}
