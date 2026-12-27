import AppKit
import ApplicationServices

/// Follows window lifecycle through one AXObserver per regular app, and app and desktop changes through
/// NSWorkspace, reporting them as plain events on the main actor.
@MainActor
final class WindowWatcher {
    enum Event {
        case windowsChanged
        case focused(AXUIElement)
        case focusedNone
        case frameChanged(AXUIElement)
        case spaceChanged
    }

    var onEvent: ((Event) -> Void)?

    /// How long an Accessibility call to an app may take before giving up, so a hung app never stalls DeskTabs.
    static let messagingTimeout: Float = 0.25

    private static let appNotifications = [
        kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification, kAXApplicationHiddenNotification, kAXApplicationShownNotification,
    ]

    static let retryDelays: [TimeInterval] = [0.5, 1, 2]

    private struct Watched { let observer: AXObserver; let element: AXUIElement }
    private var watched: [pid_t: Watched] = [:]
    private var retrying: Set<pid_t> = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var runningApps: NSKeyValueObservation?
    /// Holds each app too, since observing one doesn't keep it alive.
    private var policies: [pid_t: (app: NSRunningApplication, observation: NSKeyValueObservation)] = [:]

    func start() {
        guard workspaceTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ handle: @escaping @MainActor (Notification) -> Void) {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                nonisolated(unsafe) let note = note
                MainActor.assumeIsolated { handle(note) }
            })
        }
        on(NSWorkspace.didLaunchApplicationNotification) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.scheduleObserve(app.processIdentifier, attempt: 0)
            self.onEvent?(.windowsChanged)
        }
        on(NSWorkspace.didTerminateApplicationNotification) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self.unobserve(app.processIdentifier)
            self.onEvent?(.windowsChanged)
        }
        on(NSWorkspace.didActivateApplicationNotification) { [weak self] note in
            guard let self else { return }
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               !self.retrying.contains(app.processIdentifier) {
                self.observe(app, attempt: 0, late: true)
            }
            guard let window = AppDelegate.focusedWindow() else { self.onEvent?(.focusedNone); return }
            self.onEvent?(.focused(window))
        }
        on(NSWorkspace.activeSpaceDidChangeNotification) { [weak self] _ in
            guard let self else { return }
            for pid in self.watched.keys { self.registerDestroyed(pid) }
            self.onEvent?(.spaceChanged)
        }
        for app in NSWorkspace.shared.runningApplications { observe(app, attempt: 0, late: false) }
        // macOS posts no launch or quit notification for apps without a Dock icon, but does list them here.
        runningApps = NSWorkspace.shared.observe(\.runningApplications) { @Sendable [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.followPolicies() } }
        }
        followPolicies()
    }

    func stop() {
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens = []
        runningApps = nil
        policies = [:]
        retrying = []
        for pid in Array(watched.keys) { unobserve(pid) }
    }

    enum Registration { case registered, skipped, retry }

    static func registration(_ result: AXError) -> Registration {
        switch result {
        case .success, .notificationAlreadyRegistered: return .registered
        case .cannotComplete, .invalidUIElement: return .retry
        default: return .skipped
        }
    }

    static func retryDelay(afterAttempt attempt: Int) -> TimeInterval? {
        retryDelays.indices.contains(attempt) ? retryDelays[attempt] : nil
    }

    /// Regular app, standard window subrole, size settable, not minimized, not fullscreen, app not hidden,
    /// on a single desktop, and not DeskTabs' own window.
    static func isEligible(_ window: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, !app.isHidden,
              AX.value(window, kAXSubroleAttribute) as String? == kAXStandardWindowSubrole else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable) == .success, settable.boolValue
        else { return false }
        return !AppActions.isMinimized(window) && !AX.isFullScreen(window) && Spaces.space(of: window) != nil
    }

    /// Every eligible window on the showing desktops, plus PIDs of apps that timed out answering AX queries.
    static func eligibleWindowsReport() -> (windows: [AXUIElement], unread: Set<pid_t>) {
        let showing = Set(ScreenModel.current().compactMap { Spaces.current(on: $0.id) })
        var unread: Set<pid_t> = []
        var windows: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isHidden && app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let pid = app.processIdentifier
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
            if result == .cannotComplete { unread.insert(pid); continue }
            for w in value as? [AXUIElement] ?? [] {
                AXUIElementSetMessagingTimeout(w, messagingTimeout)
                var subrole: CFTypeRef?
                if AXUIElementCopyAttributeValue(w, kAXSubroleAttribute as CFString, &subrole) == .cannotComplete {
                    unread.insert(pid); break
                }
                if isEligible(w), Spaces.space(of: w).map(showing.contains) == true { windows.append(w) }
            }
        }
        return (windows.filter { w in var pid: pid_t = 0; AXUIElementGetPid(w, &pid); return !unread.contains(pid) }, unread)
    }

    // MARK: - Observers

    /// Follows which running apps have a Dock icon. Apps that hide in the menu bar drop theirs and take it back later,
    /// often after their window is already open and focused.
    private func followPolicies() {
        guard !workspaceTokens.isEmpty else { return }
        let apps = NSWorkspace.shared.runningApplications
        let running = Set(apps.map(\.processIdentifier))
        for pid in Array(policies.keys) where !running.contains(pid) {
            policies[pid] = nil
            unobserve(pid)
        }
        for app in apps where policies[app.processIdentifier] == nil {
            let pid = app.processIdentifier
            policies[pid] = (app, app.observe(\.activationPolicy) { @Sendable [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.policyChanged(pid) } }
            })
        }
    }

    private func policyChanged(_ pid: pid_t) {
        guard !workspaceTokens.isEmpty, let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular else { return }
        if !retrying.contains(pid) { observe(app, attempt: 0, late: true) }
        onEvent?(.windowsChanged)
    }

    private func observe(_ app: NSRunningApplication, attempt: Int, late: Bool) {
        let pid = app.processIdentifier
        guard !workspaceTokens.isEmpty, !app.isTerminated, app.activationPolicy == .regular,
              pid != ProcessInfo.processInfo.processIdentifier, watched[pid] == nil else { return }
        if let w = register(pid) {
            watched[pid] = w
            registerDestroyed(pid)
            guard late else { return }
            onEvent?(.windowsChanged)
            if pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
               let window = AX.element(w.element, kAXFocusedWindowAttribute) {
                onEvent?(.focused(window))
            }
            return
        }
        guard let delay = Self.retryDelay(afterAttempt: attempt) else {
            log.notice("watcher: pid \(pid) not answering; trying again when it activates")
            return
        }
        scheduleObserve(pid, attempt: attempt + 1, after: delay)
    }

    private func scheduleObserve(_ pid: pid_t, attempt: Int, after delay: TimeInterval = WindowWatcher.retryDelays[0]) {
        retrying.insert(pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.retrying.remove(pid) != nil,
                      let app = NSRunningApplication(processIdentifier: pid) else { return }
                self.observe(app, attempt: attempt, late: true)
            }
        }
    }

    private func register(_ pid: pid_t) -> Watched? {
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, refcon in
            guard let refcon else { return }
            MainActor.assumeIsolated {
                Unmanaged<WindowWatcher>.fromOpaque(refcon).takeUnretainedValue().handle(notification as String, element)
            }
        }, &created) == .success, let observer = created else { return nil }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.appNotifications {
            let result = AXObserverAddNotification(observer, element, name as CFString, refcon)
            switch Self.registration(result) {
            case .registered: continue
            case .skipped: log.notice("watcher: pid \(pid) has no \(name, privacy: .public): \(result.rawValue)")
            case .retry:
                log.notice("watcher: pid \(pid) \(name, privacy: .public) failed: \(result.rawValue)")
                return nil
            }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return Watched(observer: observer, element: element)
    }

    private func registerDestroyed(_ pid: pid_t) {
        guard let w = watched[pid] else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for window in AX.value(w.element, kAXWindowsAttribute) as [AXUIElement]? ?? [] {
            AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
            guard AXObserverAddNotification(w.observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
                    != .cannotComplete else { return }
        }
    }

    private func unobserve(_ pid: pid_t) {
        retrying.remove(pid)
        guard let w = watched.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(w.observer), .commonModes)
    }

    private func handle(_ notification: String, _ element: AXUIElement) {
        switch notification {
        case kAXWindowCreatedNotification:
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success, let w = watched[pid] {
                AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
                AXObserverAddNotification(w.observer, element, kAXUIElementDestroyedNotification as CFString,
                                          Unmanaged.passUnretained(self).toOpaque())
            }
            onEvent?(.windowsChanged)
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success,
                  pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            onEvent?(.focused(element))
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            onEvent?(.frameChanged(element))
        default:
            onEvent?(.windowsChanged)
        }
    }
}
