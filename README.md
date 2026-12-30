# DeskTabs

Your desktop, tabbed like a browser.

DeskTabs wraps every open window on your macOS desktop inside a padded Liquid Glass parent frame with a floating pill tab bar at the top, bottom, left, or right—giving your entire workspace a single, focused browser-tabs experience.

## Install

[Download DeskTabs.dmg](https://github.com/booshey/desktabs/releases/latest/download/DeskTabs.dmg), open it, and drag DeskTabs to Applications. Requires macOS 14 or later, on Apple Silicon or Intel. DeskTabs checks for new versions once a day and can install them for you; change this under **Updates** in Settings. Release notes and older versions are on the [Releases](https://github.com/booshey/desktabs/releases) page.

DeskTabs will ask for Accessibility access, which it needs to arrange your windows (see [Permissions](#permissions)).

## Features

- **Liquid Glass parent frame** — Wraps open windows inside a unified glass container (native `NSGlassEffectView` on macOS 26+, translucent fallback on macOS 14–25) that blurs stacked background windows behind narrower apps.
- **Floating pill tabs** — Firefox-inspired floating tabs that adapt cleanly to Light and Dark Mode, showing app icons, app names, browser profiles (Chrome, Edge, Brave, Safari, Firefox, Arc, etc.), and custom Chrome window names.
- **Live hover previews** — Hover over any tab to see a live `ScreenCaptureKit` preview card with the full window title.
- **Drag to reorder & close to quit** — Drag tabs left or right to rearrange them; click `×` to close a window or quit single-window apps (including bundled helper processes).
- **Remembered order** — Tabs keep their order and pins when you quit DeskTabs or restart your Mac, and a tab that goes away, as when its app hides in the menu bar, comes back where it was.
- **Split view** — Put two windows side by side with the split button, `⌥`-click on a tab, or a tab's right-click menu. Drag the divider to resize; it stops where a window won't get any narrower. Right-click the divider to swap, reset, or unsplit.
- **Multiple desktops** — Keep separate sets of tabs on each display. The button at the start of the bar switches, adds, renames, and deletes desktops; right-click a tab and choose **Move to Desktop** to send it to another one, on this display or any other. **Move All Tabs to** in the button's menu sends every tab at once. Deleting a desktop moves its tabs to the next one. Names are kept after a restart, but all windows start on the first desktop.
- **Tabs in full screen** — A window in macOS full screen keeps its tab. Push the pointer to the screen edge your tab bar is on and the tabs slide in over the app.
- **Bar menu** — Right-click the open space of the tab bar to put it on another side of the screen or turn auto-hide on and off.
- **Auto-hide** — Turn on **Automatically hide the tab bar** in Settings, or right-click the bar's open space, to give its space to your windows. Push the pointer to the bar's screen edge and they make room for it until you move away. An empty desktop keeps its bar in view.
- **App picker** — Click `+` or double-click the bar to open an app in a tab. `⇧↩` opens a new window, `⌥↩` opens it in split view.
- **Quick switcher** — Search the open windows on every display and desktop and your installed apps in one list.
- **Pinned tabs & badges** — Right-click a tab to pin it to the start of the bar. Tabs show a dot when their app has a Dock badge.
- **Fast keyboard & trackpad switching**:
  - `⌃←` / `⌃→` switches window tabs instead of switching macOS Spaces while DeskTabs is active
  - `⌃↑` / `⌃↓` goes to the previous or next desktop, instead of opening Mission Control or App Exposé
  - `⌃⌥↑` / `⌃⌥↓` takes the active tab to the previous or next desktop
  - `super + ← / →` reorders the active tab or moves it across displays, `⌃1–9` or `super + 1–9` jumps to a tab (`9` = last tab). `super` is `⌃⌥` unless you change it in Settings
  - `⌃⌥\` toggles split view, `⌃⌥⇧\` swaps panes, `⌃⌥[` / `⌃⌥]` resize, `⌃⌥0` resets to 50 / 50
  - `⌃⌥T` opens the app picker, `⌃⌥K` the quick switcher
  - 3- or 4-finger trackpad swipe: left or right switches tabs, up goes to the next desktop and down to the previous one. While DeskTabs is on, these replace macOS desktop switching, Mission Control and App Exposé for that number of fingers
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

To publish a new version, see [RELEASING.md](RELEASING.md).

## Permissions

- **Accessibility** (required) — Used to observe, arrange, focus, and switch windows and intercept DeskTabs shortcuts.
- **Screen Recording** (optional) — Used solely on demand to render live hover preview cards.

## License

DeskTabs is released under the [MIT License](LICENSE). A copy ships inside the app (`DeskTabs.app/Contents/Resources/LICENSE`) and in the release `.dmg`. Updates are installed by [Sparkle](https://sparkle-project.org), whose license ships in the app as `LICENSE-Sparkle`.
