import AppKit
import DeskTabsCore
import os

/// Whether a Settings shortcut recorder is waiting for a key; the event tap passes all keys through meanwhile.
enum ShortcutRecording {
    private static let active = OSAllocatedUnfairLock(initialState: false)
    static var isActive: Bool { active.withLock { $0 } }
    static func set(_ on: Bool) { active.withLock { $0 = on } }
}

/// Snapshot of preferences needed on the event-tap thread.
struct TapSettings: Sendable {
    var enabled: Bool = true
    var toggleShortcut: (Int64, UInt64)?
    var hotkeyModifier: UInt64 = Hotkeys.control | Hotkeys.option
    var swipeFingers: Int = 4
}

/// Session event tap on its own high-priority thread: captures DeskTabs keyboard shortcuts (`⌃` + arrows, `super + ←/→`,
/// `super + ⇧ + ←/→`, `super + 1–9`, global toggle), watches left-mouse-up for window drag settle, and runs the
/// multi-finger trackpad touch source + Dock-swipe gate so 3-/4-finger swipes switch tabs and DeskTabs desktops instead
/// of macOS desktops and Mission Control.
final class EventTapService: @unchecked Sendable {
    var onToggle: (@MainActor () -> Void)?
    var onTabHotkey: (@MainActor (TabAction) -> Void)?
    var onMouseUp: (@MainActor () -> Void)?
    var onSwipe: (@MainActor (SwipeEvent, CGPoint) -> Void)?

    let touchSource = TouchSource()

    private let settings = OSAllocatedUnfairLock(initialState: TapSettings())
    private let keyTarget = OSAllocatedUnfairLock(initialState: false)
    private let swipe = OSAllocatedUnfairLock(initialState: SwipeState())

    private var tap: CFMachPort?
    private var dockTap: CFMachPort?
    private var swipeWatchdog: Timer?
    private var started = false

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init() {
        touchSource.onFrame = { [weak self] frame in
            guard let self else { return }
            swipe.withLock { s in
                s.lastFeed = Self.now
                deliver(s.tracker.feed(frame), &s)
            }
        }
    }

    /// Updates tap settings from the main thread and starts/stops trackpad swipe capture as needed.
    func update(_ newSettings: TapSettings) {
        let oldFingers = settings.withLock { s in
            let prev = s.enabled ? s.swipeFingers : 0
            s = newSettings
            return prev
        }
        let fingers = newSettings.enabled ? newSettings.swipeFingers : 0
        guard fingers != oldFingers else { return }
        if fingers == 0 { touchSource.stop() }
        swipe.withLock { s in
            s.tracker.fingers = fingers
            deliver(s.tracker.reset(), &s)
            if fingers == 0 { s.gate.tapDisabledByUser() }
        }
        if fingers != 0 { touchSource.start() }
        if let dockTap { CGEvent.tapEnable(tap: dockTap, enable: fingers != 0) }
    }

    func setKeyTarget(_ inDeskTabs: Bool) {
        keyTarget.withLock { $0 = inDeskTabs }
    }

    /// After wake or trackpad reconnect: restart MultitouchSupport capture.
    func restartTouches() {
        let activeFingers = settings.withLock { $0.enabled ? $0.swipeFingers : 0 }
        guard activeFingers != 0 else { return }
        resetSwipe()
        touchSource.stop()
        touchSource.start()
    }

    /// Starts the tap thread; returns true if the session event tap was created.
    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            installTap()
            ready.signal()
            if tap != nil { CFRunLoopRun() }
        }
        thread.name = "DeskTabs event tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return started
    }

    // MARK: - Tap thread

    private func installTap() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            let service = Unmanaged<EventTapService>.fromOpaque(info!).takeUnretainedValue()
            return service.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("event tap creation failed")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        started = true
        installDockTap()
    }

    private func installDockTap() {
        let callback: CGEventTapCallBack = { _, type, event, info in
            let service = Unmanaged<EventTapService>.fromOpaque(info!).takeUnretainedValue()
            return service.handleDock(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        guard let dockTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: 1 << Self.dockEventType, callback: callback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log.error("Dock-swipe tap creation failed; swipes may also switch macOS desktops or open Mission Control")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, dockTap, 0), .commonModes)
        let fingers = settings.withLock { $0.enabled ? $0.swipeFingers : 0 }
        CGEvent.tapEnable(tap: dockTap, enable: fingers != 0)
        self.dockTap = dockTap
    }

    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            log.notice("event tap disabled by system; re-enabling")
            resetSwipe()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .keyDown:
            return handleKey(event)
        case .leftMouseUp:
            if let onMouseUp {
                DispatchQueue.main.async { MainActor.assumeIsolated { onMouseUp() } }
            }
            return false
        default:
            return false
        }
    }

    private func handleKey(_ event: CGEvent) -> Bool {
        if ShortcutRecording.isActive { return false }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags.rawValue
        let s = settings.withLock { $0 }

        if let onToggle, Hotkeys.matches(keyCode: keyCode, flags: flags, shortcut: s.toggleShortcut) {
            DispatchQueue.main.async { MainActor.assumeIsolated { onToggle() } }
            return true
        }
        guard s.enabled, let onTabHotkey else { return false }

        // Native ⌃ + arrows always switch window tabs and DeskTabs desktops while DeskTabs is active.
        if let action = TabHotkeys.ctrlArrow(keyCode: keyCode, flags: flags) {
            DispatchQueue.main.async { MainActor.assumeIsolated { onTabHotkey(action) } }
            return true
        }
        guard keyTarget.withLock({ $0 }) else { return false }
        if let action = TabHotkeys.action(keyCode: keyCode, flags: flags, superKey: s.hotkeyModifier) {
            DispatchQueue.main.async { MainActor.assumeIsolated { onTabHotkey(action) } }
            return true
        }
        return false
    }

    // MARK: - Multi-finger Dock-swipe gating

    static let dockEventType: UInt32 = 30
    private static let dockSwipeSubtype: Int64 = 23
    private static let subtypeField = CGEventField(rawValue: 110)!
    private static let motionField = CGEventField(rawValue: 123)!
    private static let phaseField = CGEventField(rawValue: 132)!
    private static let horizontalMotion: Int64 = 1
    private static let verticalMotion: Int64 = 2
    private static let freshFrame: TimeInterval = 0.1
    private static let staleSwipe: TimeInterval = 0.5

    private func handleDock(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            log.notice("Dock-swipe tap disabled by system; re-enabling")
            resetSwipe()
            let active = settings.withLock { $0.enabled && $0.swipeFingers != 0 }
            if let dockTap, active { CGEvent.tapEnable(tap: dockTap, enable: true) }
            return false
        }
        guard type.rawValue == Self.dockEventType else { return false }
        let isDockSwipe = event.getIntegerValueField(Self.subtypeField) == Self.dockSwipeSubtype
        let phase = event.getIntegerValueField(Self.phaseField)
        let motion = event.getIntegerValueField(Self.motionField)
        let now = Self.now
        return swipe.withLock { s in
            let fresh = now - s.lastFeed < Self.freshFrame
            if s.tracker.isSwiping, now - s.lastFeed > Self.staleSwipe { deliver(s.tracker.reset(), &s) }
            let armed = s.tracker.isArmed && fresh
            let isSwipe = motion == Self.horizontalMotion || motion == Self.verticalMotion
            let drop = s.gate.shouldDrop(isDockSwipe: isDockSwipe, isSwipe: isSwipe, phase: phase, armed: armed, now: now)
            // A pinch (Launchpad, Show Desktop) stays with macOS.
            if !drop, isDockSwipe, armed, phase == DockSwipeGate.phaseBegan {
                deliver(s.tracker.reject(), &s)
            }
            return drop
        }
    }

    private func watchSwipe() {
        guard swipeWatchdog == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let down = swipe.withLock { s in
                if s.tracker.isArmed, Self.now - s.lastFeed > Self.staleSwipe { deliver(s.tracker.reset(), &s) }
                return s.tracker.isArmed
            }
            guard !down else { return }
            timer.invalidate()
            swipeWatchdog = nil
        }
        RunLoop.main.add(timer, forMode: .common)
        swipeWatchdog = timer
    }

    private func resetSwipe() {
        swipe.withLock { s in deliver(s.tracker.reset(), &s) }
    }

    private struct SwipeState: Sendable {
        var tracker = SwipeTracker()
        var pendingMove: PendingMove?
        var lastFeed: TimeInterval = 0
        var gate = DockSwipeGate()
    }

    private final class PendingMove: @unchecked Sendable {
        var distance: CGFloat
        init(_ distance: CGFloat) { self.distance = distance }
    }

    private func deliver(_ events: [SwipeEvent], _ s: inout SwipeState) {
        guard let onSwipe else { return }
        for event in events {
            guard case .moved(let distance) = event else {
                s.pendingMove = nil
                DispatchQueue.main.async { [self] in
                    switch event {
                    case .began, .touchedDown: watchSwipe()
                    default: break
                    }
                    MainActor.assumeIsolated { onSwipe(event, Self.pointer) }
                }
                continue
            }
            if let pending = s.pendingMove { pending.distance += distance; continue }
            let pending = PendingMove(distance)
            s.pendingMove = pending
            DispatchQueue.main.async { [swipe] in
                let distance = swipe.withLock { s in
                    if s.pendingMove === pending { s.pendingMove = nil }
                    return pending.distance
                }
                MainActor.assumeIsolated { onSwipe(.moved(by: distance), Self.pointer) }
            }
        }
    }

    private static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }
}
