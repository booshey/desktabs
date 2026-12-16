import AppKit
import ApplicationServices
import DesktabCore

/// Core Desktab controller: wraps every eligible window on each showing desktop inside a padded Liquid Glass
/// parent frame with a floating browser-style tab bar, instant tab switching, drag-to-reorder, close-to-quit,
/// ⌃←/⌃→ + super shortcuts + 1–9 jump, and 3-/4-finger horizontal swipes.
@MainActor
final class DesktabController {
    private struct GroupKey: Hashable { let space: UInt64; let display: UInt32 }

    private struct Member {
        let window: AXUIElement
        var group: GroupKey
        /// Frame before joining Desktab; restored when turning off or quitting.
        let original: CGRect
        /// Frame Desktab last placed this window at.
        var lastSet: CGRect?
        /// The `contentFrame` this window was last fitted into (so fixed-size/narrow windows aren't re-stretched).
        var fittedIn: CGRect?
    }

    private struct Away {
        let window: AXUIElement
        let original: CGRect
        let neighbours: TabNeighbours?
    }

    private struct WindowMeta {
        var title: String
        var appName: String
        var tabLabel: String
        var bundleID: String?
        var appIcon: NSImage?
    }

    private static let unreadRetryDelays: [TimeInterval] = [0.5, 1, 2]

    private let windows: WindowController
    private let barPosition: () -> TabBarPosition
    private let feedback: Feedback
    private let watcher = WindowWatcher()

    private var groups: [GroupKey: TabStrip] = [:]
    private var members: [UInt32: Member] = [:]
    private var away: [UInt32: Away] = [:]
    private var arriving: [UInt32: TimeInterval] = [:]
    private var windowMeta: [UInt32: WindowMeta] = [:]

    private var syncScheduled = false
    private var lastShowing: Set<UInt64> = []
    private var appliedBarPosition: TabBarPosition?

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

    private var swipeSwitcher = TabSwipeSwitcher()
    private var swipeDisplayID: UInt32?

    private(set) var isOn = false

    /// Whether the focused window belongs to a Desktab tab group (for the event tap).
    var onKeyTarget: ((Bool) -> Void)?
    private(set) var keyTarget = false {
        didSet { if keyTarget != oldValue { onKeyTarget?(keyTarget) } }
    }

    /// Emitted whenever any display's tab bar state changes.
    var onBarUpdate: (([UInt32: TabBarDisplayState]) -> Void)?
    /// Emitted when a multi-finger swipe begins so open hover previews dismiss immediately.
    var onSwipeBegan: (() -> Void)?

    init(windows: WindowController, barPosition: @escaping () -> TabBarPosition, feedback: Feedback) {
        self.windows = windows
        self.barPosition = barPosition
        self.feedback = feedback
        watcher.onEvent = { [weak self] event in self?.handle(event) }
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            watcher.start()
            sync()
        } else {
            watcher.stop()
            swipeSwitcher.reset()
            swipeDisplayID = nil
            settleWork?.cancel(); settleWork = nil
            delayedSync?.work.cancel(); delayedSync = nil
            displaysFollowUp?.cancel(); displaysFollowUp = nil
            unsettled = []; userMoved = []; uncounted = []; fight = FightGuard()
            windowsChangedPending = false; unreadRetries = 0; lastUnread = []
            restoreAll()
            keyTarget = false
            arriving = [:]
            lastShowing = []
            appliedBarPosition = nil
            onBarUpdate?([:])
        }
    }

    func quit() {
        setOn(false)
    }

    func settingsChanged() {
        guard isOn else { return }
        if appliedBarPosition != barPosition() {
            apply(forcePlacement: true)
        }
    }

    func displaysChanged() {
        guard isOn else { return }
        let displays = ScreenModel.current()
        for (key, group) in groups where !displays.contains(where: { $0.id == key.display }) {
            for item in group.items { leave(item.id) }
        }
        sync(force: true)
        displaysFollowUp?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.sync(force: true) } }
        displaysFollowUp = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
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
        guard isOn, let m = members[windowID], m.group.display == displayID,
              let display = showingDisplay(of: m.group), var group = groups[m.group] else { return false }
        fight.userTouched(id: windowID)
        group.select(id: windowID)
        groups[m.group] = group
        ensureFrame(for: windowID, in: display, hasWindows: !group.items.isEmpty)
        Self.focusWindow(m.window)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(windowID)
        return true
    }

    /// Closes the window, or quits the app and its bundled background/helper processes when it's the app's last window.
    /// Never quits Finder or Desktab itself.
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
        guard group.move(id: windowID, toIndex: destination) else { return false }
        groups[m.group] = group
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        return true
    }

    /// Multi-finger horizontal swipe switches one tab left or right on the display under `point`.
    func swipe(_ event: SwipeEvent, at point: CGPoint) {
        guard isOn else { return }
        if case .began = event {
            onSwipeBegan?()
            swipeDisplayID = Displays.display(containing: point, in: ScreenModel.current())?.id
        }
        guard let side = swipeSwitcher.feed(event) else { return }
        let displays = ScreenModel.current()
        let displayID = swipeDisplayID ?? Displays.display(containing: point, in: displays)?.id ?? displays.first?.id
        guard let displayID else { return }
        _ = stepTab(toward: side, onDisplay: displayID, crossesDisplays: false)
    }

    /// Global shortcuts (`⌃←/→`, `super + ←/→`, `super + ⇧ + ←/→`, `super + 1–9`).
    @discardableResult
    func perform(_ action: TabAction, on window: AXUIElement) -> Bool {
        guard isOn, let id = Spaces.windowNumber(of: window), let key = members[id]?.group,
              let display = showingDisplay(of: key) else { return false }
        switch action {
        case .select(let side):
            return stepTab(toward: side, onDisplay: display.id, crossesDisplays: true)
        case .swap(let side):
            return swapTab(id, in: key, on: display, toward: side, crossesDisplays: true)
        case .selectTab(let number):
            return selectNumber(number, in: key, on: display)
        }
    }

    /// Fallback for `⌃←/→` when focus is on the tab bar or a non-wrapped window: switches tabs on the pointer's display.
    @discardableResult
    func performOnActiveDisplay(_ action: TabAction) -> Bool {
        guard isOn else { return false }
        let displays = ScreenModel.current()
        let pointer = CGEvent(source: nil)?.location ?? .zero
        guard let display = Displays.display(containing: pointer, in: displays) ?? displays.first,
              let space = Spaces.current(on: display.id) else { return false }
        let key = GroupKey(space: space, display: display.id)
        switch action {
        case .select(let side):
            return stepTab(toward: side, onDisplay: display.id, crossesDisplays: true)
        case .selectTab(let number):
            return selectNumber(number, in: key, on: display)
        case .swap:
            return false
        }
    }

    /// Handles keyboard input when the Desktab tab bar itself is the active (key) window.
    @discardableResult
    func handleBarKey(_ action: TabBarKeyAction, onDisplay displayID: UInt32) -> Bool {
        guard isOn, let space = Spaces.current(on: displayID) else { return false }
        let key = GroupKey(space: space, display: displayID)
        guard let display = showingDisplay(of: key), var group = groups[key], !group.items.isEmpty else { return false }
        let activeID = group.activeID ?? group.items[0].id
        switch action {
        case .select(let side):
            guard let nextID = group.step(toward: side) else { return false }
            groups[key] = group
            ensureFrame(for: nextID, in: display, hasWindows: true)
            if let w = members[nextID]?.window {
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
        case .swap(let side):
            guard group.swap(id: activeID, toward: side) else { return false }
            groups[key] = group
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
        case .selectTab(let number):
            guard let targetID = group.selectNumber(number) else { return false }
            groups[key] = group
            ensureFrame(for: targetID, in: display, hasWindows: true)
            if let w = members[targetID]?.window {
                AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            }
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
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

    // MARK: - Navigation & cross-display helpers

    private func stepTab(toward side: TabSide, onDisplay displayID: UInt32, crossesDisplays: Bool) -> Bool {
        let displays = ScreenModel.current()
        guard let display = displays.first(where: { $0.id == displayID }),
              let space = Spaces.current(on: displayID) else { return false }
        let key = GroupKey(space: space, display: displayID)
        if var group = groups[key], let nextID = group.step(toward: side), let m = members[nextID] {
            groups[key] = group
            ensureFrame(for: nextID, in: display, hasWindows: true)
            Self.focusWindow(m.window)
            emitBarUpdate(displays: displays, position: barPosition(), refreshMetadata: false)
            feedback.tick()
            updateKeyTarget(nextID)
            return true
        }
        guard crossesDisplays,
              let nextDisplay = Displays.adjacent(to: display, toward: side == .left ? .left : .right, in: displays),
              let nextSpace = Spaces.current(on: nextDisplay.id),
              let nextGroup = groups[GroupKey(space: nextSpace, display: nextDisplay.id)],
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
        if group.swap(id: id, toward: side) {
            groups[key] = group
            emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
            feedback.tick()
            return true
        }
        guard crossesDisplays else { return false }
        let displays = ScreenModel.current()
        guard let nextDisplay = Displays.adjacent(to: display, toward: side == .left ? .left : .right, in: displays),
              let nextSpace = Spaces.current(on: nextDisplay.id) else { return false }
        let destKey = GroupKey(space: nextSpace, display: nextDisplay.id)
        let insertAt = side == .right ? 0 : (groups[destKey]?.items.count ?? 0)
        guard moveIntoGroup(id, destKey, at: insertAt) else { return false }
        apply(forcePlacement: true)
        if let w = members[id]?.window { Self.focusWindow(w) }
        feedback.tick()
        return true
    }

    private func selectNumber(_ number: Int, in key: GroupKey, on display: Display) -> Bool {
        guard var group = groups[key], let targetID = group.selectNumber(number), let m = members[targetID] else {
            return false
        }
        groups[key] = group
        ensureFrame(for: targetID, in: display, hasWindows: true)
        Self.focusWindow(m.window)
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: false)
        feedback.tick()
        updateKeyTarget(targetID)
        return true
    }

    @discardableResult
    private func moveIntoGroup(_ id: UInt32, _ destKey: GroupKey, at index: Int?) -> Bool {
        guard let from = members[id]?.group, from != destKey, var m = takeOut(id) else { return false }
        var dest = groups[destKey] ?? TabStrip()
        dest.insert(id, at: index)
        dest.select(id: id)
        groups[destKey] = dest
        m.group = destKey
        m.lastSet = nil
        m.fittedIn = nil
        members[id] = m
        arriving[id] = ProcessInfo.processInfo.systemUptime + 2
        return true
    }

    // MARK: - Watcher events & settle

    private func handle(_ event: WindowWatcher.Event) {
        switch event {
        case .windowsChanged: windowsChangedPending = true; scheduleSync()
        case .spaceChanged: scheduleSync()
        case .focused(let window): updateKeyTarget(Spaces.windowNumber(of: window)); focus(window)
        case .focusedNone: keyTarget = false
        case .frameChanged(let window): frameChanged(window)
        }
    }

    private func focus(_ window: AXUIElement) {
        guard let id = Spaces.windowNumber(of: window), let key = members[id]?.group,
              let display = showingDisplay(of: key), var group = groups[key] else { return }
        let changed = group.activeID != id
        group.select(id: id)
        groups[key] = group
        let reclaimed = fight.hasGivenUp(id: id)
        if reclaimed {
            fight.userTouched(id: id)
            ensureFrame(for: id, in: display, hasWindows: true)
        }
        emitBarUpdate(displays: ScreenModel.current(), position: barPosition(), refreshMetadata: changed || reclaimed)
    }

    private func frameChanged(_ window: AXUIElement) {
        guard !windows.isApplyingGroup, let id = Spaces.windowNumber(of: window),
              let lastSet = members[id]?.lastSet, let frame = AX.frame(of: window),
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
        guard isOn, !unsettled.isEmpty else { return }
        if windows.isApplyingGroup || Self.leftButtonDown { scheduleSettle(); return }
        let ids = unsettled, byUser = userMoved, notCounted = uncounted
        unsettled = []; userMoved = []; uncounted = []
        let now = ProcessInfo.processInfo.systemUptime
        let displays = ScreenModel.current()
        var needsApply = false
        for id in ids {
            guard let m = members[id], let lastSet = m.lastSet, showingDisplay(of: m.group, among: displays) != nil,
                  let frame = AX.frame(of: m.window), !TabBarLayout.framesMatch(frame, lastSet) else { continue }
            let decision = WindowRehome.decide(frame: frame, space: Spaces.space(of: m.window),
                                               groupSpace: m.group.space, groupDisplay: m.group.display,
                                               arriving: arriving[id] != nil, displays: displays)
            switch decision {
            case .stay: break
            case .resync: scheduleSync(); continue
            case .join(let otherDisplayID):
                if let otherDisplay = displays.first(where: { $0.id == otherDisplayID }),
                   let space = Spaces.current(on: otherDisplay.id),
                   moveIntoGroup(id, GroupKey(space: space, display: otherDisplay.id), at: nil) {
                    needsApply = true
                }
                continue
            }
            if byUser.contains(id) {
                fight.userTouched(id: id)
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
        keyTarget = id.map { members[$0] != nil } ?? false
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
        displays.first { $0.id == key.display && Spaces.current(on: $0.id) == key.space }
    }

    private func sync(force: Bool = false) {
        syncScheduled = false
        let afterWindowsChanged = windowsChangedPending
        windowsChangedPending = false
        guard isOn else { return }
        let showing = showingDisplays(), displays = ScreenModel.current()
        let groupsBefore = groups, membersBefore = members.mapValues(\.group)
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

        for (id, m) in members where !unread.contains(Self.pid(of: m.window)) {
            if showing[m.group.space] != nil, listed[id] == nil { leave(id); continue }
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
                       let otherSpace = Spaces.current(on: otherDisplay.id) {
                        moveIntoGroup(id, GroupKey(space: otherSpace, display: otherDisplay.id), at: nil)
                    }
                }
                continue
            }
            leave(id)
        }
        away = away.filter { !Self.isGone($0.value.window) }

        var joining: [GroupKey: [(id: UInt32, frame: CGRect)]] = [:]
        for (id, w) in listed where members[id] == nil {
            guard let space = Spaces.space(of: w), let frame = AX.frame(of: w),
                  let display = Self.display(showing: space, for: frame, in: showing) else { continue }
            let key = GroupKey(space: space, display: display.id)
            joining[key, default: []].append((id, frame))
            members[id] = Member(window: w, group: key, original: away[id]?.original ?? frame, lastSet: nil, fittedIn: nil)
        }

        let focused = AppDelegate.focusedWindow().flatMap(Spaces.windowNumber(of:))
        defer { updateKeyTarget(focused) }

        for (key, list) in joining {
            var group = groups[key] ?? TabStrip()
            if group.items.isEmpty {
                for id in TabStrip.adopt(list) { group.insert(id, at: group.items.count) }
            } else {
                var previous: UInt32?
                for j in list.sorted(by: { $0.frame.minX < $1.frame.minX }) {
                    let at = (away[j.id]?.neighbours).flatMap(group.returnIndex)
                        ?? previous.flatMap(group.index(of:)).map { $0 + 1 }
                    group.insert(j.id, at: at)
                    previous = j.id
                }
            }
            for j in list { away[j.id] = nil }
            if let focused, list.contains(where: { $0.id == focused }) {
                group.select(id: focused)
            }
            groups[key] = group
        }

        for display in displays {
            guard let space = Spaces.current(on: display.id) else { continue }
            let key = GroupKey(space: space, display: display.id)
            if let before = groupsBefore[key], let after = groups[key],
               let oldActive = before.activeID, after.index(of: oldActive) == nil,
               let newActive = after.activeID, let m = members[newActive] {
                Self.focusWindow(m.window)
            }
        }

        let showingNow = Set(showing.keys)
        defer { lastShowing = showingNow }
        let changed = groups != groupsBefore || members.mapValues(\.group) != membersBefore
        if afterWindowsChanged, !changed { syncLater(after: 0.3) }
        guard force || changed || showingNow != lastShowing else { return }
        apply(forcePlacement: force || showingNow != lastShowing)
    }

    private func apply(forcePlacement: Bool) {
        let displays = ScreenModel.current()
        let position = barPosition()
        appliedBarPosition = position
        let held = userMoved.isEmpty || !Self.leftButtonDown ? [] : userMoved
        var placements: [WindowPlacement] = []
        var moved: [(id: UInt32, target: CGRect)] = []
        for display in displays {
            guard let space = Spaces.current(on: display.id),
                  let group = groups[GroupKey(space: space, display: display.id)],
                  !group.items.isEmpty else { continue }
            let split = TabBarLayout.split(visibleFrame: display.visibleFrame, position: position, hasWindows: true)
            for item in group.items {
                guard let m = members[item.id], !held.contains(item.id), !fight.hasGivenUp(id: item.id) else { continue }
                if !forcePlacement, let fitted = m.fittedIn, TabBarLayout.framesMatch(fitted, split.contentFrame) {
                    continue
                }
                placements.append(WindowPlacement(window: m.window, frame: split.contentFrame))
                moved.append((item.id, split.contentFrame))
            }
        }
        emitBarUpdate(displays: displays, position: position, refreshMetadata: true)
        guard !placements.isEmpty else { return }
        windows.applyGroup(placements) { [weak self] in
            guard let self else { return }
            for (id, target) in moved {
                guard let m = self.members[id] else { continue }
                let actual = AX.frame(of: m.window)
                self.members[id]?.fittedIn = target
                self.members[id]?.lastSet = actual
                guard let actual else { continue }
                if actual.width < target.width - 8 || actual.height < target.height - 8 {
                    let centered = Self.centeredFrame(size: actual.size, in: target)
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

    private static func centeredFrame(size: CGSize, in target: CGRect) -> CGRect {
        CGRect(
            x: (target.minX + max(0, target.width - size.width) / 2).rounded(),
            y: (target.minY + max(0, target.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    private func ensureFrame(for id: UInt32, in display: Display, hasWindows: Bool) {
        guard let m = members[id], !fight.hasGivenUp(id: id) else { return }
        let split = TabBarLayout.split(visibleFrame: display.visibleFrame, position: barPosition(), hasWindows: hasWindows)
        if let fitted = m.fittedIn, TabBarLayout.framesMatch(fitted, split.contentFrame) { return }
        windows.place(split.contentFrame, of: m.window)
        let actual = AX.frame(of: m.window)
        members[id]?.fittedIn = split.contentFrame
        if let actual, actual.width < split.contentFrame.width - 8 || actual.height < split.contentFrame.height - 8 {
            let centered = Self.centeredFrame(size: actual.size, in: split.contentFrame)
            windows.place(centered, of: m.window)
            members[id]?.lastSet = AX.frame(of: m.window) ?? centered
        } else {
            members[id]?.lastSet = actual ?? split.contentFrame
        }
    }

    private func emitBarUpdate(displays: [Display], position: TabBarPosition, refreshMetadata: Bool) {
        guard let onBarUpdate else { return }
        guard isOn else { onBarUpdate([:]); return }
        var result: [UInt32: TabBarDisplayState] = [:]
        for display in displays {
            guard let space = Spaces.current(on: display.id),
                  let group = groups[GroupKey(space: space, display: display.id)],
                  !group.items.isEmpty else { continue }
            let split = TabBarLayout.split(visibleFrame: display.visibleFrame, position: position, hasWindows: true)
            guard let parentFrame = split.parentFrame, let barFrame = split.barFrame else { continue }
            let items: [TabBarItemState] = group.items.compactMap { item in
                guard let m = members[item.id] else { return nil }
                let meta = metadata(for: item.id, window: m.window, refresh: refreshMetadata)
                return TabBarItemState(
                    id: item.id,
                    title: meta.title,
                    appName: meta.appName,
                    tabLabel: meta.tabLabel,
                    appIcon: meta.appIcon,
                    isActive: group.activeID == item.id
                )
            }
            guard !items.isEmpty else { continue }
            result[display.id] = TabBarDisplayState(
                display: display,
                position: position,
                parentFrame: parentFrame,
                barFrame: barFrame,
                contentFrame: split.contentFrame,
                items: items
            )
        }
        onBarUpdate(result)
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
        let title = Self.readTitle(of: window)
        let tabLabel = BrowserWindowInspector.tabLabel(
            for: window, bundleID: bundleID, appName: appName, windowTitle: title
        )
        let meta = WindowMeta(title: title, appName: appName, tabLabel: tabLabel, bundleID: bundleID, appIcon: app?.icon)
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
        if groups[m.group]?.items.isEmpty == true { groups[m.group] = nil }
        return m
    }

    private func leave(_ id: UInt32) {
        guard let m = members[id] else { return }
        let neighbours = groups[m.group]?.neighbours(of: id)
        takeOut(id)
        guard !Self.isGone(m.window) else { return }
        away[id] = Away(window: m.window, original: m.original,
                        neighbours: AppActions.isMinimized(m.window) ? neighbours : nil)
    }

    private func restoreAll() {
        let displays = ScreenModel.current()
        for m in members.values {
            let target = Self.onScreenFrame(m.original, displays: displays, fallback: m.group.display)
            windows.place(target, of: m.window)
        }
        for a in away.values {
            let target = Self.onScreenFrame(a.original, displays: displays, fallback: nil)
            windows.place(target, of: a.window)
        }
        groups = [:]; members = [:]; away = [:]; windowMeta = [:]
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
