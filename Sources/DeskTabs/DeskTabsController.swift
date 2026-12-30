import AppKit
import ApplicationServices
import DeskTabsCore

/// An app launch macOS refused, with what's needed to try it again.
struct LaunchFailure {
    let url: URL
    let mode: AppLaunchMode
    let displayID: UInt32
    let reason: String
}

/// Core DeskTabs controller: wraps every eligible window on each showing desktop inside a padded Liquid Glass
/// parent frame with a floating browser-style tab bar, instant tab switching, drag-to-reorder, close-to-quit,
/// ⌃ + arrows + super shortcuts + 1–9 jump, and 3-/4-finger horizontal swipes.
@MainActor
final class DeskTabsController {
    /// One DeskTabs desktop: which Mission Control desktop and display it's on, and its ID in that place's list.
    private struct GroupKey: Hashable {
        let place: DesktopPlace
        let desktop: Int
        var space: UInt64 { place.space }
        var display: UInt32 { place.display }
    }

    private struct Member {
        let window: AXUIElement
        var group: GroupKey
        /// Frame before joining DeskTabs; restored when turning off or quitting.
        let original: CGRect
        /// Frame DeskTabs last placed this window at.
        var lastSet: CGRect?
        /// The `contentFrame` this window was last fitted into (so fixed-size/narrow windows aren't re-stretched).
        var fittedIn: CGRect?
        /// Where this window waits while its desktop isn't showing.
        var parkedAt: CGPoint?
        /// Set while the window is in macOS full screen. It keeps its tab, but nothing may move it.
        var fullScreen: FullScreen?
    }

    private struct FullScreen {
        /// The Space macOS made for it; nil until the opening animation is over.
        var space: UInt64?
        /// Its close, minimize and full-screen buttons are in the top right corner, as in right-to-left languages.
        var buttonsOnRight = false
        /// When it was first seen on its way in or out; nil while it is in that Space.
        var changingSince: TimeInterval?
    }

    private struct Away {
        let window: AXUIElement
        let original: CGRect
        /// The group it left, so it can go back to the same desktop.
        let group: GroupKey
        /// It was out of sight in a corner, where macOS may have counted it on a neighboring display.
        let wasParked: Bool
    }

    private struct WindowMeta {
        var title: String
        var appName: String
        var tabLabel: String
        var bundleID: String?
        var bundlePath: String?
        var appIcon: NSImage?
    }

    /// How often to check whether windows with a guessed place have their title yet, which macOS doesn't report.
    private static let guessCheckDelay: TimeInterval = 2
    private static let unreadRetryDelays: [TimeInterval] = [0.5, 1, 2]
    /// How long a window may take to enter or leave full screen, when macOS lists it on no Space.
    private static let fullScreenTransition: TimeInterval = 2

    private let windows: WindowController
    private let barPosition: () -> TabBarPosition
    private let barAutoHides: () -> Bool
    private let feedback: Feedback
    private let watcher = WindowWatcher()
    private let desktops = DesktopStore()
    private let tabMemory = TabMemoryStore()
    private let badgeMonitor = DockBadgeMonitor()

    private struct PendingAppLaunch {
        let bundleID: String?
        let appURL: URL
        let targetGroup: GroupKey
        let splitWithLeftID: UInt32?
        let deadline: TimeInterval
    }

    private var groups: [GroupKey: TabStrip] = [:]
    private var pendingSplitLeft: [GroupKey: UInt32] = [:]
    private var pendingAppLaunches: [PendingAppLaunch] = []
    private var members: [UInt32: Member] = [:]
    private var away: [UInt32: Away] = [:]
    private var arriving: [UInt32: TimeInterval] = [:]
    private var windowMeta: [UInt32: WindowMeta] = [:]

    private var syncScheduled = false
    private var lastShowing: Set<UInt64> = []
    private var appliedBarPosition: TabBarPosition?
    private var appliedBarAutoHides = false
    /// Displays whose hiding bar is in view, with their windows making room for it.
    private var revealedBars: Set<UInt32> = []

    private var unsettled: Set<UInt32> = []
    private var userMoved: Set<UInt32> = []
    private var uncounted: Set<UInt32> = []
    private var settleWork: DispatchWorkItem?
    private var lastMouseUp: TimeInterval = -.infinity
    private var fight = FightGuard()

    private var delayedSync: (work: DispatchWorkItem, deadline: TimeInterval)?
    private var windowsChangedPending = false
    private var unreadRetries = 0
    private var lastUnread: Set<pid_t> = []
    private var unreadBudget = RetryBudget(limit: 6, period: 60)
    private var displaysFollowUp: DispatchWorkItem?
    private var placementRetry: DispatchWorkItem?
    private var placementBudget = RetryBudget(limit: 10, period: 30)

    private var swipeSwitcher = TabSwipeSwitcher()
    private var swipeDisplayID: UInt32?
    private var isResizingSplit = false
    private var lastSplitResizeApply: TimeInterval = 0
    private var pendingSplitResize: DispatchWorkItem?
    private var splitPresentWork: DispatchWorkItem?
    private var splitFitWork: DispatchWorkItem?
    private var suppressingFocusPartner = false
    private var followFocusWork: DispatchWorkItem?
    private var lastDesktopSwitch: TimeInterval = -.infinity
    /// When a showing desktop last lost its active tab, which makes macOS focus something else.
    private var lastActiveLost: TimeInterval = -.infinity

    private(set) var isOn = false
    /// Set while the screen is locked or asleep: tabs and the frame stay as they were until it's back.
    private var isHolding = false

    /// Whether the focused window belongs to a DeskTabs tab group (for the event tap).
    var onKeyTarget: ((Bool) -> Void)?
    private(set) var keyTarget = false {
        didSet { if keyTarget != oldValue { onKeyTarget?(keyTarget) } }
    }
    /// The focused window's id, or nil when there is none or its app hasn't reported it yet.
    private var focusedID: UInt32?
    /// The display whose tab bar has keyboard focus, as it does on a desktop without windows.
    private var barKeyDisplay: UInt32? {
        didSet { if barKeyDisplay != oldValue { updateKeyTarget(focusedID) } }
    }

    /// Emitted whenever any display's tab bar state changes.
    var onBarUpdate: (([UInt32: TabBarDisplayState]) -> Void)?
    /// Emitted when a multi-finger swipe begins so open hover previews dismiss immediately.
    var onSwipeBegan: (() -> Void)?
    /// Emitted when `⌃⌥T` (or bar `T`) requests the `+` app picker on a display.
    var onOpenAppPicker: ((UInt32) -> Void)?
    /// Emitted when `⌃⌥K` (or bar `K`) requests the unified quick switcher on a display.
    var onOpenQuickSwitcher: ((UInt32) -> Void)?

    /// Emitted when a display switches to a desktop without windows, so typing must not reach a parked one.
    var onEmptyDesktop: ((UInt32) -> Void)?

    /// Emitted when macOS refuses to open an app the user picked.
    var onLaunchFailed: ((LaunchFailure) -> Void)?

    init(windows: WindowController, barPosition: @escaping () -> TabBarPosition,
         barAutoHides: @escaping () -> Bool, feedback: Feedback) {
        self.windows = windows
        self.barPosition = barPosition
        self.barAutoHides = barAutoHides
        self.feedback = feedback
        watcher.onEvent = { [weak self] event in self?.handle(event) }
        badgeMonitor.onChange = { [weak self] in
            guard let self, self.isOn else { return }
            self.emitBarUpdate(displays: ScreenModel.current(), position: self.barPosition(), refreshMetadata: false)
        }
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            watcher.start()
            badgeMonitor.start()
            sync()
        } else {
            watcher.stop()
            badgeMonitor.stop()
            swipeSwitcher.reset()
            swipeDisplayID = nil
            settleWork?.cancel(); settleWork = nil
            delayedSync?.work.cancel(); delayedSync = nil
            displaysFollowUp?.cancel(); displaysFollowUp = nil
            pendingSplitResize?.cancel(); pendingSplitResize = nil
            splitPresentWork?.cancel(); splitPresentWork = nil
            splitFitWork?.cancel(); splitFitWork = nil
            followFocusWork?.cancel(); followFocusWork = nil
            placementRetry?.cancel(); placementRetry = nil
            suppressingFocusPartner = false
            pendingSplitLeft = [:]
            pendingAppLaunches = []
            isResizingSplit = false
            lastSplitResizeApply = 0
            unsettled = []; userMoved = []; uncounted = []; fight = FightGuard()
            windowsChangedPending = false; unreadRetries = 0; lastUnread = []
            tabMemory.flush()
            restoreAll()
            desktops.reset()
            keyTarget = false
            arriving = [:]
            lastShowing = []
            appliedBarPosition = nil
            revealedBars = []
            onBarUpdate?([:])
        }
    }

    /// A tab bar gained or lost keyboard focus. Bars can report in either order when focus moves between them.
    func barKeyChanged(_ isKey: Bool, onDisplay displayID: UInt32) {
        if isKey { barKeyDisplay = displayID } else if barKeyDisplay == displayID { barKeyDisplay = nil }
    }

    /// A hiding bar is coming into view or leaving. Only the windows in sight move; the rest follow when they're shown.
    /// Windows move and resize a little at a time, as if their edge were dragged, and as often as their app keeps up with.
    /// `shown` is how much of the bar is in view already, 0 to 1, for a slide that turns another one around.
    func slideWindows(barRevealed isRevealed: Bool, from shown: CGFloat, onDisplay displayID: UInt32) -> WindowSlide? {
        guard isOn, barAutoHides(), isRevealed != revealedBars.contains(displayID), canReadDesktop(),
              fullScreenMember(on: displayID) == nil, let key = currentKey(on: displayID), let group = groups[key],
              let display = ScreenModel.current().first(where: { $0.id == displayID }) else { return nil }
        let opposite = layout(of: display).contentFrame
        if isRevealed { revealedBars.insert(displayID) } else { revealedBars.remove(displayID) }
        let after = layout(of: display).contentFrame
        let before = Self.interpolate(opposite, after, isRevealed ? shown : 1 - shown)
        let inSight = Set([group.activeID, group.activeSplit?.leftID, group.activeSplit?.rightID, pendingSplitLeft[key]].compactMap { $0 })
            .filter { members[$0]?.fullScreen == nil && !fight.hasGivenUp(id: $0) }

        // A window that doesn't fill its pane, such as a terminal that resizes by whole lines, stays centered in it.
        var paths: [(id: UInt32, window: AXUIElement, from: CGRect, to: CGRect, isCentered: Bool)] = []
        for id in inSight {
            guard let window = members[id]?.window, let frame = AX.frame(of: window) else { continue }
            // Apps that settle on the new size late aren't fighting over it. A nil `lastSet` keeps the move watcher out.
            fight.userTouched(id: id)
            members[id]?.lastSet = nil
            members[id]?.fittedIn = nil
            let old = targetFrame(for: id, in: key, group: group, contentFrame: before)
            let target = targetFrame(for: id, in: key, group: group, contentFrame: after)
            let isCentered = frame.width < old.width - TabBarLayout.frameTolerance || frame.height < old.height - TabBarLayout.frameTolerance
            paths.append((id, window, isCentered ? old : frame, target, isCentered))
            windows.prepareToSlide(window)
        }
        var slow: Set<Int> = []
        var nextResize: [Int: TimeInterval] = [:]
        var settled: Set<UInt32> = []
        return WindowSlide(move: { [weak self] done in
            // Switching desktops or moving a tab away ends its window's part in this.
            guard let self, self.currentKey(on: displayID) == key else { return }
            for (i, path) in paths.enumerated() where path.from != path.to && !slow.contains(i) && self.members[path.id]?.group == key {
                let began = ProcessInfo.processInfo.systemUptime
                let resizes = path.from.size != path.to.size && (began >= nextResize[i] ?? 0 || (path.isCentered && done >= 1))
                if path.isCentered {
                    guard let step = self.windows.slideCentered(path.window, in: Self.interpolate(path.from, path.to, done),
                                                                resizes: resizes, settles: done >= 1) else {
                        slow.insert(i)
                        continue
                    }
                    if step.isSettled {
                        settled.insert(path.id)
                        self.members[path.id]?.fittedIn = path.to
                        self.members[path.id]?.lastSet = step.frame
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    if resizes { nextResize[i] = now + (now - began) }
                    continue
                }
                // A busy app would hold up the bar and the other pane, so its window waits for the end.
                guard self.windows.slide(path.window, to: Self.interpolate(path.from, path.to, done), resizes: resizes) else {
                    slow.insert(i)
                    continue
                }
                let now = ProcessInfo.processInfo.systemUptime
                // Resizing gets at most half the time; moving alone is cheap and keeps the window with the bar.
                if resizes { nextResize[i] = now + (now - began) }
            }
        }, finish: { [weak self] in
            guard let self, self.isOn else { return }
            for id in inSight where !settled.contains(id) && self.members[id]?.group == key { self.members[id]?.fittedIn = nil }
            self.placeShowing(force: false, only: inSight)
            if self.groups[key]?.split != nil { self.scheduleSplitFit() }
        }, pickerFrame: pendingSplitLeft[key] == nil ? nil : { done in
            TabBarLayout.splitPanes(in: Self.interpolate(before, after, done), ratio: SplitPair.defaultRatio).rightFrame
        })
    }

    func quit() {
        setOn(false)
    }

    func settingsChanged() {
        guard isOn else { return }
        if appliedBarPosition != barPosition() || appliedBarAutoHides != barAutoHides() {
            // A bar in view stays until the pointer leaves it, then slides away like any other time.
            if barAutoHides(), !appliedBarAutoHides { revealedBars = Set(ScreenModel.current().map(\.id)) }
            apply(forcePlacement: true)
        }
    }

    /// Also called when the screen wakes or unlocks. The follow-up covers state that settles just after.
    func displaysChanged() {
        guard isOn else { return }
        syncDisplays()
        displaysFollowUp?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.syncDisplays() } }
        displaysFollowUp = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func syncDisplays() {
        guard isOn, canReadDesktop() else { return }
        let displays = ScreenModel.current()
        for (key, group) in groups where !displays.contains(where: { $0.id == key.display }) {
            for item in group.items { leave(item.id) }
        }
        sync(force: true)
    }

    private func canReadDesktop() -> Bool {
        let usable = ScreenModel.state().isUsable
        if isHolding == usable {
            isHolding = !usable
            log.notice("\(usable ? "screen is back; checking windows again" : "screen locked or asleep; keeping tabs as they are", privacy: .public)")
        }
        return usable
    }

    func mouseUp() {
        lastMouseUp = ProcessInfo.processInfo.systemUptime
        guard isOn, !unsettled.isEmpty else { return }
        scheduleSettle()
    }

    /// Reads the live title (and refreshes browser tab label) for the hover preview card.
    func windowTitle(for id: UInt32) -> String? {
        guard let m = members[id] else { return nil }
        let live = Self.readTitle(of: m.window)
        if var meta = windowMeta[id] {
            if !live.isEmpty { meta.title = live }
            if BrowserLabel.isBrowser(bundleID: meta.bundleID) {
                meta.tabLabel = BrowserWindowInspector.tabLabel(
                    for: m.window, bundleID: meta.bundleID, appName: meta.appName, windowTitle: meta.title
                )
            }
            windowMeta[id] = meta
            return meta.title
        }
        return live.isEmpty ? nil : live
    }

    // MARK: - Tab interactions (click, close, drag-reorder, swipe, shortcuts)

    @discardableResult
    func select(windowID: UInt32, onDisplay displayID: UInt32) -> Bool {
        if let home = members[windowID]?.group, home.display == displayID, isParked(home) {
            return switchDesktop(to: home.desktop, at: home.place, selecting: windowID)
        }
        guard isOn, let m = members[windowID], m.group.display == displayID,
              let display = showingDisplay(of: m.group), var group = groups[m.group] else { return false }
        let wasPendingPicker = pendingSplitLeft.removeValue(forKey: m.group) != nil
        let previousSplit = group.activeSplit
        fight.userTouched(id: windowID)
        group.select(id: windowID)
        groups[m.group] = group
        if wasPendingPicker {
            apply(forcePlacement: true)
        }
        presentActiveSelection(in: m.group, on: display, previousSplit: previousSplit, focusActive: true)
        badgeMonitor.refreshSoon()
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(windowID)
        return true
    }

    @discardableResult
    func performSplit(_ command: SplitCommand, onDisplay displayID: UInt32) -> Bool {
        guard canSplit(command, onDisplay: displayID) else {
            // Over a full-screen window the best that can be done with a picked tab is going to it.
            if case .pair(let windowID, _) = command { return select(windowID: windowID, onDisplay: displayID) }
            if case .drag = command {
                // Full screen came up mid-drag, so the divider's own ending won't get through.
                pendingSplitResize?.cancel(); pendingSplitResize = nil
                isResizingSplit = false
            }
            return false
        }
        return switch command {
        case .toggle: toggleSplit(onDisplay: displayID)
        case .unsplit: rearrangeSplit(onDisplay: displayID) { $0.unsplit() }
        case .swapPanes: rearrangeSplit(onDisplay: displayID) { $0.swapSplitPanes() }
        case .resetRatio: setSplitRatio(onDisplay: displayID) { $0.setSplitRatio(SplitPair.defaultRatio) }
        case .nudge(let side):
            setSplitRatio(onDisplay: displayID) {
                $0.nudgeSplitRatio(by: side == .left ? -SplitPair.resizeStep : SplitPair.resizeStep)
            }
        case .drag(let ratio, let finished): dragSplit(onDisplay: displayID, ratio: ratio, finished: finished)
        case .pickPartner(let windowID): beginSplitPicker(windowID: windowID, onDisplay: displayID)
        case .completePick(let windowID): completeSplitPicker(rightWindowID: windowID, onDisplay: displayID)
        case .cancelPick: cancelSplitPicker(onDisplay: displayID)
        case .pair(let windowID, let side): split(windowID: windowID, side: side, onDisplay: displayID)
        }
    }

    /// Full-screen windows can't share the screen, nor can anything be arranged behind them.
    private func canSplit(_ command: SplitCommand, onDisplay displayID: UInt32) -> Bool {
        guard fullScreenMember(on: displayID) == nil else { return false }
        let active = currentKey(on: displayID).flatMap { groups[$0]?.activeID }
        let involved: [UInt32?] = switch command {
        case .toggle: [active]
        case .pickPartner(let id), .completePick(let id): [id]
        case .pair(let id, _): [id, active]
        default: []
        }
        return !involved.contains { $0.flatMap { members[$0]?.fullScreen } != nil }
    }

    /// Moves `windowID` into the left split pane and exposes the split-window picker in the open right space.
    private func beginSplitPicker(windowID: UInt32, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let m = members[windowID], m.group.display == displayID,
              showingDisplay(of: m.group) != nil, var group = groups[m.group],
              desktopWindows(of: m.group).count >= 2 else { return false }
        fight.userTouched(id: windowID)
        _ = group.unsplit()
        group.select(id: windowID)
        groups[m.group] = group
        pendingSplitLeft[m.group] = windowID
        apply(forcePlacement: true)
        Self.focusWindow(m.window)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: true)
        feedback.tick()
        updateKeyTarget(windowID)
        return true
    }

    /// Completes a pending split by placing `rightWindowID` in the right pane alongside the pending left window.
    private func completeSplitPicker(rightWindowID: UInt32, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        guard let leftID = pendingSplitLeft.removeValue(forKey: key),
              let display = showingDisplay(of: key), var group = groups[key] else { return false }
        guard group.setSplit(left: leftID, right: rightWindowID, ratio: SplitPair.defaultRatio) else {
            apply(forcePlacement: true)
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            return false
        }
        group.select(id: rightWindowID)
        groups[key] = group
        apply(forcePlacement: true)
        presentActiveSelection(in: key, on: display, previousSplit: nil, focusActive: true)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(rightWindowID)
        return true
    }

    /// Cancels a pending split picker and restores the left window to full width.
    private func cancelSplitPicker(onDisplay displayID: UInt32) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        guard pendingSplitLeft.removeValue(forKey: key) != nil,
              let display = showingDisplay(of: key) else { return false }
        apply(forcePlacement: true)
        presentActiveSelection(in: key, on: display, previousSplit: nil, focusActive: true)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        return true
    }

    /// Toggles side-by-side split view for the active tab on `displayID`.
    private func toggleSplit(onDisplay displayID: UInt32) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        if pendingSplitLeft[key] != nil {
            return cancelSplitPicker(onDisplay: displayID)
        }
        guard let group = groups[key] else { return false }
        if group.activeSplit != nil {
            return performSplit(.unsplit, onDisplay: displayID)
        }
        guard let activeID = group.activeID, group.items.count >= 2 else { return false }
        return beginSplitPicker(windowID: activeID, onDisplay: displayID)
    }

    /// Pairs `windowID` with the currently active tab on `displayID`, placing `windowID` on `side`.
    private func split(windowID: UInt32, side: SplitPane, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let m = members[windowID], m.group.display == displayID,
              let display = showingDisplay(of: m.group), var group = groups[m.group] else { return false }
        guard let activeID = group.activeID else { return false }
        if activeID == windowID {
            return toggleSplit(onDisplay: displayID)
        }
        let previousSplit = group.activeSplit
        let leftID = side == .left ? windowID : activeID
        let rightID = side == .left ? activeID : windowID
        let existingRatio = group.split?.ratio ?? SplitPair.defaultRatio
        guard group.setSplit(left: leftID, right: rightID, ratio: existingRatio) else { return false }
        group.select(id: windowID)
        groups[m.group] = group
        apply(forcePlacement: true)
        presentActiveSelection(in: m.group, on: display, previousSplit: previousSplit, focusActive: true)
        badgeMonitor.refreshSoon()
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(windowID)
        return true
    }

    /// Applies a change that moves windows between panes or back to full width.
    private func rearrangeSplit(onDisplay displayID: UInt32, _ change: (inout TabStrip) -> Bool) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        guard let display = showingDisplay(of: key), var group = groups[key], change(&group) else { return false }
        groups[key] = group
        apply(forcePlacement: true)
        presentActiveSelection(in: key, on: display, previousSplit: nil, focusActive: true)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        return true
    }

    /// Applies a change that only moves the divider of the active split.
    private func setSplitRatio(onDisplay displayID: UInt32, _ change: (inout TabStrip) -> Bool) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        guard let display = showingDisplay(of: key), var group = groups[key],
              group.activeSplit != nil, change(&group), let updated = group.activeSplit else { return false }
        groups[key] = group
        applySplitFrames(for: key, in: display, split: updated)
        scheduleSplitFit()
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        return true
    }

    /// Windows with a minimum width can refuse their pane and cover their partner. Once they have settled,
    /// moves the divider to the width they actually took.
    private func scheduleSplitFit() {
        splitFitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fitSplits() } }
        splitFitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func fitSplits() {
        splitFitWork = nil
        guard isOn, !isResizingSplit else { return }
        let displays = ScreenModel.current()
        var changed = false
        for display in displays where fullScreenMember(on: display.id) == nil {
            guard let key = currentKey(on: display.id) else { continue }
            guard var group = groups[key], let split = group.split, userMoved.isEmpty,
                  !fight.hasGivenUp(id: split.leftID), !fight.hasGivenUp(id: split.rightID),
                  let left = members[split.leftID].flatMap({ AX.frame(of: $0.window) }),
                  let right = members[split.rightID].flatMap({ AX.frame(of: $0.window) }) else { continue }
            let content = layout(of: display).contentFrame
            guard let ratio = TabBarLayout.splitRatio(fittingLeftWidth: left.width, rightWidth: right.width,
                                                      in: content, ratio: split.ratio),
                  group.setSplitRatio(ratio), let fitted = group.split else { continue }
            groups[key] = group
            applySplitFrames(for: key, in: display, split: fitted)
            changed = true
        }
        if changed { emitBarUpdate(displays: displays, position: barPosition(), refreshMetadata: false) }
    }

    /// Live-resizes the active split pair on `displayID` as the user drags the split divider.
    private func dragSplit(onDisplay displayID: UInt32, ratio: CGFloat, finished: Bool) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        guard let display = showingDisplay(of: key), var group = groups[key],
              group.activeSplit != nil else {
            if finished { isResizingSplit = false }
            return false
        }
        _ = group.setSplitRatio(ratio)
        groups[key] = group
        guard let updated = group.activeSplit else {
            if finished { isResizingSplit = false }
            return false
        }

        if finished {
            pendingSplitResize?.cancel()
            pendingSplitResize = nil
            applySplitFrames(for: key, in: display, split: updated)
            isResizingSplit = false
            scheduleSplitFit()
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            if abs(updated.ratio - SplitPair.defaultRatio) < 0.001 {
                feedback.tick()
            }
            return true
        }

        isResizingSplit = true
        let now = ProcessInfo.processInfo.systemUptime
        let minInterval: TimeInterval = 0.025
        if now - lastSplitResizeApply >= minInterval {
            pendingSplitResize?.cancel()
            pendingSplitResize = nil
            lastSplitResizeApply = now
            applySplitFrames(for: key, in: display, split: updated)
        } else if pendingSplitResize == nil {
            let delay = max(0.005, minInterval - (now - lastSplitResizeApply))
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingSplitResize = nil
                    guard self.isOn, let d = self.showingDisplay(of: key),
                          let g = self.groups[key], let s = g.activeSplit else { return }
                    self.lastSplitResizeApply = ProcessInfo.processInfo.systemUptime
                    self.applySplitFrames(for: key, in: d, split: s)
                }
            }
            pendingSplitResize = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        return true
    }

    /// Closes the window, or quits the app and its bundled background/helper processes when it's the app's last window.
    /// Never quits Finder or DeskTabs itself.
    @discardableResult
    func closeWindow(windowID: UInt32, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let m = members[windowID], m.group.display == displayID else { return false }
        let targetPID = Self.pid(of: m.window)
        let app = NSRunningApplication(processIdentifier: targetPID)
        let isProtected = app?.bundleIdentifier == "com.apple.finder" || app == NSRunningApplication.current

        let siblingWindows = members.values.filter { Self.pid(of: $0.window) == targetPID }.count
        if !isProtected, let app, siblingWindows <= 1 {
            Self.quitAppAndHelpers(app)
            feedback.tick()
            syncLater(after: 0.35)
            return true
        }

        if let closeButton = AX.element(m.window, kAXCloseButtonAttribute),
           AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success {
            feedback.tick()
            syncLater(after: 0.25)
            return true
        }
        Self.focusWindow(m.window)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            KeyPress.send(keyCode: 13, flags: .maskCommand)   // ⌘W
        }
        feedback.tick()
        syncLater(after: 0.35)
        return true
    }

    private static func quitAppAndHelpers(_ app: NSRunningApplication) {
        let mainPID = app.processIdentifier
        let bundlePath = app.bundleURL?.standardizedFileURL.path
        let helperPrefix = bundlePath.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        log.notice("quitting \(app.bundleIdentifier ?? "?", privacy: .public) and its background processes")
        _ = app.terminate()
        if let helperPrefix {
            for proc in NSWorkspace.shared.runningApplications where proc.processIdentifier != mainPID {
                if let path = proc.bundleURL?.standardizedFileURL.path, path.hasPrefix(helperPrefix) {
                    _ = proc.terminate()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                if !app.isTerminated {
                    let appEl = AXUIElementCreateApplication(mainPID)
                    let remaining: [AXUIElement] = AX.value(appEl, kAXWindowsAttribute) ?? []
                    if remaining.isEmpty { _ = app.terminate() }
                }
                if let helperPrefix {
                    for proc in NSWorkspace.shared.runningApplications
                    where proc.processIdentifier != mainPID && !proc.isTerminated {
                        if let path = proc.bundleURL?.standardizedFileURL.path, path.hasPrefix(helperPrefix) {
                            _ = proc.terminate()
                        }
                    }
                }
            }
        }
    }

    @discardableResult
    func move(windowID: UInt32, toIndex destination: Int, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let m = members[windowID], m.group.display == displayID,
              showingDisplay(of: m.group) != nil, var group = groups[m.group] else { return false }
        let oldSplit = group.split
        guard group.move(id: windowID, toIndex: destination) else { return false }
        tabMemory.update(at: m.group.place) { $0.confirm(windowID) }
        groups[m.group] = group
        if group.split != oldSplit {
            apply(forcePlacement: true)
        } else {
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        }
        feedback.tick()
        return true
    }

    @discardableResult
    func togglePin(windowID: UInt32, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let m = members[windowID], m.group.display == displayID,
              showingDisplay(of: m.group) != nil, var group = groups[m.group] else { return false }
        let oldSplit = group.split
        guard group.togglePin(id: windowID) else { return false }
        tabMemory.update(at: m.group.place) { $0.confirm(windowID) }
        groups[m.group] = group
        if group.split != oldSplit {
            apply(forcePlacement: true)
        } else {
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        }
        feedback.tick()
        return true
    }

    /// Launches, creates a new window for, or splits an application chosen from the `+` picker or quick switcher.
    func openApp(at url: URL, mode: AppLaunchMode = .open, onDisplay displayID: UInt32) {
        guard isOn else { return }
        var mode = mode
        if case .splitRight(let left, let newWindow) = mode,
           fullScreenMember(on: displayID) != nil
            || (left ?? currentKey(on: displayID).flatMap { groups[$0]?.activeID }).flatMap({ members[$0]?.fullScreen }) != nil {
            mode = newWindow ? .newWindow : .open
        }
        let launchMode = mode
        let standardizedURL = url.standardizedFileURL
        let bundleID = Bundle(url: standardizedURL)?.bundleIdentifier?.lowercased()
        let now = ProcessInfo.processInfo.systemUptime
        pendingAppLaunches.removeAll { $0.deadline < now }

        let targetKey = currentKey(on: displayID)
        var splitLeftID: UInt32?
        var pairsExistingWindow = false
        if case .splitRight(let explicitLeft, let newWindow) = mode, let key = targetKey {
            splitLeftID = explicitLeft ?? pendingSplitLeft[key] ?? groups[key]?.activeID
            pairsExistingWindow = !newWindow
        } else if let key = targetKey, pendingSplitLeft.removeValue(forKey: key) != nil {
            apply(forcePlacement: true)
        }

        // If splitting with an app that already has a window in this tab strip, pair with that window directly
        // unless the user asked for a new one.
        if pairsExistingWindow, let leftID = splitLeftID, let key = targetKey, let group = groups[key] {
            if let existingID = group.items.first(where: { item in
                guard item.id != leftID, let m = members[item.id], m.fullScreen == nil else { return false }
                let app = NSRunningApplication(processIdentifier: Self.pid(of: m.window))
                let idMatch = bundleID != nil && app?.bundleIdentifier?.lowercased() == bundleID
                let urlMatch = app?.bundleURL?.standardizedFileURL == standardizedURL
                return idMatch || urlMatch
            })?.id {
                pendingSplitLeft[key] = nil
                _ = split(windowID: existingID, side: .right, onDisplay: displayID)
                return
            }
        }

        if let key = targetKey {
            pendingAppLaunches.append(PendingAppLaunch(
                bundleID: bundleID,
                appURL: standardizedURL,
                targetGroup: key,
                splitWithLeftID: splitLeftID,
                deadline: now + 10
            ))
        }

        feedback.tick()

        let runningApp = NSWorkspace.shared.runningApplications.first { app in
            guard !app.isTerminated, app.activationPolicy == .regular else { return false }
            if let bundleID, app.bundleIdentifier?.lowercased() == bundleID { return true }
            return app.bundleURL?.standardizedFileURL == standardizedURL
        }

        let wantsNewWindow: Bool = {
            if case .newWindow = mode { return true }
            return splitLeftID != nil
        }()

        if let runningApp, wantsNewWindow {
            Self.openNewWindow(of: runningApp)
            syncLater(after: 0.25)
            syncLater(after: 0.7)
            return
        }

        // All its windows are on other desktops: open a new one here, or go to an existing one if it can't.
        if let runningApp, let key = targetKey {
            let existing = members.filter { Self.pid(of: $0.value.window) == runningApp.processIdentifier }
            if let window = existing.first, existing.values.allSatisfy({ isParked($0.group) }) {
                if Self.pressNewWindowMenuItem(in: AXUIElementCreateApplication(runningApp.processIdentifier), titles: Self.newWindowTitles) {
                    runningApp.activate()
                    syncLater(after: 0.25)
                    syncLater(after: 0.7)
                    return
                }
                if window.value.group.place == key.place {
                    pendingAppLaunches.removeAll { $0.appURL == standardizedURL }
                    switchDesktop(to: window.value.group.desktop, at: key.place, selecting: window.key)
                    return
                }
            }
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, error in
            if let error {
                log.error("failed to open app \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                let reason = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.pendingAppLaunches.removeAll { $0.appURL == standardizedURL }
                        self.onLaunchFailed?(LaunchFailure(url: url, mode: launchMode, displayID: displayID, reason: reason))
                    }
                }
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scheduleSync()
                    self?.syncLater(after: 0.35)
                }
            }
        }
    }

    private static func openNewWindow(of app: NSRunningApplication) {
        app.activate()
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if pressNewWindowMenuItem(in: axApp, titles: newWindowTitles + ["new private window", "new document", "new"]) {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            KeyPress.send(keyCode: CGKeyCode(Hotkeys.nKey), flags: .maskCommand)
        }
    }

    private static let newWindowTitles = ["new window", "new browser window", "new finder window"]

    private static func pressNewWindowMenuItem(in axApp: AXUIElement, titles preferredTitles: [String]) -> Bool {
        guard let menuBar = AX.element(axApp, kAXMenuBarAttribute),
              let topItems: [AXUIElement] = AX.value(menuBar, kAXChildrenAttribute) else { return false }
        for topItem in topItems {
            let topTitle = (AX.value(topItem, kAXTitleAttribute) as String?)?.lowercased() ?? ""
            guard topTitle == "file" || topTitle == "shell" else { continue }
            guard let menus: [AXUIElement] = AX.value(topItem, kAXChildrenAttribute),
                  let menu = menus.first,
                  let items: [AXUIElement] = AX.value(menu, kAXChildrenAttribute) else { continue }
            for preferred in preferredTitles {
                if let match = items.first(where: {
                    let title = (AX.value($0, kAXTitleAttribute) as String?)?.lowercased() ?? ""
                    let enabled: Bool = AX.value($0, kAXEnabledAttribute) ?? true
                    return enabled && title == preferred
                }) {
                    return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    /// Multi-finger horizontal swipe switches one tab left or right on the display under `point`.
    func swipe(_ event: SwipeEvent, at point: CGPoint) {
        guard isOn else { return }
        if case .began = event {
            onSwipeBegan?()
            swipeDisplayID = Displays.display(containing: point, in: ScreenModel.current())?.id
        }
        guard let step = swipeSwitcher.feed(event) else { return }
        let displays = ScreenModel.current()
        let displayID = swipeDisplayID ?? Displays.display(containing: point, in: displays)?.id ?? displays.first?.id
        guard let displayID else { return }
        switch step {
        case .tab(let side): _ = stepTab(toward: side, onDisplay: displayID, crossesDisplays: false)
        case .desktop(let step): _ = performDesktop(.step(step), onDisplay: displayID)
        }
    }

    /// Global shortcuts (`⌃` + arrows, `⌃1–9`, `⌃⌥↑/↓`, `super + ←/→`, `super + ⇧ + ←/→`, `super + 1–9`, split shortcuts).
    /// They act where keyboard focus is, and do nothing when there is nowhere to go from there.
    @discardableResult
    func perform(_ action: TabAction) -> Bool {
        guard isOn, let (display, tab) = shortcutTarget(), let key = currentKey(on: display.id) else { return false }
        switch action {
        case .select(let side):
            return stepTab(toward: side, onDisplay: display.id, crossesDisplays: true)
        case .swap(let side):
            return tab.map { swapTab($0, in: key, on: display, toward: side, crossesDisplays: true) } ?? false
        case .selectTab(let number):
            return selectNumber(number, in: key, on: display)
        case .split(let command):
            return performSplit(command, onDisplay: display.id)
        case .openAppPicker:
            onOpenAppPicker?(display.id)
            return true
        case .openQuickSwitcher:
            openQuickSwitcher(onDisplay: display.id)
            return true
        case .desktop(let step):
            return performDesktop(.step(step), onDisplay: display.id)
        case .moveToDesktop(let step):
            return tab.map { moveTab($0, toward: step, from: key) } ?? false
        }
    }

    /// The display a shortcut is for, and the tab it may move: the tab bar's when that has keyboard focus, else the
    /// focused window's. Only a window that isn't a tab leaves it to the pointer.
    private func shortcutTarget() -> (display: Display, tab: UInt32?)? {
        let displays = ScreenModel.current()
        if let display = displays.first(where: { $0.id == barKeyDisplay }) {
            return (display, currentKey(on: display.id).flatMap { groups[$0]?.activeID })
        }
        // `focusedID` covers an app too busy to say which of its windows has focus.
        if let id = AppDelegate.focusedWindow().flatMap(Spaces.windowNumber(of:)) ?? focusedID, let key = members[id]?.group,
           let display = displays.first(where: { $0.id == key.display && homeSpace(on: $0.id) == key.space }) {
            // Just after a switch, focus can still be on a window that is already out of sight.
            return (display, isParked(key) ? nil : id)
        }
        let pointer = CGEvent(source: nil)?.location ?? .zero
        return (Displays.display(containing: pointer, in: displays) ?? displays.first).map { ($0, nil) }
    }

    /// Titles change without notice, so they are read again right before the user searches them.
    private func openQuickSwitcher(onDisplay displayID: UInt32) {
        var busy: Set<pid_t> = []
        for (id, m) in members where windowMeta[id] != nil && !busy.contains(Self.pid(of: m.window)) {
            guard let title = AX.value(m.window, kAXTitleAttribute) as String? else {
                busy.insert(Self.pid(of: m.window))
                continue
            }
            let live = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !live.isEmpty { windowMeta[id]?.title = live }
        }
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        onOpenQuickSwitcher?(displayID)
    }

    /// Handles keyboard input when the DeskTabs tab bar itself is the active (key) window.
    @discardableResult
    func handleBarKey(_ action: TabBarKeyAction, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let key = currentKey(on: displayID) else { return false }
        // These also work on a desktop without tabs.
        switch action {
        case .openAppPicker:
            onOpenAppPicker?(displayID)
            return true
        case .openQuickSwitcher:
            openQuickSwitcher(onDisplay: displayID)
            return true
        case .desktop(let step):
            return performDesktop(.step(step), onDisplay: displayID)
        default:
            break
        }
        guard let display = showingDisplay(of: key), var group = groups[key], !group.items.isEmpty else { return false }
        let activeID = group.activeID ?? group.items[0].id
        switch action {
        case .select(let side):
            let previousSplit = group.activeSplit
            guard group.step(toward: side) != nil else { return false }
            groups[key] = group
            presentActiveSelection(in: key, on: display, previousSplit: previousSplit, focusActive: false)
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
        case .swap(let side):
            let oldSplit = group.split
            guard group.swap(id: activeID, toward: side) else { return false }
            groups[key] = group
            if group.split != oldSplit {
                apply(forcePlacement: true)
            } else {
                emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            }
            feedback.tick()
            return true
        case .selectTab(let number):
            let previousSplit = group.activeSplit
            guard group.selectNumber(number) != nil else { return false }
            groups[key] = group
            presentActiveSelection(in: key, on: display, previousSplit: previousSplit, focusActive: false)
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
        case .split(let command):
            return performSplit(command, onDisplay: displayID)
        case .openAppPicker, .openQuickSwitcher, .desktop:
            return false
        case .activate:
            guard let m = members[activeID] else { return false }
            Self.focusWindow(m.window)
            feedback.tick()
            updateKeyTarget(activeID)
            return true
        case .dismiss:
            guard let m = members[activeID] else { return false }
            Self.focusWindow(m.window)
            updateKeyTarget(activeID)
            return true
        }
    }

    // MARK: - Desktops

    @discardableResult
    func performDesktop(_ command: DesktopCommand, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let place = currentKey(on: displayID)?.place else { return false }
        if fullScreenMember(on: displayID) != nil {
            // Only a window can take macOS out of the full-screen Space, so a desktop without any can't be shown.
            let target: Int? = switch command {
            case .select(let id): id
            case .step(let step): desktops.list(at: place).neighbor(step)
            default: nil
            }
            guard let target, let strip = groups[GroupKey(place: place, desktop: target)],
                  strip.items.contains(where: { members[$0.id]?.fullScreen == nil }) else { return false }
        }
        switch command {
        case .select(let id):
            return switchDesktop(to: id, at: place)
        case .step(let step):
            guard let id = desktops.list(at: place).neighbor(step) else { return false }
            return switchDesktop(to: id, at: place)
        case .create(let name):
            var created: Int?
            desktops.update(at: place) { created = $0.add(name: name) }
            return created.map { switchDesktop(to: $0, at: place) } ?? false
        case .rename(let id, let name):
            var renamed = false
            desktops.update(at: place) { renamed = $0.rename(id: id, to: name) }
            guard renamed else { return false }
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            return true
        case .delete(let id):
            return deleteDesktop(id, at: place)
        case .moveTab(let windowID, let target):
            guard let targetPlace = currentKey(on: target.display)?.place else { return false }
            return targetPlace == place ? moveTab(windowID, toDesktop: target.desktop, at: place)
                : moveTab(windowID, from: place, to: GroupKey(place: targetPlace, desktop: target.desktop))
        case .moveAllTabs(let target):
            guard let targetPlace = currentKey(on: target.display)?.place else { return false }
            return moveAllTabs(from: place, to: GroupKey(place: targetPlace, desktop: target.desktop))
        case .moveTabToNew(let windowID, let name):
            guard let m = members[windowID], m.group.place == place, m.fullScreen == nil else { return false }
            var created: Int?
            desktops.update(at: place) { created = $0.add(name: name) }
            return created.map { moveTab(windowID, toDesktop: $0, at: place) } ?? false
        }
    }

    /// Sends a tab to another desktop and stays on this one.
    private func moveTab(_ windowID: UInt32, toDesktop id: Int, at place: DesktopPlace) -> Bool {
        let showing = activeKey(at: place), destination = GroupKey(place: place, desktop: id)
        guard members[windowID]?.group.place == place, desktops.list(at: place).contains(id: id),
              let display = showingDisplay(of: showing) else { return false }
        let wasActive = groups[showing]?.activeID == windowID
        guard moveIntoGroup(windowID, destination, at: nil) else { return false }
        if wasActive {
            showActiveDesktop(at: place, on: display)
        } else {
            apply(forcePlacement: false)
        }
        feedback.tick()
        return true
    }

    /// Moves a tab to the next or previous desktop on its display and shows it there.
    private func moveTab(_ windowID: UInt32, toward step: DesktopStep, from source: GroupKey) -> Bool {
        guard canReadDesktop(), let id = desktops.list(at: source.place).neighbor(step),
              moveIntoGroup(windowID, GroupKey(place: source.place, desktop: id), at: nil) else { return false }
        return switchDesktop(to: id, at: source.place, selecting: windowID)
    }

    /// Moves a tab to a desktop on another display.
    private func moveTab(_ windowID: UInt32, from place: DesktopPlace, to destination: GroupKey) -> Bool {
        let source = activeKey(at: place)
        guard members[windowID]?.group == source, let display = showingDisplay(of: source),
              desktops.list(at: destination.place).contains(id: destination.desktop) else { return false }
        let wasActive = groups[source]?.activeID == windowID
        guard moveIntoGroup(windowID, destination, at: nil) else { return false }
        finishMove(from: source, on: display, to: destination, refocus: wasActive)
        return true
    }

    /// Moves the showing desktop's tabs to another desktop, keeping their order, pins and split. Full-screen ones stay.
    private func moveAllTabs(from place: DesktopPlace, to destination: GroupKey) -> Bool {
        let source = activeKey(at: place)
        guard source != destination, let display = showingDisplay(of: source), canReceive(at: destination.place, from: place),
              desktops.list(at: destination.place).contains(id: destination.desktop),
              var strip = groups[source], !desktopWindows(of: source).isEmpty else { return false }
        var staying = strip
        for item in strip.items {
            if members[item.id]?.fullScreen != nil { strip.remove(id: item.id) } else { staying.remove(id: item.id) }
        }
        groups[source] = staying.items.isEmpty ? nil : staying
        pendingSplitLeft[source] = nil
        groups[destination, default: TabStrip()].absorb(strip)
        if let active = strip.activeID { groups[destination]?.select(id: active) }
        let settled = ProcessInfo.processInfo.systemUptime + 2
        for item in strip.items {
            members[item.id]?.group = destination
            members[item.id]?.lastSet = nil
            members[item.id]?.fittedIn = nil
            members[item.id]?.parkedAt = nil
            fight.userTouched(id: item.id)
            arriving[item.id] = settled
        }
        finishMove(from: source, on: display, to: destination, refocus: true)
        return true
    }

    /// Shows where tabs went: focus follows them to a desktop that is showing, and otherwise stays on this one.
    private func finishMove(from source: GroupKey, on display: Display, to destination: GroupKey, refocus: Bool) {
        if let destinationDisplay = showingDisplay(of: destination) {
            apply(forcePlacement: false)
            // Bring this display's next tab forward without giving it focus.
            preferDesktopWindow(in: source)
            presentActiveSelection(in: source, on: display, previousSplit: nil, focusActive: false)
            focusActiveTab(of: destination, on: destinationDisplay)
        } else if refocus {
            showActiveDesktop(at: source.place, on: display)
            // An emptied display with one desktop has no tab bar to take focus, which would stay on a parked window.
            if desktopWindows(of: source).isEmpty, desktops.list(at: source.place).items.count == 1,
               let other = ScreenModel.current().first(where: { $0.id == destination.display }) {
                focusActiveTab(of: activeKey(at: destination.place), on: other)
            }
        } else {
            apply(forcePlacement: false)
        }
        feedback.tick()
    }

    /// Removes a desktop and hands its tabs to its neighbor. No window closes.
    private func deleteDesktop(_ id: Int, at place: DesktopPlace) -> Bool {
        guard let display = showingDisplay(of: activeKey(at: place)) else { return false }
        var neighbor: Int?
        desktops.update(at: place) { neighbor = $0.remove(id: id) }
        guard let neighbor else { return false }
        let source = GroupKey(place: place, desktop: id), destination = GroupKey(place: place, desktop: neighbor)
        pendingSplitLeft[source] = nil
        if let strip = groups.removeValue(forKey: source) {
            groups[destination, default: TabStrip()].absorb(strip)
            for item in strip.items { members[item.id]?.group = destination }
        }
        showActiveDesktop(at: place, on: display)
        feedback.tick()
        return true
    }

    /// Shows another desktop, optionally on a particular tab. Its windows come forward before the old ones are parked,
    /// so the change happens behind them.
    @discardableResult
    private func switchDesktop(to id: Int, at place: DesktopPlace, selecting windowID: UInt32? = nil) -> Bool {
        let outgoing = activeKey(at: place)
        let list = desktops.list(at: place)
        guard isOn, canReadDesktop(), list.activeID != id, list.contains(id: id),
              let display = showingDisplay(of: outgoing) else { return false }
        pendingSplitLeft[outgoing] = nil
        desktops.update(at: place) { $0.select(id: id) }
        if let windowID { groups[activeKey(at: place)]?.select(id: windowID) }
        showActiveDesktop(at: place, on: display, selecting: windowID)
        feedback.tick()
        return true
    }

    /// A group's tabs whose windows are on its desktop rather than in full screen.
    private func desktopWindows(of key: GroupKey) -> [UInt32] {
        groups[key]?.items.map(\.id).filter { members[$0]?.fullScreen == nil } ?? []
    }

    /// Showing a desktop shouldn't jump to a full-screen window, so another tab becomes active when there is one.
    private func preferDesktopWindow(in key: GroupKey) {
        guard let active = groups[key]?.activeID, members[active]?.fullScreen != nil,
              let other = desktopWindows(of: key).first else { return }
        groups[key]?.select(id: other)
    }

    /// Brings the place's active desktop into its frames and focus, then parks everything else there.
    /// Only a full-screen window picked with `selecting` gets focus.
    private func showActiveDesktop(at place: DesktopPlace, on display: Display, selecting windowID: UInt32? = nil) {
        splitPresentWork?.cancel(); splitPresentWork = nil
        followFocusWork?.cancel(); followFocusWork = nil
        suppressingFocusPartner = false
        lastDesktopSwitch = ProcessInfo.processInfo.systemUptime
        let key = activeKey(at: place)
        let incoming = groups[key]?.items.map(\.id) ?? []
        let settled = ProcessInfo.processInfo.systemUptime + 2
        for id in incoming where members[id]?.parkedAt != nil {
            fight.userTouched(id: id)
            members[id]?.lastSet = nil
            members[id]?.fittedIn = nil
            members[id]?.parkedAt = nil
            arriving[id] = settled
        }
        if windowID == nil { preferDesktopWindow(in: key) }
        placeShowing(force: false)
        if windowID == nil, desktopWindows(of: key).isEmpty {
            updateKeyTarget(nil)
            onEmptyDesktop?(display.id)
        } else {
            focusActiveTab(of: key, on: display)
        }
        parkHidden(force: false)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
    }

    /// Focuses a showing desktop's active tab, or its tab bar when it has none, so typing can't reach a parked window.
    private func focusActiveTab(of key: GroupKey, on display: Display) {
        if let activeID = groups[key]?.activeID {
            presentActiveSelection(in: key, on: display, previousSplit: nil, focusActive: true)
            updateKeyTarget(activeID)
        } else {
            updateKeyTarget(nil)
            onEmptyDesktop?(display.id)
        }
    }

    /// A window on another desktop got focus. Waits a moment, because macOS also does this by itself when the active
    /// window closes, then shows that window's desktop or takes focus back.
    private func followFocus(to id: UInt32, in home: GroupKey) {
        guard showingDisplay(of: activeKey(at: home.place)) != nil else { return }
        let previous = groups[activeKey(at: home.place)]?.activeID.flatMap { members[$0]?.window }
        settleFocus(on: id, in: home, previous: previous, waited: 0)
    }

    private func settleFocus(on id: UInt32, in home: GroupKey, previous: AXUIElement?, waited: TimeInterval) {
        let delay = 0.15
        followFocusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.followFocusWork = nil
                guard self.members[id]?.group == home, self.isParked(home) else { return }
                let stillFocused = AppDelegate.focusedWindow().flatMap(Spaces.windowNumber(of:)) == id
                let now = ProcessInfo.processInfo.systemUptime
                let activeExists = previous.map(Self.isInUse) ?? true
                    && now - self.lastActiveLost >= DesktopFollow.settleTime
                let showing = self.activeKey(at: home.place)
                let waited = waited + delay
                switch DesktopFollow.decide(stillFocused: stillFocused, previousActiveExists: activeExists,
                                            sinceSwitch: now - self.lastDesktopSwitch,
                                            launchPending: self.isLaunching(id, into: showing), waited: waited) {
                case .ignore: break
                case .wait: self.settleFocus(on: id, in: home, previous: previous, waited: waited)
                case .follow: self.switchDesktop(to: home.desktop, at: home.place, selecting: id)
                case .takeBack:
                    guard let display = self.showingDisplay(of: showing) else { return }
                    self.focusActiveTab(of: showing, on: display)
                }
            }
        }
        followFocusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Whether the user just asked the window's app for a window on `key`'s desktop.
    private func isLaunching(_ id: UInt32, into key: GroupKey) -> Bool {
        guard let m = members[id], let app = NSRunningApplication(processIdentifier: Self.pid(of: m.window)) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        return pendingAppLaunches.contains {
            $0.targetGroup == key && $0.deadline >= now
                && (($0.bundleID != nil && $0.bundleID == app.bundleIdentifier?.lowercased())
                    || $0.appURL == app.bundleURL?.standardizedFileURL)
        }
    }

    /// Still open, and neither minimized nor hidden with its app.
    private static func isInUse(_ window: AXUIElement) -> Bool {
        !isGone(window) && !AppActions.isMinimized(window)
            && NSRunningApplication(processIdentifier: pid(of: window))?.isHidden != true
    }

    // MARK: - Navigation & cross-display helpers

    private func stepTab(toward side: TabSide, onDisplay displayID: UInt32, crossesDisplays: Bool) -> Bool {
        let displays = ScreenModel.current()
        guard let display = displays.first(where: { $0.id == displayID }),
              let key = currentKey(on: displayID) else { return false }
        if var group = groups[key] {
            let wasPendingPicker = pendingSplitLeft.removeValue(forKey: key) != nil
            let previousSplit = group.activeSplit
            if let nextID = group.step(toward: side), members[nextID] != nil {
                groups[key] = group
                if wasPendingPicker { apply(forcePlacement: true) }
                presentActiveSelection(in: key, on: display, previousSplit: previousSplit, focusActive: true)
                emitBarUpdate(displays: displays, position: barPosition(), refreshMetadata: false)
                feedback.tick()
                updateKeyTarget(nextID)
                return true
            }
        }
        guard crossesDisplays,
              let nextDisplay = Displays.adjacent(to: display, toward: side == .left ? .left : .right, in: displays),
              let nextGroup = currentKey(on: nextDisplay.id).flatMap({ groups[$0] }),
              let targetID = nextGroup.activeID ?? (side == .right ? nextGroup.items.first?.id : nextGroup.items.last?.id),
              let m = members[targetID] else { return false }
        Self.focusWindow(m.window)
        feedback.tick()
        updateKeyTarget(targetID)
        return true
    }

    private func swapTab(_ id: UInt32, in key: GroupKey, on display: Display, toward side: TabSide,
                         crossesDisplays: Bool) -> Bool {
        guard var group = groups[key] else { return false }
        let oldSplit = group.split
        if group.swap(id: id, toward: side) {
            tabMemory.update(at: key.place) { $0.confirm(id) }
            groups[key] = group
            if group.split != oldSplit {
                apply(forcePlacement: true)
            } else {
                emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            }
            feedback.tick()
            return true
        }
        guard crossesDisplays else { return false }
        let displays = ScreenModel.current()
        guard let nextDisplay = Displays.adjacent(to: display, toward: side == .left ? .left : .right, in: displays),
              let destKey = currentKey(on: nextDisplay.id) else { return false }
        let insertAt = side == .right ? 0 : (groups[destKey]?.items.count ?? 0)
        guard moveIntoGroup(id, destKey, at: insertAt) else { return false }
        apply(forcePlacement: true)
        // Bring this display's next tab forward without giving it focus.
        presentActiveSelection(in: key, on: display, previousSplit: nil, focusActive: false)
        if let w = members[id]?.window { Self.focusWindow(w) }
        feedback.tick()
        return true
    }

    private func selectNumber(_ number: Int, in key: GroupKey, on display: Display) -> Bool {
        guard var group = groups[key] else { return false }
        let wasPendingPicker = pendingSplitLeft.removeValue(forKey: key) != nil
        let previousSplit = group.activeSplit
        guard let targetID = group.selectNumber(number), members[targetID] != nil else { return false }
        groups[key] = group
        if wasPendingPicker { apply(forcePlacement: true) }
        presentActiveSelection(in: key, on: display, previousSplit: previousSplit, focusActive: true)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(targetID)
        return true
    }

    @discardableResult
    private func moveIntoGroup(_ id: UInt32, _ destKey: GroupKey, at index: Int?) -> Bool {
        guard let from = members[id]?.group, from != destKey, members[id]?.fullScreen == nil,
              canReceive(at: destKey.place, from: from.place), var m = takeOut(id) else { return false }
        var dest = groups[destKey] ?? TabStrip()
        dest.insert(id, at: index)
        dest.select(id: id)
        groups[destKey] = dest
        m.group = destKey
        m.lastSet = nil
        m.fittedIn = nil
        m.parkedAt = nil
        members[id] = m
        arriving[id] = ProcessInfo.processInfo.systemUptime + 2
        return true
    }

    /// A window can't be put on a display that is showing a full-screen one.
    private func canReceive(at place: DesktopPlace, from source: DesktopPlace) -> Bool {
        place == source || fullScreenMember(on: place.display) == nil
    }

    // MARK: - Watcher events & settle

    private func handle(_ event: WindowWatcher.Event) {
        switch event {
        case .windowsChanged: windowsChangedPending = true; scheduleSync()
        case .spaceChanged: scheduleSync()
        case .focused(let window): updateKeyTarget(Spaces.windowNumber(of: window)); checkUntabbed(window); focus(window)
        case .focusedNone: updateKeyTarget(nil)
        case .frameChanged(let window): frameChanged(window)
        }
    }

    /// A window can come back without its app reporting a new one, as when an app returns from the menu bar.
    private func checkUntabbed(_ window: AXUIElement) {
        if let id = Spaces.windowNumber(of: window), members[id] != nil { return }
        let pid = Self.pid(of: window)
        guard pid != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular else { return }
        windowsChangedPending = true
        scheduleSync()
    }

    private func focus(_ window: AXUIElement) {
        guard !suppressingFocusPartner else { return }
        guard let id = Spaces.windowNumber(of: window), let key = members[id]?.group else { return }
        if isParked(key) { followFocus(to: id, in: key); return }
        guard let display = showingDisplay(of: key), var group = groups[key] else { return }
        let previousSplit = group.activeSplit
        let changed = group.activeID != id
        if let pendingLeft = pendingSplitLeft[key], pendingLeft != id {
            pendingSplitLeft[key] = nil
            apply(forcePlacement: true)
        }
        group.select(id: id)
        groups[key] = group
        let reclaimed = fight.hasGivenUp(id: id)
        if reclaimed {
            fight.userTouched(id: id)
        }
        // It may have been out of sight when a hiding bar last came or went.
        if reclaimed || barAutoHides() { ensureFrame(for: id, in: display, hasWindows: true) }
        if previousSplit == nil, let split = group.activeSplit,
           let partnerID = split.partner(of: id), let partner = members[partnerID] {
            ensureFrame(for: partnerID, in: display, hasWindows: true)
            raiseSplitPair(activeWindow: window, activeID: id, partnerWindow: partner.window)
        }
        badgeMonitor.refreshSoon()
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: changed || reclaimed)
    }

    private func frameChanged(_ window: AXUIElement) {
        guard !windows.isApplyingGroup, !isResizingSplit, let id = Spaces.windowNumber(of: window) else { return }
        if let parkedAt = members[id]?.parkedAt {
            // Another app moved a parked window back into view.
            if let frame = AX.frame(of: window), !TabBarLayout.isParked(frame, at: parkedAt) {
                members[id]?.parkedAt = nil
                retryPlacement(busy: false)
            }
            return
        }
        guard let lastSet = members[id]?.lastSet, let frame = AX.frame(of: window),
              !TabBarLayout.framesMatch(frame, lastSet) else { return }
        unsettled.insert(id)
        if isUserMoving(frame) { userMoved.insert(id) }
        scheduleSettle()
    }

    private func isUserMoving(_ frame: CGRect) -> Bool {
        let mouse = Self.leftButtonDown || ProcessInfo.processInfo.systemUptime - lastMouseUp < 0.3
        guard mouse, let pointer = CGEvent(source: nil)?.location else { return false }
        return frame.insetBy(dx: -8, dy: -8).contains(pointer)
    }

    private static var leftButtonDown: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }

    private func scheduleSettle() {
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settle() } }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func settle() {
        settleWork = nil
        guard isOn, !unsettled.isEmpty, canReadDesktop() else { return }
        if windows.isApplyingGroup || Self.leftButtonDown { scheduleSettle(); return }
        let ids = unsettled, byUser = userMoved, notCounted = uncounted
        unsettled = []; userMoved = []; uncounted = []
        let now = ProcessInfo.processInfo.systemUptime
        let displays = ScreenModel.current()
        var needsApply = false
        for id in ids {
            guard let m = members[id], let lastSet = m.lastSet, m.fullScreen == nil,
                  let display = showingDisplay(of: m.group, among: displays), fullScreenMember(on: display.id) == nil,
                  let frame = AX.frame(of: m.window), !TabBarLayout.framesMatch(frame, lastSet) else { continue }
            // It grew because it is going full screen.
            if AX.isFullScreen(m.window) { scheduleSync(); continue }
            let decision = WindowRehome.decide(frame: frame, space: Spaces.space(of: m.window),
                                               groupSpace: m.group.space, groupDisplay: m.group.display,
                                               arriving: arriving[id] != nil, displays: displays)
            switch decision {
            case .stay: break
            case .resync: scheduleSync(); continue
            case .join(let otherDisplayID):
                if let otherDisplay = displays.first(where: { $0.id == otherDisplayID }),
                   let otherKey = currentKey(on: otherDisplay.id), moveIntoGroup(id, otherKey, at: nil) {
                    needsApply = true
                }
                continue
            }
            if byUser.contains(id) {
                fight.userTouched(id: id)
                // If user directly resized a split pane's inner edge, sync the split ratio & partner pane.
                if var group = groups[m.group], let split = group.activeSplit, let pane = split.pane(for: id) {
                    let barSplit = layout(of: display)
                    let content = barSplit.contentFrame
                    let resizedInnerEdge: CGFloat? = switch pane {
                    case .left where abs(frame.minX - content.minX) <= 24 && abs(frame.width - lastSet.width) > 4:
                        frame.maxX + TabBarLayout.splitGap / 2
                    case .right where abs(frame.maxX - content.maxX) <= 24 && abs(frame.width - lastSet.width) > 4:
                        frame.minX - TabBarLayout.splitGap / 2
                    default:
                        nil
                    }
                    if let dividerMidX = resizedInnerEdge {
                        let newRatio = TabBarLayout.splitRatio(forDividerMidX: dividerMidX, in: content)
                        if group.setSplitRatio(newRatio) {
                            groups[m.group] = group
                            members[split.leftID]?.lastSet = nil
                            members[split.leftID]?.fittedIn = nil
                            members[split.rightID]?.lastSet = nil
                            members[split.rightID]?.fittedIn = nil
                            needsApply = true
                            continue
                        }
                    }
                }
            } else if notCounted.contains(id) ? fight.correctedAfterFailedSet(id: id, at: now) : fight.corrected(id: id, at: now) {
                members[id]?.lastSet = frame
                continue
            }
            members[id]?.lastSet = nil
            members[id]?.fittedIn = nil
            needsApply = true
        }
        if needsApply { apply(forcePlacement: false) }
    }

    private func updateKeyTarget(_ id: UInt32?) {
        focusedID = id
        let frontPID = id == nil ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        keyTarget = TabHotkeys.takesKeys(focusedIsTab: id.map { members[$0] != nil },
                                         frontAppHasTab: members.values.contains { Self.pid(of: $0.window) == frontPID },
                                         barIsKey: barKeyDisplay != nil)
    }

    // MARK: - Sync & Layout

    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.sync() } }
    }

    private func syncLater(after delay: TimeInterval) {
        let deadline = ProcessInfo.processInfo.systemUptime + delay
        if let pending = delayedSync, pending.deadline <= deadline { return }
        delayedSync?.work.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.delayedSync = nil
                self?.scheduleSync()
            }
        }
        delayedSync = (work, deadline)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func showingDisplays() -> [UInt64: [Display]] {
        var showing: [UInt64: [Display]] = [:]
        for d in ScreenModel.current() { if let s = Spaces.current(on: d.id) { showing[s, default: []].append(d) } }
        return showing
    }

    private static func display(showing space: UInt64, for frame: CGRect, in showing: [UInt64: [Display]]) -> Display? {
        guard let displays = showing[space], let first = displays.first else { return nil }
        return displays.count == 1 ? first : Displays.display(for: frame, in: displays) ?? first
    }

    private func showingDisplay(of key: GroupKey, among displays: [Display] = ScreenModel.current()) -> Display? {
        guard !isParked(key) else { return nil }
        return displays.first { $0.id == key.display && homeSpace(on: $0.id) == key.space }
    }

    /// The tab whose full-screen Space a display is showing.
    private func fullScreenMember(on displayID: UInt32) -> UInt32? {
        guard members.values.contains(where: { $0.fullScreen?.space != nil }),
              let space = Spaces.current(on: displayID) else { return nil }
        return members.first { $0.value.fullScreen?.space == space && $0.value.group.display == displayID }?.key
    }

    /// The Mission Control desktop whose tabs a display shows: over a full-screen window, the one it came from.
    private func homeSpace(on displayID: UInt32) -> UInt64? {
        fullScreenMember(on: displayID).flatMap { members[$0]?.group.space } ?? Spaces.current(on: displayID)
    }

    private func activeKey(at place: DesktopPlace) -> GroupKey {
        GroupKey(place: place, desktop: desktops.list(at: place).activeID)
    }

    /// The group showing on a display right now.
    private func currentKey(on displayID: UInt32) -> GroupKey? {
        homeSpace(on: displayID).map { activeKey(at: DesktopPlace(space: $0, display: displayID)) }
    }

    /// Whether the group's windows are out of sight because another desktop in the same place is showing.
    private func isParked(_ key: GroupKey) -> Bool { activeKey(at: key.place) != key }

    private func sync(force: Bool = false) {
        syncScheduled = false
        guard isOn, canReadDesktop() else { return }
        let afterWindowsChanged = windowsChangedPending
        windowsChangedPending = false
        let showing = showingDisplays(), displays = ScreenModel.current()
        let groupsBefore = groups, membersBefore = members.mapValues(\.group)
        let fullScreenBefore = members.compactMapValues(\.fullScreen?.space)
        let (eligible, unread) = WindowWatcher.eligibleWindowsReport()
        var listed: [UInt32: AXUIElement] = [:]
        for w in eligible { if let id = Spaces.windowNumber(of: w) { listed[id] = w } }

        var hung: Set<pid_t> = []
        for (id, m) in members where unread.contains(Self.pid(of: m.window)) && !hung.contains(Self.pid(of: m.window)) {
            switch Self.goneState(m.window) {
            case .gone: leave(id)
            case .notAnswering: hung.insert(Self.pid(of: m.window))
            case .there: break
            }
        }
        if unread != lastUnread { unreadRetries = 0 }
        lastUnread = unread
        if unread.isEmpty {
            unreadRetries = 0
        } else if Self.unreadRetryDelays.indices.contains(unreadRetries),
                  unreadBudget.spend(at: ProcessInfo.processInfo.systemUptime) {
            syncLater(after: Self.unreadRetryDelays[unreadRetries])
            unreadRetries += 1
        }

        let existingSpaces = Spaces.all(), fullScreenSpaces = Spaces.fullScreen()
        for (id, m) in members where !unread.contains(Self.pid(of: m.window)) {
            if existingSpaces.isEmpty || existingSpaces.contains(m.group.space),
               let state = fullScreenState(of: m, isListed: listed[id] != nil,
                                           isHomeShowing: showing[m.group.space] != nil, spaces: fullScreenSpaces) {
                enterFullScreen(id, state)
                continue
            }
            if m.fullScreen != nil {
                members[id]?.fullScreen = nil
                fight.userTouched(id: id)
            }
            if showing[m.group.space] != nil, listed[id] == nil, !isWaiting(m) { leave(id); continue }
            // Behind a full-screen window macOS lists none of the desktop's windows, so ask about each one that is
            // on no desktop: its tab is in the bar there too.
            if showing[m.group.space] == nil, homeSpace(on: m.group.display) == m.group.space,
               Spaces.space(of: m.window) == nil, !Self.isInUse(m.window) { leave(id); continue }
            if isParked(m.group) {
                if case .resync = WindowRehome.decide(frame: .null, space: nil, groupSpace: m.group.space,
                                                      groupDisplay: m.group.display, arriving: false,
                                                      parkedAmong: existingSpaces, displays: displays) { leave(id) }
                continue
            }
            let space = Spaces.space(of: m.window)
            if let until = arriving[id], space == m.group.space || ProcessInfo.processInfo.systemUptime >= until {
                arriving[id] = nil
            }
            guard arriving[id] == nil, let space else { continue }
            if space == m.group.space {
                if !windows.isApplyingGroup, !unsettled.contains(id), showing[space] != nil, let frame = AX.frame(of: m.window) {
                    if case .join(let otherID) = WindowRehome.decide(frame: frame, space: space,
                                                                     groupSpace: m.group.space, groupDisplay: m.group.display,
                                                                     arriving: false, displays: displays),
                       let otherDisplay = displays.first(where: { $0.id == otherID }),
                       let otherKey = currentKey(on: otherDisplay.id) {
                        moveIntoGroup(id, otherKey, at: nil)
                    }
                }
                continue
            }
            leave(id)
        }
        away = away.filter { !Self.isGone($0.value.window) }

        let now = ProcessInfo.processInfo.systemUptime
        pendingAppLaunches.removeAll { $0.deadline < now }

        let living = Set(members.keys).union(away.keys).union(listed.keys)
        var placesOfApp: [pid_t: Set<DesktopPlace>] = [:]
        for m in members.values { placesOfApp[Self.pid(of: m.window), default: []].insert(m.group.place) }

        var joining: [GroupKey: [(id: UInt32, frame: CGRect)]] = [:]
        var appendAtEnd: Set<UInt32> = []
        var splitWithLeft: [UInt32: UInt32] = [:]
        for (id, w) in listed where members[id] == nil {
            guard let space = Spaces.space(of: w), !fullScreenSpaces.contains(space), let frame = AX.frame(of: w),
                  let display = Self.display(showing: space, for: frame, in: showing) else { continue }
            let place = DesktopPlace(space: space, display: display.id)
            var key = activeKey(at: place)
            if let left = away[id], desktops.list(at: left.group.place).contains(id: left.group.desktop),
               left.group.place == place
                || (left.wasParked && showing[left.group.space]?.contains { $0.id == left.group.display } == true) {
                key = left.group
            }
            if !pendingAppLaunches.isEmpty, let app = NSRunningApplication(processIdentifier: Self.pid(of: w)) {
                let appBundleID = app.bundleIdentifier?.lowercased()
                let appURL = app.bundleURL?.standardizedFileURL
                if let matchIndex = pendingAppLaunches.firstIndex(where: { launch in
                    (launch.bundleID != nil && launch.bundleID == appBundleID) || launch.appURL == appURL
                }) {
                    let launch = pendingAppLaunches.remove(at: matchIndex)
                    if showingDisplay(of: launch.targetGroup, among: displays) != nil {
                        key = launch.targetGroup
                        arriving[id] = now + 2
                    }
                    appendAtEnd.insert(id)
                    if let leftID = launch.splitWithLeftID {
                        splitWithLeft[id] = leftID
                    }
                }
            }
            joining[key, default: []].append((id, frame))
            members[id] = Member(window: w, group: key, original: away[id]?.original ?? frame, lastSet: nil, fittedIn: nil)
        }

        let focused = AppDelegate.focusedWindow().flatMap(Spaces.windowNumber(of:))
        defer { updateKeyTarget(focused) }

        let joined = Set(joining.values.joined().map(\.id))
        let guessed = Dictionary(grouping: members.keys.filter { id in
            !joined.contains(id) && members[id].map { tabMemory.memory(at: $0.group.place).guessedIDs.contains(id) } ?? false
        }, by: { members[$0]!.group })
        for key in Set(joining.keys).union(guessed.keys) {
            let list = joining[key] ?? []
            var group = groups[key] ?? TabStrip()
            let wasEmpty = group.items.isEmpty
            let sorted = TabStrip.adopt(list)
            let arrivals = sorted.filter { splitWithLeft[$0] == nil }.compactMap { id in
                members[id].map { arrivingTab(id, $0, wasOpenHere: placesOfApp[Self.pid(of: $0.window)]?.contains(key.place) == true,
                                              isRequested: appendAtEnd.contains(id)) }
            } + (guessed[key] ?? []).compactMap { id in
                members[id].map { arrivingTab(id, $0, wasOpenHere: true, isRequested: false) }
            }
            var returned: Set<UInt32> = []
            tabMemory.update(at: key.place) {
                // A guessed window that left and came back returns to that place like any other.
                for id in sorted { $0.confirm(id) }
                returned = $0.claim(arrivals, living: living, now: Date.timeIntervalSinceReferenceDate)
            }
            if !tabMemory.memory(at: key.place).guessedIDs.isEmpty { syncLater(after: Self.guessCheckDelay) }
            tabMemory.memory(at: key.place).restore(returned, into: &group)
            var previous: UInt32?
            for id in sorted where !returned.contains(id) {
                if appendAtEnd.contains(id) {
                    group.insert(id, at: group.items.count)
                    group.select(id: id)
                    if let leftID = splitWithLeft[id], leftID != id, group.index(of: leftID) != nil {
                        pendingSplitLeft[key] = nil
                        _ = group.setSplit(left: leftID, right: id, ratio: SplitPair.defaultRatio)
                        group.select(id: id)
                    }
                } else {
                    group.insert(id, at: wasEmpty ? group.items.count : previous.flatMap(group.index(of:)).map { $0 + 1 })
                }
                previous = id
            }
            for j in list { away[j.id] = nil }
            if let focused, list.contains(where: { $0.id == focused }) {
                group.select(id: focused)
            }
            groups[key] = group
        }

        for display in displays {
            guard let key = currentKey(on: display.id) else { continue }
            guard let oldActive = groupsBefore[key]?.activeID, groups[key]?.index(of: oldActive) == nil else { continue }
            lastActiveLost = ProcessInfo.processInfo.systemUptime
            if let newActive = groups[key]?.activeID, let m = members[newActive] {
                Self.focusWindow(m.window)
            } else if desktops.list(at: key.place).items.count > 1,
                      focused.map({ id in members[id].map { isParked($0.group) } ?? false }) ?? true {
                onEmptyDesktop?(display.id)
            }
        }

        // Covers focus that arrived before its Mission Control desktop was showing, and returning windows.
        if followFocusWork == nil, let focused, let home = members[focused]?.group, isParked(home) {
            followFocus(to: focused, in: home)
        }

        let showingNow = Set(showing.keys)
        defer { lastShowing = showingNow }
        let changed = groups != groupsBefore || members.mapValues(\.group) != membersBefore
            || members.compactMapValues(\.fullScreen?.space) != fullScreenBefore
        if afterWindowsChanged, !changed { syncLater(after: 0.3) }
        guard force || changed || showingNow != lastShowing else { return }
        apply(forcePlacement: force || showingNow != lastShowing)
    }

    /// `isRequested` windows were just asked for with `+` or the quick switcher, so only the very same window goes back.
    private func arrivingTab(_ id: UInt32, _ m: Member, wasOpenHere: Bool, isRequested: Bool) -> ArrivingTab {
        _ = metadata(for: id, window: m.window, refresh: true)
        let record = tabRecord(id, m, isPinned: false)
        let launched = NSRunningApplication(processIdentifier: Self.pid(of: m.window))?.launchDate
        let justLaunched = launched.map { -$0.timeIntervalSinceNow < TabMemory.reopeningTime } ?? false
        return ArrivingTab(windowID: id, app: record.app, titleKey: record.titleKey,
                           isAppReturning: !isRequested && (justLaunched || !wasOpenHere))
    }

    private func tabRecord(_ id: UInt32, _ m: Member, isPinned: Bool) -> TabRecord {
        let meta = metadata(for: id, window: m.window, refresh: false)
        return TabRecord(windowID: id, app: meta.bundleID ?? meta.bundlePath ?? meta.appName,
                         titleKey: TabMemoryStore.titleKey(meta.title), isPinned: isPinned)
    }

    /// Notes every place's order and pins. A place's desktops count as one list, because after a restart all windows
    /// join the first desktop.
    private func rememberTabs() {
        let now = Date.timeIntervalSinceReferenceDate
        for place in Set(groups.keys.map(\.place)).union(tabMemory.places) {
            var tabs: [TabRecord] = []
            for desktop in desktops.list(at: place).items {
                guard let group = groups[GroupKey(place: place, desktop: desktop.id)] else { continue }
                tabs += group.items.compactMap { item in
                    members[item.id].map { tabRecord(item.id, $0, isPinned: group.isPinned(item.id)) }
                }
            }
            tabMemory.update(at: place) { $0.update(tabs, now: now) }
        }
    }

    /// The window's full-screen state, or nil when it isn't in full screen or on its way in or out.
    private func fullScreenState(of m: Member, isListed: Bool, isHomeShowing: Bool, spaces: Set<UInt64>) -> FullScreen? {
        let now = ProcessInfo.processInfo.systemUptime
        let space = Spaces.space(of: m.window)
        if let space, spaces.contains(space) { return FullScreen(space: space) }
        guard !isListed, m.fullScreen != nil || isHomeShowing || (space != nil && space != m.group.space) else { return nil }
        var state = m.fullScreen ?? FullScreen()
        let since = state.changingSince ?? now
        state.changingSince = since
        let inTransition = now - since < Self.fullScreenTransition
        if AX.isFullScreen(m.window) {
            if inTransition { syncLater(after: 0.3) }
            return state
        }
        // On its way out macOS briefly lists it nowhere; dropping it then would lose its place among the tabs.
        guard m.fullScreen != nil, space == nil, inTransition, Self.isInUse(m.window) else { return nil }
        syncLater(after: 0.3)
        return state
    }

    private func enterFullScreen(_ id: UInt32, _ state: FullScreen) {
        guard let m = members[id] else { return }
        let key = m.group
        var state = state
        state.buttonsOnRight = m.fullScreen?.space != nil ? m.fullScreen?.buttonsOnRight == true : Self.hasButtonsOnRight(m.window)
        members[id]?.fullScreen = state
        members[id]?.lastSet = nil
        members[id]?.fittedIn = nil
        members[id]?.parkedAt = nil
        if pendingSplitLeft[key] == id { pendingSplitLeft[key] = nil }
        if groups[key]?.split?.contains(id) == true { _ = groups[key]?.unsplit() }
        if desktopWindows(of: key).count < 2 { pendingSplitLeft[key] = nil }
    }

    private static func hasButtonsOnRight(_ window: AXUIElement) -> Bool {
        guard let button = AX.element(window, kAXCloseButtonAttribute).flatMap(AX.frame(of:)),
              let frame = AX.frame(of: window) else { return false }
        return button.midX > frame.midX
    }

    /// Still in the corner DeskTabs parked it in. With displays on both sides that corner lies on a neighbor, and macOS
    /// stops listing the window when the neighbor changes Mission Control desktop.
    private func isWaiting(_ m: Member) -> Bool {
        guard isParked(m.group), let origin = m.parkedAt, let frame = AX.frame(of: m.window) else { return false }
        return TabBarLayout.isParked(frame, at: origin) && WindowWatcher.isEligible(m.window)
    }

    /// Puts every window where it belongs: showing desktops in their frames, the rest out of sight.
    private func apply(forcePlacement: Bool) {
        placeShowing(force: forcePlacement)
        parkHidden(force: forcePlacement)
    }

    /// Parks windows whose desktop isn't showing. `force` also re-parks ones that moved or whose display changed.
    private func parkHidden(force: Bool) {
        guard isOn, canReadDesktop() else { return }
        let displays = ScreenModel.current()
        var placements: [WindowPlacement] = []
        var moved: [(id: UInt32, origin: CGPoint)] = []
        var unread = false
        for (key, group) in groups where isParked(key) {
            guard let display = displays.first(where: { $0.id == key.display }),
                  Spaces.current(on: display.id) == key.space else { continue }
            for item in group.items {
                guard let m = members[item.id], m.fullScreen == nil, force || m.parkedAt == nil else { continue }
                guard let frame = AX.frame(of: m.window) else { unread = true; continue }
                let origin = TabBarLayout.parkedOrigin(for: frame.size, on: display, among: displays)
                // A nil `lastSet` keeps the move watcher from pulling the window back.
                members[item.id]?.lastSet = nil
                members[item.id]?.fittedIn = nil
                fight.userTouched(id: item.id)
                members[item.id]?.parkedAt = origin
                if !TabBarLayout.isParked(frame, at: origin) {
                    placements.append(WindowPlacement(window: m.window, frame: CGRect(origin: origin, size: frame.size)))
                    moved.append((item.id, origin))
                }
            }
        }
        if unread { retryPlacement(busy: true) }
        guard !placements.isEmpty else { return }
        windows.applyGroup(placements)
        for (id, origin) in moved {
            guard let m = members[id] else { continue }
            let frame = AX.frame(of: m.window)
            if let frame, TabBarLayout.isParked(frame, at: origin) { continue }
            members[id]?.parkedAt = nil
            retryPlacement(busy: frame == nil)
        }
    }

    /// Tries again shortly for windows whose app was too busy to move them.
    /// `busy` apps are tried until they answer, slowly once the budget is spent. One that answers but won't move its
    /// window is left alone after that.
    private func retryPlacement(busy: Bool) {
        guard placementRetry == nil else { return }
        let inBudget = placementBudget.spend(at: ProcessInfo.processInfo.systemUptime)
        guard inBudget || busy else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.placementRetry = nil
                self.apply(forcePlacement: false)
            }
        }
        placementRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inBudget ? 0.5 : 5), execute: work)
    }

    private func placeShowing(force forcePlacement: Bool, only: Set<UInt32>? = nil) {
        guard canReadDesktop() else { return }
        let displays = ScreenModel.current()
        let position = barPosition()
        appliedBarPosition = position
        appliedBarAutoHides = barAutoHides()
        let held = userMoved.isEmpty || !Self.leftButtonDown ? [] : userMoved
        var placements: [WindowPlacement] = []
        var moved: [(id: UInt32, target: CGRect)] = []
        for display in displays where fullScreenMember(on: display.id) == nil {
            guard let key = currentKey(on: display.id) else { continue }
            guard let group = groups[key], !group.items.isEmpty else { continue }
            let split = layout(of: display)
            for item in group.items where only?.contains(item.id) != false {
                guard let m = members[item.id], m.fullScreen == nil, !held.contains(item.id), !fight.hasGivenUp(id: item.id) else { continue }
                let target = targetFrame(for: item.id, in: key, group: group, contentFrame: split.contentFrame)
                if !forcePlacement, let fitted = m.fittedIn, TabBarLayout.framesMatch(fitted, target) {
                    continue
                }
                placements.append(WindowPlacement(window: m.window, frame: target))
                moved.append((item.id, target))
            }
        }
        emitBarUpdate(displays: displays, position: position, refreshMetadata: only == nil)
        guard !placements.isEmpty else { return }
        defer { if groups.values.contains(where: { $0.split != nil }) { scheduleSplitFit() } }
        windows.applyGroup(placements) { [weak self] in
            guard let self else { return }
            for (id, target) in moved {
                guard let m = self.members[id] else { continue }
                let actual = AX.frame(of: m.window)
                self.members[id]?.fittedIn = actual == nil ? nil : target
                self.members[id]?.lastSet = actual
                guard let actual else { self.retryPlacement(busy: true); continue }
                if let centered = TabBarLayout.centeredFrame(ofUndersized: actual.size, in: target) {
                    if abs(actual.minX - centered.minX) > 2 || abs(actual.minY - centered.minY) > 2 {
                        self.windows.place(centered, of: m.window)
                        self.members[id]?.lastSet = AX.frame(of: m.window) ?? centered
                    }
                    continue
                }
                if abs(actual.minX - target.minX) > 2 || abs(actual.minY - target.minY) > 2 {
                    self.members[id]?.lastSet = CGRect(origin: target.origin, size: actual.size)
                    self.unsettled.insert(id)
                    if self.isUserMoving(actual) { self.userMoved.insert(id) }
                    else if self.windows.setFailed(m.window) { self.uncounted.insert(id) }
                    self.scheduleSettle()
                }
            }
        }
    }

    /// Where the glass frame, the tab bar and the windows go on a display.
    private func layout(of display: Display, hasWindows: Bool = true) -> TabBarGeometry {
        TabBarLayout.split(visibleFrame: display.visibleFrame, position: barPosition(),
                           barAutoHides: barAutoHides() && !revealedBars.contains(display.id), hasWindows: hasWindows)
    }

    private static func interpolate(_ from: CGRect, _ to: CGRect, _ t: CGFloat) -> CGRect {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * t).rounded() }
        let x = mix(from.minX, to.minX), y = mix(from.minY, to.minY)
        return CGRect(x: x, y: y, width: mix(from.maxX, to.maxX) - x, height: mix(from.maxY, to.maxY) - y)
    }

    private func targetFrame(for id: UInt32, in key: GroupKey, group: TabStrip, contentFrame: CGRect) -> CGRect {
        if pendingSplitLeft[key] == id {
            let geom = TabBarLayout.splitPanes(in: contentFrame, ratio: SplitPair.defaultRatio)
            return geom.leftFrame
        }
        if let split = group.split, let pane = split.pane(for: id) {
            let geom = TabBarLayout.splitPanes(in: contentFrame, ratio: split.ratio)
            return pane == .left ? geom.leftFrame : geom.rightFrame
        }
        return contentFrame
    }

    private func presentActiveSelection(in key: GroupKey, on display: Display, previousSplit: SplitPair?, focusActive: Bool) {
        guard let group = groups[key], let activeID = group.activeID, let activeMember = members[activeID],
              focusActive || activeMember.fullScreen == nil else { return }
        ensureFrame(for: activeID, in: display, hasWindows: !group.items.isEmpty)
        if let split = group.activeSplit, let partnerID = split.partner(of: activeID), let partner = members[partnerID] {
            ensureFrame(for: partnerID, in: display, hasWindows: !group.items.isEmpty)
            if focusActive {
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let activePID = Self.pid(of: activeMember.window)
                let partnerPID = Self.pid(of: partner.window)
                let alreadyFrontSplit = (previousSplit == split) && (frontPID == activePID || frontPID == partnerPID)
                if alreadyFrontSplit {
                    splitPresentWork?.cancel()
                    splitPresentWork = nil
                    Self.focusWindow(activeMember.window)
                } else {
                    raiseSplitPair(activeWindow: activeMember.window, activeID: activeID, partnerWindow: partner.window)
                }
            } else {
                AXUIElementPerformAction(partner.window, kAXRaiseAction as CFString)
                AXUIElementPerformAction(activeMember.window, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(activeMember.window, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
        } else if focusActive {
            splitPresentWork?.cancel()
            splitPresentWork = nil
            suppressingFocusPartner = false
            Self.focusWindow(activeMember.window)
        } else {
            AXUIElementPerformAction(activeMember.window, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(activeMember.window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Brings both windows of a split pair in front of all other windows, with `activeWindow` focused on top
    /// and `partnerWindow` directly beneath it. Uses a brief delay between cross-app activations so macOS
    /// WindowServer commits the partner's raise before focusing the active app.
    private func raiseSplitPair(activeWindow: AXUIElement, activeID: UInt32, partnerWindow: AXUIElement) {
        splitPresentWork?.cancel()
        splitPresentWork = nil
        let activePID = Self.pid(of: activeWindow)
        let partnerPID = Self.pid(of: partnerWindow)
        if partnerPID == activePID {
            AXUIElementPerformAction(partnerWindow, kAXRaiseAction as CFString)
            Self.focusWindow(activeWindow)
            return
        }
        suppressingFocusPartner = true
        Self.focusWindow(partnerWindow)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOn else { return }
                self.splitPresentWork = nil
                Self.focusWindow(activeWindow)
                self.updateKeyTarget(activeID)
                self.emitBarUpdate(displays: ScreenModel.current(), position: self.barPosition(), refreshMetadata: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.splitPresentWork == nil else { return }
                        self.suppressingFocusPartner = false
                    }
                }
            }
        }
        splitPresentWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
    }

    private func applySplitFrames(for key: GroupKey, in display: Display, split: SplitPair) {
        let barSplit = layout(of: display)
        let geom = TabBarLayout.splitPanes(in: barSplit.contentFrame, ratio: split.ratio)
        var placements: [WindowPlacement] = []
        var moved: [(id: UInt32, target: CGRect)] = []
        if let left = members[split.leftID] {
            placements.append(WindowPlacement(window: left.window, frame: geom.leftFrame))
            moved.append((split.leftID, geom.leftFrame))
        }
        if let right = members[split.rightID] {
            placements.append(WindowPlacement(window: right.window, frame: geom.rightFrame))
            moved.append((split.rightID, geom.rightFrame))
        }
        guard !placements.isEmpty else { return }
        windows.applyGroup(placements) { [weak self] in
            guard let self else { return }
            for (id, target) in moved {
                guard let m = self.members[id] else { continue }
                let actual = AX.frame(of: m.window)
                self.members[id]?.fittedIn = actual == nil ? nil : target
                self.members[id]?.lastSet = actual ?? target
                if actual == nil { self.retryPlacement(busy: true) }
            }
        }
    }

    private func ensureFrame(for id: UInt32, in display: Display, hasWindows: Bool) {
        // Behind a full-screen window nothing is placed; that happens when the desktop is back on screen.
        guard let m = members[id], m.fullScreen == nil, fullScreenMember(on: display.id) == nil,
              !fight.hasGivenUp(id: id) else { return }
        let barSplit = layout(of: display, hasWindows: hasWindows)
        let target = groups[m.group].map { targetFrame(for: id, in: m.group, group: $0, contentFrame: barSplit.contentFrame) } ?? barSplit.contentFrame
        if let fitted = m.fittedIn, TabBarLayout.framesMatch(fitted, target) { return }
        windows.place(target, of: m.window)
        let actual = AX.frame(of: m.window)
        members[id]?.fittedIn = actual == nil ? nil : target
        if actual == nil { retryPlacement(busy: true) }
        if let actual, let centered = TabBarLayout.centeredFrame(ofUndersized: actual.size, in: target) {
            windows.place(centered, of: m.window)
            members[id]?.lastSet = AX.frame(of: m.window) ?? centered
        } else if let actual, abs(actual.minX - target.minX) > 2 || abs(actual.minY - target.minY) > 2 {
            // Something else moved it at the same moment: check again instead of accepting that place.
            members[id]?.lastSet = CGRect(origin: target.origin, size: actual.size)
            unsettled.insert(id)
            scheduleSettle()
        } else {
            members[id]?.lastSet = actual ?? target
        }
    }

    private func emitBarUpdate(displays: [Display], position: TabBarPosition, refreshMetadata: Bool) {
        guard let onBarUpdate else { return }
        guard isOn else { onBarUpdate([:]); return }
        guard canReadDesktop() else { return }
        var result: [UInt32: TabBarDisplayState] = [:]
        for display in displays {
            guard let key = currentKey(on: display.id) else { continue }
            let list = desktops.list(at: key.place)
            // An empty desktop keeps its bar when there are others, or there'd be no way back.
            let group = groups[key] ?? TabStrip()
            let fullScreen = fullScreenMember(on: display.id).flatMap { members[$0]?.fullScreen }
            let isFullScreen = fullScreen != nil
            // On the desktop itself, tabs whose windows are all in full screen would frame nothing.
            let hasWindows = isFullScreen || !desktopWindows(of: key).isEmpty
            guard hasWindows || list.items.count > 1 else { continue }
            // An empty desktop keeps its bar in view, as there is no window to make room for.
            let hidesBar = isFullScreen || (hasWindows && barAutoHides())
            let withBar = TabBarLayout.split(visibleFrame: display.visibleFrame, position: position, hasWindows: true)
            guard let parentFrame = withBar.parentFrame, var barFrame = withBar.barFrame else { continue }
            let contentFrame = hidesBar ? layout(of: display).contentFrame : withBar.contentFrame
            if let fullScreen {
                barFrame = EdgeReveal.barFrame(in: display.frame, position: position,
                                               menuBarHeight: ScreenModel.menuBarHeight(of: display.id),
                                               buttonsOnRight: fullScreen.buttonsOnRight)
            }
            let activeSplit = group.activeSplit
            let splitState: TabBarSplitState? = group.split.map { s in
                let geom = TabBarLayout.splitPanes(in: contentFrame, ratio: s.ratio)
                return TabBarSplitState(
                    pair: SplitPair(leftID: s.leftID, rightID: s.rightID, ratio: geom.effectiveRatio),
                    dividerFrame: geom.dividerFrame,
                    isActive: activeSplit != nil
                )
            }
            let items = barItems(of: group, refreshMetadata: refreshMetadata)
            guard !items.isEmpty || list.items.count > 1 else { continue }

            let pickerState: TabBarSplitPickerState?
            if let leftID = pendingSplitLeft[key],
               items.contains(where: { $0.id == leftID }),
               case let candidates = items.filter({ $0.id != leftID && !$0.isFullScreen }), !candidates.isEmpty {
                let geom = TabBarLayout.splitPanes(in: contentFrame, ratio: SplitPair.defaultRatio)
                pickerState = TabBarSplitPickerState(
                    leftID: leftID,
                    pickerFrame: geom.rightFrame,
                    candidates: candidates
                )
            } else {
                pickerState = nil
            }

            let backdropAnchorWindowID: UInt32?
            if let pickerState {
                backdropAnchorWindowID = pickerState.leftID
            } else if let activeSplit, let activeID = group.activeID, let partnerID = activeSplit.partner(of: activeID) {
                backdropAnchorWindowID = partnerID
            } else {
                // A full-screen window isn't on this desktop, so the frame can't sit behind it.
                backdropAnchorWindowID = group.activeID.flatMap { members[$0]?.fullScreen == nil ? $0 : nil }
                    ?? group.items.first { members[$0.id]?.fullScreen == nil }?.id
            }

            result[display.id] = TabBarDisplayState(
                display: display,
                isFullScreen: isFullScreen,
                hidesBar: hidesBar,
                isRevealed: hidesBar && !isFullScreen && revealedBars.contains(display.id),
                position: position,
                parentFrame: isFullScreen ? barFrame : parentFrame,
                barFrame: barFrame,
                contentFrame: contentFrame,
                items: items,
                split: splitState,
                splitPicker: pickerState,
                backdropAnchorWindowID: backdropAnchorWindowID,
                desktops: list.items.map { desktop in
                    let isActive = desktop.id == key.desktop
                    let strip = groups[GroupKey(place: key.place, desktop: desktop.id)]
                    return TabBarDesktopState(
                        id: desktop.id, name: desktop.name, isActive: isActive,
                        items: isActive ? items : strip.map { barItems(of: $0, refreshMetadata: false) } ?? []
                    )
                },
                suggestedDesktopName: list.suggestedName,
                otherDisplays: displays.filter { $0.id != display.id && fullScreenMember(on: $0.id) == nil }.compactMap { other in
                    guard let otherKey = currentKey(on: other.id) else { return nil }
                    return TabMoveDestinations(
                        displayID: other.id, displayName: ScreenModel.name(of: other.id),
                        desktops: desktops.list(at: otherKey.place).items.map {
                            TabBarDesktopState(id: $0.id, name: $0.name, isActive: $0.id == otherKey.desktop, items: [])
                        }
                    )
                }
            )
        }
        // A bar that was replaced or stopped hiding starts out hidden next time. An empty desktop's bar is in view, so
        // it stays until the pointer leaves it when windows arrive.
        revealedBars = Set(result.values.filter { state in
            !state.isFullScreen && (state.hidesBar ? revealedBars.contains(state.display.id) : barAutoHides())
        }.map(\.display.id))
        rememberTabs()
        onBarUpdate(result)
    }

    private func barItems(of group: TabStrip, refreshMetadata: Bool) -> [TabBarItemState] {
        let activeSplit = group.activeSplit
        return group.items.compactMap { item in
            guard let m = members[item.id] else { return nil }
            let meta = metadata(for: item.id, window: m.window, refresh: refreshMetadata)
            return TabBarItemState(
                id: item.id,
                title: meta.title,
                appName: meta.appName,
                tabLabel: meta.tabLabel,
                appIcon: meta.appIcon,
                hasBadge: badgeMonitor.hasBadge(bundlePath: meta.bundlePath, appName: meta.appName),
                isActive: group.activeID == item.id,
                isPinned: group.isPinned(item.id),
                isFullScreen: m.fullScreen != nil,
                splitPane: group.split?.pane(for: item.id),
                isSplitActive: activeSplit?.contains(item.id) == true
            )
        }
    }

    private func metadata(for id: UInt32, window: AXUIElement, refresh: Bool) -> WindowMeta {
        if var existing = windowMeta[id] {
            if refresh {
                let live = Self.readTitle(of: window)
                if !live.isEmpty { existing.title = live }
                if BrowserLabel.isBrowser(bundleID: existing.bundleID) {
                    existing.tabLabel = BrowserWindowInspector.tabLabel(
                        for: window, bundleID: existing.bundleID, appName: existing.appName, windowTitle: existing.title
                    )
                }
                windowMeta[id] = existing
            }
            return existing
        }
        let app = NSRunningApplication(processIdentifier: Self.pid(of: window))
        let appName = app?.localizedName ?? ""
        let bundleID = app?.bundleIdentifier
        let bundlePath = app?.bundleURL?.standardizedFileURL.path
        let title = Self.readTitle(of: window)
        let tabLabel = BrowserWindowInspector.tabLabel(
            for: window, bundleID: bundleID, appName: appName, windowTitle: title
        )
        let meta = WindowMeta(title: title, appName: appName, tabLabel: tabLabel, bundleID: bundleID, bundlePath: bundlePath, appIcon: app?.icon)
        windowMeta[id] = meta
        return meta
    }

    @discardableResult
    private func takeOut(_ id: UInt32) -> Member? {
        guard let m = members.removeValue(forKey: id) else { return nil }
        arriving[id] = nil
        unsettled.remove(id)
        userMoved.remove(id)
        uncounted.remove(id)
        fight.forget(id: id)
        windowMeta[id] = nil
        groups[m.group]?.remove(id: id)
        if pendingSplitLeft[m.group] == id || (groups[m.group]?.items.count ?? 0) < 2 {
            pendingSplitLeft[m.group] = nil
        }
        if groups[m.group]?.items.isEmpty == true { groups[m.group] = nil }
        return m
    }

    private func leave(_ id: UInt32) {
        guard let m = members[id] else { return }
        takeOut(id)
        guard !Self.isGone(m.window) else { return }
        away[id] = Away(window: m.window, original: m.original,
                        group: m.group, wasParked: isParked(m.group))
    }

    private func restoreAll() {
        let displays = ScreenModel.current()
        var restores = members.values.map {
            WindowPlacement(window: $0.window, frame: Self.onScreenFrame($0.original, displays: displays, fallback: $0.group.display))
        }
        restores += away.values.map {
            WindowPlacement(window: $0.window, frame: Self.onScreenFrame($0.original, displays: displays, fallback: nil))
        }
        groups = [:]; members = [:]; away = [:]; windowMeta = [:]
        // One retry right away, since quitting leaves no later.
        let busy = restores.filter { !windows.place($0.frame, of: $0.window) }
        restoreLater(busy.filter { !windows.place($0.frame, of: $0.window) }, attempts: 5)
    }

    /// Keeps trying windows whose app was too busy to put them back, so none stays parked after turning off.
    private func restoreLater(_ restores: [WindowPlacement], attempts: Int) {
        let live = restores.filter { !Self.isGone($0.window) }
        guard !live.isEmpty, attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOn else { return }
                self.restoreLater(live.filter { !self.windows.place($0.frame, of: $0.window) }, attempts: attempts - 1)
            }
        }
    }

    private static func onScreenFrame(_ frame: CGRect, displays: [Display], fallback: UInt32?) -> CGRect {
        guard TabBarLayout.needsRescue(frame, displays: displays) else { return frame }
        let display = displays.first { $0.id == fallback } ?? displays.first
        return display.map { TabBarLayout.fitOnScreen(frame, in: $0.visibleFrame) } ?? frame
    }

    private static func focusWindow(_ window: AXUIElement) {
        guard let app = NSRunningApplication(processIdentifier: pid(of: window)) else { return }
        AppActions.focus(window, of: app)
    }

    private static func pid(of window: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        return pid
    }

    private static func readTitle(of window: AXUIElement) -> String {
        (AX.value(window, kAXTitleAttribute) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private enum GoneState { case gone, there, notAnswering }

    private static func isGone(_ window: AXUIElement) -> Bool { goneState(window) == .gone }

    private static func goneState(_ window: AXUIElement) -> GoneState {
        let app = NSRunningApplication(processIdentifier: pid(of: window))
        guard let app, !app.isTerminated else { return .gone }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value)
        return error == .invalidUIElement ? .gone : error == .cannotComplete ? .notAnswering : .there
    }
}
