# Tabs over full-screen windows

**Why:** a window in macOS full screen drops out of its tabs, so you can't see or switch to anything else without leaving full screen.

**Approach (chosen):** the tab bar slides in over the app when the pointer reaches the screen edge it lives on, then hides.
Considered and rejected: a bar that is always visible. macOS won't shrink a full-screen window, so it would cover a strip of the app for good.

## Behavior

- A tab that goes full screen keeps its place on its desktop. In full screen the bar shows that desktop's tabs, with the full-screen one active.
- Clicking another tab, `⌃←`/`⌃→`, `⌃1–9` and swipes go to that window on its desktop. The first window stays full screen, and its tab goes back to it.
- The bar opens after a short rest at the edge and closes shortly after the pointer leaves. It stays open during a drag, an open menu or picker, and while it has keyboard focus. With Reduce Motion it fades without sliding.
- A top bar sits below the menu bar and starts after the window's close, minimize and full-screen buttons, which macOS shows at the same edge.
- Split view, moving the full-screen tab, and creating or deleting desktops wait until full screen ends. Desktops without tabs can't be switched to from full screen. Move All Tabs leaves full-screen tabs where they are.

**Not covered:** a window already in full screen when DeskTabs starts has no desktop to return to, so it gets tabs the next time it enters full screen.

## How

- `EdgeReveal` (core): bar geometry and when the pointer opens or keeps it.
- `DeskTabsController`: members carry their full-screen Space. A display showing one counts as showing the window's home desktop, but nothing is placed until that desktop is really on screen.
- `FullScreenReveal`: watches the pointer and reports when each display's bar shows or hides.
