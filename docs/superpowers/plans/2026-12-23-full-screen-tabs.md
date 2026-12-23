# Full-Screen Tabs Implementation Plan

**Goal:** Show a full-screen window's tabs when the pointer reaches the bar's screen edge.

**Spec:** `docs/superpowers/specs/2026-12-23-full-screen-tabs-design.md`

## Review Focus

- Entering or leaving full screen mid-animation, when macOS lists the window on no Space: the tab keeps its place.
- Closing the full-screen window: its tab goes away and the next one gets focus.
- A window without a title bar button area or on a notched display: the bar never covers the menu bar or window buttons.
- The pointer crossing the edge to a neighboring display: the bar doesn't open.
- A desktop whose only tab is full screen: no empty glass frame is left behind.

## Tasks

- [x] `EdgeReveal` with checks for every bar position, the edge, and the area that keeps the bar open.
- [x] `Spaces.fullScreen()` and full-screen members in `DeskTabsController`; no placement, split or move while full screen.
- [x] `FullScreenReveal`, the overlay bar in `TabBarController`, and disabled menu items that say why.
- [x] README, full checks, live run.
