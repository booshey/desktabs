import AppKit
import DeskTabsCore

/// Decides when a hidden tab bar shows: it opens at the screen edge and closes once the pointer
/// has left it.
@MainActor
final class BarReveal {
    struct Target: Equatable {
        /// All in AX coordinates.
        let display: CGRect
        let position: TabBarPosition
        let barFrame: CGRect
    }

    /// Whether something keeps a display's bar open wherever the pointer is, such as an open menu.
    var isHeld: ((UInt32) -> Bool)?
    var onChange: ((UInt32, Bool) -> Void)?

    private var targets: [UInt32: Target] = [:]
    private var shown: Set<UInt32> = []
    private var pending: [UInt32: DispatchWorkItem] = [:]
    private var monitors: [Any] = []

    func isShown(_ displayID: UInt32) -> Bool { shown.contains(displayID) }

    /// The displays whose bar is hidden until the pointer calls for it. The pointer is only followed while there are any.
    func watch(_ targets: [UInt32: Target]) {
        let changed = targets != self.targets
        self.targets = targets
        shown.formIntersection(targets.keys)
        for id in Array(pending.keys) where targets[id] == nil { pending.removeValue(forKey: id)?.cancel() }
        if targets.isEmpty {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        } else if monitors.isEmpty {
            let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerMoved() }
            }
            let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.pointerMoved() }
                return event
            }
            monitors = [global, local].compactMap { $0 }
        }
        // A bar that moved or started hiding may no longer be under the pointer.
        if changed { pointerMoved() }
    }

    /// Takes on a bar that is in view already, so it hides once the pointer has left it. Call before `watch`.
    func adopt(_ displayID: UInt32) { shown.insert(displayID) }

    /// Starts over with a hidden bar, for a display whose bar was replaced.
    func reset(_ displayID: UInt32) {
        shown.remove(displayID)
        pending.removeValue(forKey: displayID)?.cancel()
    }

    /// Shows a display's bar without the pointer, for a shortcut that needs it.
    func show(_ displayID: UInt32) {
        guard targets[displayID] != nil else { return }
        pending.removeValue(forKey: displayID)?.cancel()
        guard shown.insert(displayID).inserted else { return }
        onChange?(displayID, true)
        pointerMoved()
    }

    private func pointerMoved() {
        for id in targets.keys {
            if wantsChange(id) { schedule(id) } else { pending.removeValue(forKey: id)?.cancel() }
        }
    }

    /// Whether the pointer calls for the opposite of what the bar is doing.
    private func wantsChange(_ id: UInt32) -> Bool {
        guard let target = targets[id], let pointer = CGEvent(source: nil)?.location else { return false }
        return shown.contains(id)
            ? !EdgeReveal.keepsOpen(pointer: pointer, display: target.display, position: target.position, barFrame: target.barFrame)
            : EdgeReveal.opens(pointer: pointer, display: target.display, position: target.position)
    }

    private func schedule(_ id: UInt32) {
        guard pending[id] == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending[id] = nil
                guard self.wantsChange(id) else { return }
                if self.shown.contains(id) {
                    if self.isHeld?(id) == true { self.schedule(id); return }
                    self.shown.remove(id)
                    self.onChange?(id, false)
                } else {
                    self.shown.insert(id)
                    self.onChange?(id, true)
                }
            }
        }
        pending[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (shown.contains(id) ? EdgeReveal.hideDelay : EdgeReveal.showDelay),
                                      execute: work)
    }
}
