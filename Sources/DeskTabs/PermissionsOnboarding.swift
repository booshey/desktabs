import AppKit
import ApplicationServices
import SwiftUI

@MainActor
enum PermissionsOnboarding {
    private static let completedKey = "hasCompletedPermissionsOnboarding"

    static var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: completedKey) }
        set { UserDefaults.standard.set(newValue, forKey: completedKey) }
    }

    static var shouldShowOnLaunch: Bool {
        if !isTrusted(prompt: false) { return true }
        if !hasCompletedOnboarding && !WindowThumbnailStore.hasScreenRecordingAccess { return true }
        return false
    }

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

    static func relaunchApp() {
        let bundlePath = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.4; open -n \"$1\"", "_", bundlePath]
        try? process.run()
        NSApp.terminate(nil)
    }
}

@MainActor
final class PermissionsOnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let diagnostics: Diagnostics
    private let onComplete: @MainActor () -> Void

    init(diagnostics: Diagnostics, onComplete: @escaping @MainActor () -> Void) {
        self.diagnostics = diagnostics
        self.onComplete = onComplete
    }

    func show() {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = PermissionsOnboardingView(
            diagnostics: diagnostics,
            onContinue: { [weak self] in
                PermissionsOnboarding.hasCompletedOnboarding = true
                self?.window?.close()
                self?.onComplete()
            }
        )
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.title = "DeskTabs Setup"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.delegate = self
        window.center()
        self.window = window

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if PermissionsOnboarding.isTrusted(prompt: false) {
            PermissionsOnboarding.hasCompletedOnboarding = true
            onComplete()
        }
    }
}

private final class OnboardingState: ObservableObject {
    @Published var requestedScreenRecording = false
}

private struct PermissionsOnboardingView: View {
    @ObservedObject var diagnostics: Diagnostics
    let onContinue: () -> Void

    @StateObject private var state = OnboardingState()

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 60, height: 60)

                Text("Welcome to DeskTabs")
                    .font(.title2.weight(.semibold))

                Text("Grant these macOS permissions so DeskTabs can manage your windows and show live hover previews.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)

            VStack(spacing: 12) {
                PermissionRow(
                    icon: "accessibility",
                    title: "Accessibility",
                    badge: "Required",
                    badgeTint: .accentColor,
                    detail: "Wrap, arrange, and switch windows, and handle DeskTabs keyboard & trackpad shortcuts.",
                    granted: diagnostics.accessibility,
                    actionTitle: "Grant Access…"
                ) {
                    _ = PermissionsOnboarding.isTrusted(prompt: true)
                    PermissionsOnboarding.openSettings()
                }

                PermissionRow(
                    icon: "rectangle.dashed.badge.record",
                    title: "Screen Recording",
                    badge: "Optional",
                    badgeTint: .secondary,
                    detail: "Used solely on demand to render live window preview cards when hovering over tabs.",
                    granted: diagnostics.screenRecording,
                    actionTitle: "Enable…"
                ) {
                    state.requestedScreenRecording = true
                    WindowThumbnailStore.requestScreenRecordingAccess()
                    WindowThumbnailStore.openScreenRecordingSettings()
                }
            }

            if !diagnostics.screenRecording && state.requestedScreenRecording {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle")
                        .foregroundStyle(.secondary)
                    Text("macOS may require relaunching DeskTabs after enabling Screen Recording.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Relaunch") {
                        PermissionsOnboarding.hasCompletedOnboarding = true
                        PermissionsOnboarding.relaunchApp()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            }

            Divider()

            HStack {
                if !diagnostics.accessibility {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for Accessibility…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if diagnostics.screenRecording {
                    Label("All permissions granted", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                } else {
                    Text("You can enable Screen Recording anytime in Settings.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button(diagnostics.screenRecording ? "Done" : "Continue") {
                    onContinue()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!diagnostics.accessibility)
            }
        }
        .padding(24)
        .frame(width: 480)
        .task {
            diagnostics.run()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(750))
                diagnostics.run()
            }
        }
    }
}

private struct PermissionRow: View {
    let icon: String
    let title: String
    let badge: String
    let badgeTint: Color
    let detail: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(granted ? Color.green : Color.accentColor)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((granted ? Color.green : Color.accentColor).opacity(0.12))
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)
                    Text(badge)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(badgeTint.opacity(0.12))
                        )
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.regular)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
        )
    }
}
