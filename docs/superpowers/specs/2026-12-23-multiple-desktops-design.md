# Multiple desktops: design

Status: behavior approved in conversation on 2026-12-23. Items marked **(my call)** were filled in afterwards.

## Intent

Let people create several desktops, each with its own set of tabbed windows, and switch between them from the tab bar. The reason wasn't stated; I'm assuming both project separation and clearing clutter matter, so switching and sending tabs away are both one step.

**Goals:** create, name, switch, delete desktops; move tabs between them; find any window from the quick switcher.
**Non-goals:** controlling Mission Control desktops; putting windows back on their old desktops after a restart; dragging tabs between desktops; reordering desktops.
**Anti-goals:** a window the user can't get back; typing into a window they can't see; closing anything as a side effect.

## Approaches

1. **DeskTabs' own desktops (picked).** Windows on other desktops are moved to a bottom corner of their display, with a 1 pt wide sliver left on screen. Works per window and uses only the Accessibility access DeskTabs already has. Trade-off: the 1 pt sliver, and windows sit in the corner if DeskTabs crashes, until it is reopened.
2. **Drive Mission Control desktops.** macOS has no official way for an app to create them or move other apps' windows between them.
3. **Hide or minimize windows.** Hiding works on whole apps, so two Chrome windows couldn't be on different desktops. Minimizing animates every window and fills the Dock.

## Behavior

**Switcher.** A button at the start of the tab bar (top of the sidebar when the bar is vertical) shows the current desktop's name and a chevron. Its menu:

```
[ Work ▾ ]  ( Chrome ) ( Slack ) ( Xcode )  +
  ✓ Work        3 tabs
    Personal    5 tabs
    ─────────
    New Desktop…
    Rename “Work”…
    Delete “Work”
```

- It always shows while the bar shows, so the feature can be found. **(my call)**
- With one desktop, Delete is disabled and its tooltip says "You need at least one desktop". **(my call)**
- New and Rename open a small dialog with a labelled Name field. A blank name uses the suggestion ("Desktop 2"). Names are trimmed and capped at 40 characters; duplicates are allowed. **(my call)**
- New Desktop switches to the new, empty desktop. **(my call)**

**Switching.** From the menu, or `⌃↑` (previous) and `⌃↓` (next), stopping at the ends. Like `⌃←`/`⌃→` for tabs, these work whichever window has focus while DeskTabs is on, and replace Mission Control and App Exposé. They act on the display that has keyboard focus and do nothing at the end of its list; the pointer decides only when the focused window isn't a tab. Tabs and windows swap together. Each desktop keeps its order, pins, split and active tab.

**Moving with the keyboard.** `⌃⌥↑` and `⌃⌥↓` take the active tab to the previous or next desktop and show it there, as `⌃⌥←`/`⌃⌥→` move it along the bar. They are fixed, like `⌃⌥T` and `⌃⌥K`, whatever `super` is set to, so a `⌘` or `⇧` super doesn't take `⌘↑` or `⇧↑` from other apps. **(my call)**

**Swiping.** With the finger count set for tab swipes, up goes to the next desktop and down to the previous one, one per swipe. Direction follows the tab swipes: the fingers push the content. **(my call)** macOS never sees those swipes while DeskTabs is on, so they don't open Mission Control or App Exposé, even with one desktop. Pinches still reach macOS.

**Empty desktop.** The bar and frame stay, with "No windows on Personal" and "Press + to open an app". The bar takes keyboard focus, so typing can't reach a hidden window. With only one desktop, an empty display still hides the bar, as today.

**New windows** join the desktop that is showing when they appear.

**Returning windows.** A window that was minimized or hidden returns to the desktop it left, if that desktop still exists. **(my call)**

**Moving a tab.** Right-click, "Move to Desktop", then a desktop or "New Desktop…". You stay where you are. **(my call)** Moving one half of a split ends the split.

**Following focus.** If a window on another desktop gets focus (Dock, `⌘Tab`, a link), DeskTabs switches to its desktop. It does not when macOS merely picked that window because the active one just closed.

**Quick switcher.** Lists windows from every desktop. Ones on another desktop show its name after the app name. Choosing one switches there. `⌥↩` on one also just switches, as it does for another display today.

**Deleting.** Tabs move to the next desktop, or the previous one if it was last. Their pins survive; their split survives only if the destination has none. No window closes, so there is no confirmation. **(my call)**

**Displays and Mission Control.** Each display has its own desktops, and so does each Mission Control desktop. **(my call for the latter: they already have separate tabs today.)** If a display is unplugged, its tabs join the desktop showing where macOS puts the windows. A tab's Move menu also lists the desktops on other displays under the display's name, and the desktop button's **Move All Tabs to** moves every tab at once. If the chosen desktop is showing, focus follows the tabs; otherwise you stay where you are. **(my call)**

**Turning off or quitting** returns every window, on every desktop, to its original frame.

**After a restart** names and order return. All windows start on the first desktop.

## Constraints

- macOS 14+, Swift 6, no new dependencies, Accessibility permission only.
- Logic that can be pure goes in `DeskTabsCore`, tested by `DeskTabsCoreChecks`.

## Risks

- **Corner parking** worked on a test window on macOS 27, but not yet on real apps. macOS keeps the title bar on screen, so the sliver is 1 pt wide and as tall as the title bar. If an app refuses the position, stop and revisit the approach.
- A display with neighbors on both sides has no free corner, so a strip as wide as the window may show at the bottom of a neighbor: about as tall as a title bar when the displays line up at the bottom, and taller when a neighbor reaches lower. A display above a wider one can also leave part of a window showing on the one below. Both are worked out from the layout, not seen on real displays.
- Slow apps make a switch slower, because windows move one at a time.

## Left to the builder

Internal structure beyond the plan's interfaces, and visual details that match the existing bar buttons.
