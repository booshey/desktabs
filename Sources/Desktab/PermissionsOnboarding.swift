import AppKit
import ApplicationServices

@MainActor
enum PermissionsOnboarding {
    static func isTrusted(prompt: Bool) -> Bool {
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    /// Polls once a second until Accessibility is granted, then calls `onTrusted` once.
    static func waitUntilTrusted(_ onTrusted: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            while !isTrusted(prompt: false) { try? await Task.sleep(for: .seconds(1)) }
            onTrusted()
        }
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
