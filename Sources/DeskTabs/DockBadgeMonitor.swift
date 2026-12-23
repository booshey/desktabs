import AppKit
import ApplicationServices
import DeskTabsCore
import Foundation

/// Reads app notification badges (`AXStatusLabel`) from macOS Dock items using the existing Accessibility permission.
@MainActor
final class DockBadgeMonitor {
    struct Snapshot: Equatable {
        var byBundlePath: [String: String] = [:]
        var byAppName: [String: String] = [:]
    }

    var onChange: (() -> Void)?

    private var snapshot = Snapshot()
    private var timer: Timer?
    private var followUp: DispatchWorkItem?
    private static let pollInterval: TimeInterval = 1.0

    func start() {
        refresh()
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        followUp?.cancel()
        followUp = nil
        snapshot = Snapshot()
    }

    /// Triggers an immediate check plus a brief follow-up (for apps that clear their Dock badge right after focusing).
    func refreshSoon() {
        refresh()
        followUp?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        followUp = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    /// The app's active Dock badge label, or nil when it has none.
    func badge(bundlePath: String?, appName: String) -> String? {
        if let bundlePath, let label = snapshot.byBundlePath[bundlePath.lowercased()] {
            return label
        }
        let nameKey = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot.byAppName[nameKey]
    }

    func refresh() {
        let next = Self.readDockBadges()
        guard next != snapshot else { return }
        snapshot = next
        onChange?()
    }

    private static func readDockBadges() -> Snapshot {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return Snapshot()
        }
        let dockElement = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(dockElement, 0.25)

        guard let topChildren: [AXUIElement] = AX.value(dockElement, kAXChildrenAttribute) else {
            return Snapshot()
        }

        var result = Snapshot()
        for child in topChildren where AX.role(child) == kAXListRole {
            guard let items: [AXUIElement] = AX.value(child, kAXChildrenAttribute) else { continue }
            for item in items {
                let subrole: String? = AX.value(item, kAXSubroleAttribute)
                guard subrole == "AXApplicationDockItem" else { continue }
                let rawStatus: String? = AX.value(item, "AXStatusLabel")
                guard let label = BadgeLabel.active(rawStatus) else { continue }

                if let url: URL = AX.value(item, kAXURLAttribute) {
                    let path = url.standardizedFileURL.path.lowercased()
                    if !path.isEmpty {
                        result.byBundlePath[path] = label
                    }
                }
                if let title: String = AX.value(item, kAXTitleAttribute) {
                    let key = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !key.isEmpty {
                        result.byAppName[key] = label
                    }
                }
            }
        }
        return result
    }
}
