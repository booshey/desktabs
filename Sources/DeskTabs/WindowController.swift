import AppKit
import ApplicationServices
import DeskTabsCore

/// One window's target frame in a batch placement.
struct WindowPlacement {
    let window: AXUIElement
    let frame: CGRect
}

/// Applies window frames through Accessibility, suspending AXEnhancedUserInterface briefly when needed
/// so apps like Firefox/Electron don't lag or tear during placement.
@MainActor
final class WindowController {
    private struct Key: Hashable {
        let element: AXUIElement
        func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
    }

    private var sizeFailures: Set<Key> = []
    private var positionFailures: Set<Key> = []
    private(set) var isApplyingGroup = false

    private var enhancedUI = EnhancedUISuspension<pid_t>()
    private var enhancedUIRecords: [EnhancedUIRecord] = []
    private var enhancedUIRestore: Timer?
    static let enhancedUIRecordsKey = "desktabsEnhancedUIOff"
    static let enhancedUIAttribute = "AXEnhancedUserInterface"
    static let enhancedUIRestoreDelay: TimeInterval = 1.5
    static let probeTimeout: Float = 0.02

    /// Returns false when the app didn't take the new position, usually because it is busy.
    @discardableResult
    func place(_ frame: CGRect, of window: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(window, WindowWatcher.messagingTimeout)
        setSize(frame.size, of: window)
        let moved = setPosition(frame.origin, of: window)
        setSize(frame.size, of: window)
        return moved
    }

    static let slideTimeout: Float = 0.05

    func prepareToSlide(_ window: AXUIElement) {
        suspendEnhancedUI(for: [window])
        if !enhancedUI.isIdle { scheduleEnhancedUIRestore() }
        AXUIElementSetMessagingTimeout(window, Self.slideTimeout)
    }

    /// Takes a window one step along a slide. Returns false when the app is too slow to keep up.
    func slide(_ window: AXUIElement, to frame: CGRect, resizes: Bool) -> Bool {
        let began = ProcessInfo.processInfo.systemUptime
        guard setPosition(frame.origin, of: window), !resizes || setSize(frame.size, of: window) else { return false }
        return ProcessInfo.processInfo.systemUptime - began < TimeInterval(Self.slideTimeout)
    }

    /// The same for a window that may not fill its pane: it is offered the pane's size and centered at the size it takes.
    /// With `settles`, `isSettled` tells whether that is the final size. Returns nil when the app is too slow to keep up.
    func slideCentered(_ window: AXUIElement, in pane: CGRect, resizes: Bool, settles: Bool) -> (frame: CGRect, isSettled: Bool)? {
        let began = ProcessInfo.processInfo.systemUptime
        func isSlow() -> Bool { ProcessInfo.processInfo.systemUptime - began >= TimeInterval(Self.slideTimeout) }
        func center() -> CGRect? {
            guard let frame = AX.frame(of: window) else { return nil }
            let origin = TabBarLayout.centeredFrame(ofUndersized: frame.size, in: pane)?.origin ?? pane.origin
            if frame.origin != origin, !setPosition(origin, of: window) { return nil }
            return CGRect(origin: origin, size: frame.size)
        }
        // Moving first leaves room to grow, which macOS cuts short at the screen edge.
        guard var frame = center(), !isSlow() else { return nil }
        guard resizes else { return (frame, false) }
        // Fixed-size windows refuse this, which is fine.
        setSize(pane.size, of: window)
        guard !isSlow(), let resized = center() else { return nil }
        frame = resized
        guard settles else { return (frame, false) }
        // Growing may have been cut short before the window was centered. A size that holds now is the app's choice.
        setSize(pane.size, of: window)
        guard !isSlow(), let last = AX.frame(of: window) else { return nil }
        return (last, TabBarLayout.framesMatch(last, frame))
    }

    /// Places a batch of windows immediately (size → position → size) and runs `completion`.
    func applyGroup(_ placements: [WindowPlacement], completion: (() -> Void)? = nil) {
        sizeFailures = []
        positionFailures = []
        guard !placements.isEmpty else {
            completion?()
            return
        }
        isApplyingGroup = true
        suspendEnhancedUI(for: placements.map(\.window))
        for item in placements {
            AXUIElementSetMessagingTimeout(item.window, WindowWatcher.messagingTimeout)
            guard let current = AX.frame(of: item.window) else { continue }
            let resized = current.size != item.frame.size
            if resized, !setSize(item.frame.size, of: item.window) {
                sizeFailures.insert(Key(element: item.window))
                continue
            }
            if !setPosition(item.frame.origin, of: item.window) {
                positionFailures.insert(Key(element: item.window))
            }
            if resized, !setSize(item.frame.size, of: item.window) {
                sizeFailures.insert(Key(element: item.window))
            }
        }
        isApplyingGroup = false
        if !enhancedUI.isIdle { scheduleEnhancedUIRestore() }
        completion?()
    }

    func setFailed(_ window: AXUIElement) -> Bool {
        let key = Key(element: window)
        return sizeFailures.contains(key) || positionFailures.contains(key)
    }

    // MARK: - Enhanced UI suspension & crash recovery

    private func suspendEnhancedUI(for windows: [AXUIElement]) {
        enhancedUIRestore?.invalidate()
        enhancedUIRestore = nil
        for w in windows {
            var pid: pid_t = 0
            guard AXUIElementGetPid(w, &pid) == .success, enhancedUI.needsLook(pid) else { continue }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, Self.probeTimeout)
            guard AX.value(app, Self.enhancedUIAttribute) as Bool? == true else { continue }
            AXUIElementSetAttributeValue(app, Self.enhancedUIAttribute as CFString, kCFBooleanFalse)
            guard AX.value(app, Self.enhancedUIAttribute) as Bool? == false else { continue }
            enhancedUI.turnedOff(pid)
            let running = NSRunningApplication(processIdentifier: pid)
            enhancedUIRecords.append(EnhancedUIRecord(bundle: running?.bundleIdentifier, pid: pid,
                                                      launched: running?.launchDate?.timeIntervalSince1970))
            UserDefaults.standard.set(EnhancedUIRecord.encode(enhancedUIRecords), forKey: Self.enhancedUIRecordsKey)
        }
    }

    private func scheduleEnhancedUIRestore() {
        enhancedUIRestore?.invalidate()
        let timer = Timer(timeInterval: Self.enhancedUIRestoreDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreEnhancedUI() }
        }
        RunLoop.main.add(timer, forMode: .common)
        enhancedUIRestore = timer
    }

    func restoreEnhancedUI() {
        enhancedUIRestore?.invalidate()
        enhancedUIRestore = nil
        for pid in enhancedUI.end() { Self.turnOnEnhancedUI(pid) }
        if !enhancedUIRecords.isEmpty {
            enhancedUIRecords = []
            UserDefaults.standard.removeObject(forKey: Self.enhancedUIRecordsKey)
        }
    }

    func restoreEnhancedUIAfterCrash() {
        let recorded = EnhancedUIRecord.decode(UserDefaults.standard.data(forKey: Self.enhancedUIRecordsKey))
        guard !recorded.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: Self.enhancedUIRecordsKey)
        let running = recorded.compactMap { r in
            NSRunningApplication(processIdentifier: r.pid).map {
                EnhancedUIRecord(bundle: $0.bundleIdentifier, pid: r.pid, launched: $0.launchDate?.timeIntervalSince1970)
            }
        }
        for pid in EnhancedUIRecord.toRestore(recorded, running: running) {
            log.notice("turning AXEnhancedUserInterface back on in pid \(pid) after unclean exit")
            Self.turnOnEnhancedUI(pid)
        }
    }

    private static func turnOnEnhancedUI(_ pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, WindowWatcher.messagingTimeout)
        AXUIElementSetAttributeValue(app, enhancedUIAttribute as CFString, kCFBooleanTrue)
    }

    // MARK: - Low-level AX setters

    @discardableResult
    private func setSize(_ size: CGSize, of window: AXUIElement) -> Bool {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return false }
        return check(AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value), "size")
    }

    @discardableResult
    private func setPosition(_ point: CGPoint, of window: AXUIElement) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return check(AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value), "position")
    }

    @discardableResult
    private func check(_ error: AXError, _ what: String) -> Bool {
        if error != .success { log.notice("AX \(what, privacy: .public) failed: \(error.rawValue)") }
        return error == .success
    }
}
