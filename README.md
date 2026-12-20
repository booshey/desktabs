# DeskTabs

Your desktop, tabbed like a browser.

DeskTabs wraps every open window on your macOS desktop inside a padded Liquid Glass parent frame with a floating pill tab bar at the top, bottom, left, or right—giving your entire workspace a single, focused browser-tabs experience.

## Features

- **Liquid Glass parent frame** — Wraps open windows inside a unified glass container (native `NSGlassEffectView` on macOS 26+, translucent fallback on macOS 14–25) that blurs stacked background windows behind narrower apps.
- **Floating pill tabs** — Firefox-inspired floating tabs that adapt cleanly to Light and Dark Mode, showing app icons, app names, browser profiles (Chrome, Edge, Brave, Safari, Firefox, Arc, etc.), and custom Chrome window names.
- **Live hover previews** — Hover over any tab to see a live `ScreenCaptureKit` preview card with the full window title.
- **Drag to reorder & close to quit** — Drag tabs left or right to rearrange them; click `×` to close a window or quit single-window apps (including bundled helper processes).
- **Split view** — Put two windows side by side with the split button, `⌥`-click on a tab, or a tab's right-click menu. Drag the divider to resize; it stops where a window won't get any narrower. Right-click the divider to swap, reset, or unsplit.
- **App picker** — Click `+` or double-click the bar to open an app in a tab. `⇧↩` opens a new window, `⌥↩` opens it in split view.
- **Quick switcher** — Search the open windows on every display and your installed apps in one list.
- **Pinned tabs & badges** — Right-click a tab to pin it to the start of the bar. Tabs show a dot when their app has a Dock badge.
- **Fast keyboard & trackpad switching**:
  - `⌃←` / `⌃→` switches window tabs instead of switching macOS Spaces while DeskTabs is active
  - `super + ← / →` reorders the active tab or moves it across displays, `super + 1–9` jumps to a tab (`9` = last tab). `super` is `⌃⌥` unless you change it in Settings
  - `⌃⌥\` toggles split view, `⌃⌥⇧\` swaps panes, `⌃⌥[` / `⌃⌥]` resize, `⌃⌥0` resets to 50 / 50
  - `⌃⌥T` opens the app picker, `⌃⌥K` the quick switcher
  - While `super` is `⌃⌥`, `⌃⌥↑` / `⌃⌥↓` do nothing in DeskTabs' windows, so window-tiling apps don't move them
  - 3- or 4-finger horizontal trackpad swipe switches tabs without triggering macOS desktop switching
  - Click the tab bar background to navigate tabs directly with plain `←` / `→`, `1–9`, `Return`, and `Esc`
- **Non-destructive** — Turning DeskTabs off or quitting restores every wrapped window back to its original frame.

## Building & Running

Requires macOS 14+ and Swift 6 (Command Line Tools or Xcode).

```bash
# Run core unit checks
swift run DeskTabsCoreChecks

# Build & sign DeskTabs.app into build/DeskTabs.app
./scripts/make-dev-cert.sh   # one-time self-signed cert so Accessibility survives rebuilds
./scripts/bundle.sh
open build/DeskTabs.app
```

The app icon is drawn in `Resources/AppIcon/` (`AppIcon-small.svg` is used at 16 and 32 pt). After editing either SVG, rebuild `Resources/AppIcon.icns` with `swift scripts/make-icon.swift`.

## Releasing

Push a tag like `v0.2.0`, and the Release workflow builds the app for Apple Silicon and Intel, signs and notarizes it, and publishes a `.dmg` and `.zip` on GitHub. Tags with a suffix, like `v0.2.0-beta.1`, are published as prereleases, which **Check for Updates…** doesn't offer. To package a build locally, run `./scripts/package-release.sh v0.2.0`; the files go in `dist/`. Local builds aren't notarized unless you set the variables described at the top of that script.

The workflow needs these repository secrets, and stops before building if one is missing:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERT_P12_BASE64` | Your *Developer ID Application* certificate and private key, base64-encoded |
| `DEVELOPER_ID_CERT_PASSWORD` | The password you chose when exporting the certificate |
| `NOTARY_KEY_P8` | The full text of an App Store Connect API key file (`AuthKey_….p8`) |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the list of keys |

1. In Keychain Access, under **My Certificates**, export the *Developer ID Application* certificate as a `.p12` with a password.
2. In App Store Connect, under **Users and Access → Integrations → App Store Connect API**, create a team key with the Developer role. The `.p8` file can only be downloaded once.
3. Add the secrets. `gh` prompts for each value that isn't piped in:

```bash
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_CERT_P12_BASE64
gh secret set DEVELOPER_ID_CERT_PASSWORD
gh secret set NOTARY_KEY_P8 < AuthKey_XXXXXXXXXX.p8
gh secret set NOTARY_KEY_ID
gh secret set NOTARY_ISSUER_ID
```

Then delete the `.p12`, and keep the `.p8` somewhere safe.

## Permissions

- **Accessibility** (required) — Used to observe, arrange, focus, and switch windows and intercept DeskTabs shortcuts.
- **Screen Recording** (optional) — Used solely on demand to render live hover preview cards.

## License

DeskTabs is released under the [MIT License](LICENSE). A copy ships inside the app (`DeskTabs.app/Contents/Resources/LICENSE`) and in the release `.dmg`.
