# Multiple Desktops Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let users create, name, switch and delete desktops, each with its own tabbed windows, from the DeskTabs bar.

**Architecture:** Tab groups are already keyed by (Mission Control space, display). Add a desktop ID to that key, so each desktop has its own `TabStrip` and only the active desktop's key counts as showing. Windows on other desktops stay members but are parked at a bottom corner of their display. Pure rules live in `DeskTabsCore`.

**Tech Stack:** Swift 6, AppKit, Accessibility API, the repo's `DeskTabsCoreChecks` executable (no XCTest).

**Spec:** `docs/superpowers/specs/2026-12-23-multiple-desktops-design.md`

## Global Constraints

- macOS 14+; no new dependencies; no new permissions; no new private window-server calls.
- Every window on every desktop returns to its original frame on turn-off and quit.
- Desktop names: trimmed, max 40 characters, blank becomes the suggestion `Desktop N`.
- New sizes go in `TabBarLayout`; colors are semantic `NSColor`s or match `DeskTabsBarButton`. Accent only marks active state.
- Checks: `swift run DeskTabsCoreChecks`, expected last line `N passed, 0 failed`. App build: `swift build --product DeskTabs`. They share `.build`, so run them one after the other.
- Commit steps apply only once the user has approved commits for this work.

## Review Focus

1. The active window closes and macOS focuses the same app's window on another desktop: stay put (Task 4 check).
2. DeskTabs crashes while windows are parked: the next launch brings them back on screen (Task 1 check, Task 3 manual).
3. A display with neighbors on both sides: a parked window that macOS assigns to a neighbor keeps its desktop (Task 1 check).
4. Typing right after switching to an empty desktop: nothing reaches a hidden window (Task 5 manual).
5. An app that is hidden with `⌘H` and shown again: its windows return to their own desktops (Task 3 manual).

---

### Task 1: Core rules

**Files:**
- Create: `Sources/DeskTabsCore/DesktopList.swift`, `Sources/DeskTabsCoreChecks/DesktopListChecks.swift`
- Modify: `Sources/DeskTabsCore/DeskTabsLayout.swift` (`TabStrip`, `TabBarLayout`), `Sources/DeskTabsCore/WindowRehome.swift`, `Sources/DeskTabsCoreChecks/main.swift`

**Interfaces — produces:**

```swift
public enum DesktopStep: Equatable, Sendable { case previous, next }
public struct Desktop: Equatable, Sendable { public let id: Int; public internal(set) var name: String }
public struct DesktopList: Equatable, Sendable {
    public private(set) var items: [Desktop]          // never empty
    public private(set) var activeID: Int
    public init(names: [String] = [])                 // empty → ["Desktop 1"]; first is active
    public var active: Desktop { get }
    public var suggestedName: String { get }          // lowest unused "Desktop N", N starting at items.count + 1
    public mutating func add(name: String) -> Int     // appended, not selected; IDs are never reused
    public mutating func rename(id: Int, to name: String) -> Bool   // blank leaves the name unchanged
    public mutating func select(id: Int) -> Bool
    public func neighbor(_ step: DesktopStep) -> Int?  // nil at an end
    public mutating func remove(id: Int) -> Int?      // destination ID; nil when unknown or the last one
}
// TabStrip
public mutating func absorb(_ other: TabStrip)
// TabBarLayout
public static func parkedOrigin(for size: CGSize, on display: Display, among displays: [Display]) -> CGPoint
// WindowRehome.decide gains `isParked: Bool = false`; true returns .stay
```

- [ ] **Step 1: Write the failing checks** in `runDesktopListChecks()`, called from `main.swift`

```swift
var l = DesktopList()
checkEqual(l.items.map(\.name), ["Desktop 1"], "starts with one desktop")
checkEqual(l.remove(id: l.activeID), nil, "the last desktop can't be removed")
let work = l.activeID
let personal = l.add(name: "  Personal ")
checkEqual(l.items.last?.name, "Personal", "names are trimmed")
checkEqual(l.activeID, work, "adding doesn't switch")
let third = l.add(name: "   ")
checkEqual(l.items.last?.name, "Desktop 3", "a blank name uses the suggestion")
check(l.rename(id: third, to: String(repeating: "a", count: 60)), "rename works")
checkEqual(l.items.last?.name.count, 40, "names are capped at 40")
check(!l.rename(id: third, to: " "), "a blank rename is ignored")
checkEqual(l.neighbor(.previous), nil, "stops at the first desktop")
checkEqual(l.neighbor(.next), personal, "next desktop")
_ = l.select(id: personal)
checkEqual(l.remove(id: personal), third, "tabs go to the next desktop")
checkEqual(l.activeID, third, "removing the active desktop shows the destination")
checkEqual(l.remove(id: third), work, "removing the last in order goes to the previous one")
check(l.add(name: "New") != third, "IDs are never reused")
checkEqual(DesktopList(names: ["Work", "Home"]).active.name, "Work", "restored lists start on the first desktop")

var a = TabStrip(); for id: UInt32 in [1, 2] { a.insert(id, at: a.items.count) }
var b = TabStrip(); for id: UInt32 in [3, 4, 5] { b.insert(id, at: b.items.count) }
b.togglePin(id: 3); b.setSplit(left: 4, right: 5); b.select(id: 5)
var merged = a; merged.absorb(b)
checkEqual(merged.items.map(\.id), [3, 1, 2, 4, 5], "absorbed pins join the pins, the rest go last")
checkEqual(merged.activeID, a.activeID, "the active tab stays")
checkEqual(merged.split, b.split, "a split survives when the destination has none")
var own = a; own.setSplit(left: 1, right: 2); own.absorb(b)
checkEqual(own.split, SplitPair(leftID: 1, rightID: 2), "the destination's own split wins")
var empty = TabStrip(); empty.absorb(b)
checkEqual(empty.activeID, 5, "an empty strip takes the other's active tab")

func screen(_ id: UInt32, _ x: CGFloat) -> Display {
    let f = CGRect(x: x, y: 0, width: 1000, height: 800)
    return Display(id: id, frame: f, visibleFrame: f)
}
let size = CGSize(width: 600, height: 500), left = screen(1, 0), right = screen(2, 1000)
checkEqual(TabBarLayout.parkedOrigin(for: size, on: left, among: [left]), CGPoint(x: 999, y: 799), "parks bottom right")
checkEqual(TabBarLayout.parkedOrigin(for: size, on: left, among: [left, right]), CGPoint(x: -599, y: 799),
           "parks bottom left when a display is on the right")
let parked = CGRect(origin: CGPoint(x: 999, y: 799), size: size)
check(TabBarLayout.needsRescue(parked, displays: [left]), "a window left parked by a crash gets rescued")
checkEqual(WindowRehome.decide(frame: parked, space: 9, groupSpace: 1, groupDisplay: 1, arriving: false,
                               isParked: true, displays: [left, right]), .stay, "a parked window keeps its desktop")
```

- [ ] **Step 2:** Run the checks. Expected: compile failure naming `DesktopList`.
- [ ] **Step 3:** Implement. `parkedOrigin` compares bottom right (`frame.maxX - 1`) and bottom left (`frame.minX - width + 1`), both at `frame.maxY - 1`, takes the one overlapping other displays' frames least, and prefers bottom right on a tie.
- [ ] **Step 4:** Run the checks. Expected: `0 failed`.
- [ ] **Step 5:** Commit: `Add core rules for multiple desktops`

### Task 2: Desktop-aware groups (no visible change)

**Files:**
- Create: `Sources/DeskTabs/DesktopStore.swift`
- Modify: `Sources/DeskTabs/Spaces.swift`, `Sources/DeskTabs/DeskTabsController.swift`

**Interfaces — produces:**

```swift
struct DesktopPlace: Hashable { let space: UInt64; let display: UInt32 }
@MainActor final class DesktopStore {
    func list(at place: DesktopPlace) -> DesktopList                          // loads saved names on first use
    func update(at place: DesktopPlace, _ change: (inout DesktopList) -> Void) // saves names when they changed
    func reset()                                                              // forgets memory, keeps saved names
}
// Spaces
static func storageKey(on display: CGDirectDisplayID) -> String?  // "<display UUID>/<Current Space "uuid">"
// DeskTabsController
private struct GroupKey: Hashable { let place: DesktopPlace; let desktop: Int }  // plus computed space and display
private func currentKey(on displayID: UInt32) -> GroupKey?
private func isParked(_ key: GroupKey) -> Bool   // key.desktop isn't its place's active desktop
```

- [ ] **Step 1:** Implement `DesktopStore`. Save `[String: [String]]` (storage key to names in order) in `UserDefaults` under `desktopNames`. Capture the storage key when a place is first listed, while its space is showing. With no key, use an unsaved default list.
- [ ] **Step 2:** Replace every `Spaces.current(on:)` + `GroupKey(space:display:)` pair in the controller with `currentKey(on:)`, and build the joining key in `sync()` from the matched space and display plus that place's active desktop.
- [ ] **Step 3:** Make `showingDisplay(of:)` return nil when `isParked(key)`.
- [ ] **Step 4:** Call `store.reset()` in `setOn(false)` after `restoreAll()`.
- [ ] **Step 5:** Run `grep -n "GroupKey(space:" Sources/DeskTabs/DeskTabsController.swift`. Expected: no matches. Run the checks and the app build. Expected: `0 failed`, `Build complete!`.
- [ ] **Step 6:** Commit: `Key tab groups by desktop`

### Task 3: Switching and parking

**Files:**
- Modify: `Sources/DeskTabsCore/DeskTabsLayout.swift` (`TabAction`, `TabHotkeys`, `TabBarKeyAction`, `TabBarKeys`), `Sources/DeskTabs/DeskTabsController.swift`, `Sources/DeskTabs/EventTapService.swift`
- Test: `Sources/DeskTabsCoreChecks/DeskTabsLayoutChecks.swift`

**Interfaces — produces:**

```swift
case desktop(DesktopStep)   // added to TabAction and TabBarKeyAction
enum DesktopCommand: Equatable {   // in DesktopStore.swift
    case select(Int), step(DesktopStep), create(name: String), rename(Int, name: String), delete(Int)
    case moveTab(windowID: UInt32, to: Int), moveTabToNew(windowID: UInt32, name: String)
}
@discardableResult func performDesktop(_ command: DesktopCommand, onDisplay displayID: UInt32) -> Bool
private func switchDesktop(to id: Int, at place: DesktopPlace, selecting windowID: UInt32? = nil) -> Bool
var onEmptyDesktop: ((UInt32) -> Void)?   // display ID; the bar should take keyboard focus
```

- [ ] **Step 1: Write the failing checks.** Replace the existing `isSuppressed` checks, including those in `runCommandShortcutChecks`; that function goes away.

```swift
for superKey in [ctrlOpt, Hotkeys.command, Hotkeys.shift] {
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: ctrlOpt, superKey: superKey), .desktop(.previous), "ctrl+opt+up goes to the previous desktop")
    checkEqual(TabHotkeys.action(keyCode: Hotkeys.down, flags: ctrlOpt, superKey: superKey), .desktop(.next), "ctrl+opt+down goes to the next desktop")
}
checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: Hotkeys.control, superKey: ctrlOpt), nil, "ctrl+up still opens Mission Control")
checkEqual(TabHotkeys.action(keyCode: Hotkeys.up, flags: ctrlOpt | Hotkeys.shift, superKey: ctrlOpt), nil, "ctrl+opt+shift+up is left alone")
checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: ctrlOpt), .desktop(.next), "works when the bar has focus")
checkEqual(TabBarKeys.action(keyCode: Hotkeys.down, flags: 0), .select(.right), "plain down still moves along the tabs")
```

- [ ] **Step 2:** Run the checks. Expected: compile failure on `.desktop`.
- [ ] **Step 3:** Add the cases and mappings, delete `isSuppressed` and its call in `EventTapService`, and route `.desktop(step)` to `performDesktop(.step(step), …)` in `perform`, `performOnActiveDisplay` and `handleBarKey`.
- [ ] **Step 4:** Implement `switchDesktop` in this order:
  1. Clear `pendingSplitLeft` for the outgoing key and cancel `splitPresentWork`, resetting `suppressingFocusPartner`.
  2. Select the new desktop in the store, and `windowID` in its strip if given.
  3. For every incoming member: `fight.userTouched(id:)`, `lastSet` and `fittedIn` to nil, `arriving` to now + 2.
  4. `apply(forcePlacement: true)`, then `presentActiveSelection(focusActive: true)` and `updateKeyTarget`, or `onEmptyDesktop` if there are no tabs.
  5. Park the outgoing members last, so the new windows cover the change. Then `emitBarUpdate` and `feedback.tick()`.
- [ ] **Step 5:** Add `park(_ ids:on:)`: `windows.applyGroup` with each window's current size at `parkedOrigin`, then `lastSet` and `fittedIn` to nil and `fight.userTouched(id:)`. A nil `lastSet` already makes `frameChanged` and `settle` ignore the window. When `apply(forcePlacement: true)` runs, also re-park the parked groups at showing places, which covers display changes.
- [ ] **Step 6:** Update `sync()`. A parked member leaves only when it is gone or no longer listed as eligible while its space is showing; skip its space and display checks, and pass `isParked` to `WindowRehome.decide`.
- [ ] **Step 7:** Add `group: GroupKey` to `Away`. A returning window rejoins that group if the place matches and the desktop still exists, and is parked at once if that desktop isn't showing. Otherwise it joins the showing desktop.
- [ ] **Step 8:** Implement `.select`, `.step` and `.create` (which switches to the new desktop) in `performDesktop`. The other commands return false until Task 6.
- [ ] **Step 9:** Run the checks, then the app build. Expected: `0 failed`, `Build complete!`.
- [ ] **Step 10: Prove parking on real windows.** Before launching, ask the user: this moves their open windows, and an installed DeskTabs must be off first. Seed a second desktop by temporarily defaulting `DesktopList` to two names, build with `./scripts/bundle-debug.sh`, and open `build/DeskTabsDebug.app`. Confirm:
  - `⌃⌥↓` clears the windows with at most a 1 pt sliver, and `⌃⌥↑` restores order, split and active tab.
  - `⌘H` then unhide returns windows to their own desktops.
  - Quitting restores every window's original frame.
  - Force-quitting while windows are parked, then reopening, brings them back on screen.

  **Stop and report to the user if macOS won't park windows.** Remove the seed afterwards.
- [ ] **Step 11:** Commit: `Switch between desktops with ⌃⌥↑ and ⌃⌥↓`

### Task 4: Follow focus

**Files:**
- Modify: `Sources/DeskTabsCore/DesktopList.swift`, `Sources/DeskTabs/DeskTabsController.swift`
- Test: `Sources/DeskTabsCoreChecks/DesktopListChecks.swift`

**Interfaces — produces:** `public enum DesktopFollow { public static func shouldSwitch(stillFocused: Bool, previousActiveExists: Bool, sinceSwitch: TimeInterval) -> Bool }`

- [ ] **Step 1: Write the failing checks**

```swift
check(DesktopFollow.shouldSwitch(stillFocused: true, previousActiveExists: true, sinceSwitch: 5), "follows a window the user picked")
check(!DesktopFollow.shouldSwitch(stillFocused: true, previousActiveExists: false, sinceSwitch: 5), "stays when the active window just closed")
check(!DesktopFollow.shouldSwitch(stillFocused: false, previousActiveExists: true, sinceSwitch: 5), "ignores focus that moved on")
check(!DesktopFollow.shouldSwitch(stillFocused: true, previousActiveExists: true, sinceSwitch: 0.2), "ignores focus settling after a switch")
check(DesktopFollow.shouldSwitch(stillFocused: true, previousActiveExists: true, sinceSwitch: 0.5), "follows again after half a second")
```

- [ ] **Step 2:** Run the checks. Expected: compile failure naming `DesktopFollow`.
- [ ] **Step 3:** Implement it. In `focus(_:)`, when the window's group is parked at a showing place, record the showing desktop's active ID, wait 0.15 s (cancelling any earlier wait), then call `shouldSwitch`. `previousActiveExists` uses `isGone`, and is true when the showing desktop was already empty before this focus event. On true, `switchDesktop(to:at:selecting:)`. On false because the window closed, focus the showing desktop's active tab, or call `onEmptyDesktop`.
- [ ] **Step 4:** Cancel the pending wait in `setOn(false)` and at the start of `switchDesktop`.
- [ ] **Step 5:** Run the checks and the app build. Expected: `0 failed`, `Build complete!`.
- [ ] **Step 6:** Commit: `Follow focus to a window's desktop`

### Task 5: Switcher button and empty desktop

**Files:**
- Create: `Sources/DeskTabs/DesktopSwitcherButton.swift`, `Sources/DeskTabs/DesktopNamePrompt.swift`
- Modify: `Sources/DeskTabsCore/DeskTabsLayout.swift`, `Sources/DeskTabs/TabBarController.swift`, `Sources/DeskTabs/DeskTabsController.swift`, `Sources/DeskTabs/AppDelegate.swift`
- Test: `Sources/DeskTabsCoreChecks/DeskTabsLayoutChecks.swift`

**Interfaces**
- Consumes: `DesktopCommand`, `performDesktop`, `onEmptyDesktop`.
- Produces:

```swift
struct TabBarDesktopState { let id: Int; let name: String; let isActive: Bool; let items: [TabBarItemState] }
// TabBarDisplayState gains `desktops: [TabBarDesktopState]`
// TabBarController gains onDesktopCommand: ((DesktopCommand, UInt32) -> Void)? and focusBar(onDisplay: UInt32)
// TabBarLayout
public static let minSwitcherWidth: CGFloat = 72, maxSwitcherWidth: CGFloat = 160, switcherHeight: CGFloat = 28
public static func switcherFrame(in barSize: CGSize, position: TabBarPosition, idealWidth: CGFloat) -> CGRect
public static func leadingAccessoryLength(switcherFrame: CGRect, position: TabBarPosition) -> CGFloat
@MainActor enum DesktopNamePrompt { static func ask(title: String, button: String, initial: String) -> String? }  // nil on Cancel
```

- [ ] **Step 1: Write the failing checks**

```swift
let bar = CGSize(width: 1000, height: 42), side = CGSize(width: 200, height: 800)
let s = TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 90)
checkEqual(s, CGRect(x: 8, y: 7, width: 90, height: 28), "sits at the start of a horizontal bar")
checkEqual(TabBarLayout.leadingAccessoryLength(switcherFrame: s, position: .top), 98, "tabs start after it")
checkEqual(TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 400).width, 160, "long names truncate")
checkEqual(TabBarLayout.switcherFrame(in: bar, position: .top, idealWidth: 20).width, 72, "short names keep a clickable width")
let v = TabBarLayout.switcherFrame(in: side, position: .left, idealWidth: 90)
checkEqual(v, CGRect(x: 8, y: 6, width: 184, height: 28), "fills the top of a sidebar")
checkEqual(TabBarLayout.leadingAccessoryLength(switcherFrame: v, position: .left), 34, "sidebar tabs start below it")
```

- [ ] **Step 2:** Run the checks. Expected: compile failure on `switcherFrame`.
- [ ] **Step 3:** Implement the geometry. In `DeskTabsBarPanel.apply`, add the leading length to `trailingAccessoryLength`, start `scrollContainer` after it, and compute the `+` and split buttons in a bar size reduced by it, then offset them back. Tab drag math stays in document coordinates, so it needs no change.
- [ ] **Step 4:** Build `DesktopSwitcherButton` on `PressableView`: name truncating at the tail, plus `chevron.down`, styled like `DeskTabsBarButton`. Accessibility label `Desktop`, value the current name. Its menu follows the spec, with counts as `NSMenuItemBadge(string:)` reading `1 tab` or `N tabs`. Use the context-menu open and close callbacks, so previews don't appear over it. Leave out Delete until Task 6.
- [ ] **Step 5:** Build `DesktopNamePrompt` as an `NSAlert` with a visible `Name` label above the text field. Copy: `New Desktop` / `Create`, `Rename Desktop` / `Rename`, and `Cancel`. Implement `.rename` in `performDesktop`.
- [ ] **Step 6:** Fill `desktops` in `emitBarUpdate`. Parked tabs use cached metadata (`refresh: false`), so switching doesn't query every app. Emit state for an empty showing desktop only when its place has more than one desktop.
- [ ] **Step 7:** Show the empty message in the backdrop panel: `No windows on <name>`, with `Press + to open an app` below in secondary text. Wire `onEmptyDesktop` to `focusBar`, which calls `activateBar()`.
- [ ] **Step 8:** Run the checks and the app build. Expected: `0 failed`, `Build complete!`.
- [ ] **Step 9:** With the user's OK, run the debug app. Check the bar in all four positions, light and dark, with enough tabs to scroll, and dragging a tab to reorder. Switch to an empty desktop and type: nothing may appear in the previous app.
- [ ] **Step 10:** Commit: `Add the desktop switcher to the tab bar`

### Task 6: Move tabs, delete desktops, search everywhere

**Files:**
- Modify: `Sources/DeskTabs/DeskTabsController.swift`, `Sources/DeskTabs/TabBarController.swift`, `Sources/DeskTabs/DesktopSwitcherButton.swift`, `Sources/DeskTabs/AppPickerPanel.swift`

**Interfaces**
- Consumes: `DesktopCommand`, `TabBarDesktopState`, `DesktopNamePrompt`, `TabStrip.absorb`, `DesktopList.remove`.
- Produces: `SwitcherTab` gains `desktopName: String?`, nil when its desktop is showing.

- [ ] **Step 1:** Implement `.moveTab` and `.moveTabToNew`: `moveIntoGroup`, park the window, then present the current desktop's new active tab, or `onEmptyDesktop` if none is left.
- [ ] **Step 2:** Implement `.delete`: remove from the list, `absorb` its strip into the destination, update those members' `group`, and drop the old strip. If it was showing, bring up the destination by steps 3 and 4 of `switchDesktop`. If it wasn't, the tabs are placed or parked by whether the destination is showing.
- [ ] **Step 3:** Add the `Move to Desktop` submenu to the tab menu, before the split items: the other desktops, a separator, `New Desktop…`.
- [ ] **Step 4:** Add `Delete “<name>”` to the switcher menu. With one desktop, disable it with the tooltip `You need at least one desktop`. The menu needs `autoenablesItems = false`.
- [ ] **Step 5:** In `openQuickSwitcher`, list the showing desktop's tabs, then this display's other desktops, then other displays the same way. The row's second line is `<app> · <desktop>` when `desktopName` is set, and searching matches the desktop name too. A parked tab is always switched to, never split.
- [ ] **Step 6:** Make `select(windowID:onDisplay:)` call `switchDesktop(to:at:selecting:)` when the window's group is parked at a showing place.
- [ ] **Step 7:** Run the checks and the app build. Expected: `0 failed`, `Build complete!`.
- [ ] **Step 8:** With the user's OK, run the debug app. Move a tab, move one half of a split, move the only tab, delete the showing and a non-showing desktop, and pick a window on another desktop from `⌃⌥K`. No window may close or be lost, and quitting must restore every frame. Relaunch: names return.
- [ ] **Step 9:** Commit: `Move tabs between desktops and search all of them`

### Task 7: Document it

**Files:** Modify: `README.md`

- [ ] **Step 1:** Add a **Multiple desktops** feature bullet covering the switcher, `Move to Desktop`, per-display desktops, and that names (not window positions) survive a restart. Replace the line saying `⌃⌥↑` / `⌃⌥↓` do nothing with what they now do.
- [ ] **Step 2:** Run `grep -n "do nothing" README.md`. Expected: no matches.
- [ ] **Step 3:** Commit: `Document multiple desktops`
