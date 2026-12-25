import AppKit
import DeskTabsCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var diagnostics: Diagnostics
    @ObservedObject var updater: Updater

    var body: some View {
        Form {
            Section("DeskTabs") {
                Toggle(isOn: $settings.enabled) {
                    Text("Wrap desktop windows in tabs")
                    Text("Places open windows inside a Liquid Glass parent frame with a floating browser-style tab bar. Turning off or quitting restores windows to their original frames.")
                }
                Picker("Tab bar position", selection: $settings.barPosition) {
                    Text("Top").tag(TabBarPosition.top)
                    Text("Bottom").tag(TabBarPosition.bottom)
                    Text("Left").tag(TabBarPosition.left)
                    Text("Right").tag(TabBarPosition.right)
                }
                .pickerStyle(.segmented)
                .disabled(!settings.enabled)
                Toggle(isOn: $settings.barAutoHides) {
                    Text("Automatically hide the tab bar")
                    Text("Windows use the bar's space, and make room for it when you move the pointer to its screen edge.")
                }
                .disabled(!settings.enabled)

                LabeledContent("Focus ring color") {
                    HStack(spacing: 6) {
                        ForEach(Settings.HighlightColor.allCases) { color in
                            Swatch(color: Color(nsColor: color.nsColor), selected: settings.highlightColor == color) {
                                settings.highlightColor = color
                            }
                        }
                    }
                }
            }

            Section("Navigation & Shortcuts") {
                LabeledContent("Toggle DeskTabs") {
                    ShortcutRecorder(shortcut: $settings.toggleShortcut)
                }
                Picker("Switch tabs and desktops with trackpad", selection: $settings.swipeFingers) {
                    Text("Four fingers").tag(4)
                    Text("Three fingers").tag(3)
                    Text("Off").tag(0)
                }
                .disabled(!settings.enabled)
                Picker("Shortcut keys", selection: $settings.hotkeyModifier) {
                    ForEach(Settings.Modifier.allCases) { Text($0.label).tag($0) }
                }
                .disabled(!settings.enabled)

                VStack(alignment: .leading, spacing: 6) {
                    ShortcutHint(keys: "⌃← / ⌃→", detail: "Switch to previous or next window tab (replaces desktop switch while active)")
                    ShortcutHint(keys: "⌃↑ / ⌃↓", detail: "Go to the previous or next desktop (replaces Mission Control while active)")
                    ShortcutHint(keys: "⌃⌥↑ / ↓", detail: "Take the active tab to the previous or next desktop")
                    ShortcutHint(keys: "\(settings.hotkeyModifier.symbols)← / →", detail: "Reorder active tab or move it across displays")
                    ShortcutHint(keys: "⌃1–9", detail: "Jump to tab 1–8, or 9 for the last tab (\(settings.hotkeyModifier.symbols)1–9 works too)")
                    ShortcutHint(keys: "⌃⌥\\", detail: "Toggle side-by-side split view (add ⇧ to swap panes)")
                    ShortcutHint(keys: "⌃⌥[ / ] / 0", detail: "Resize split panes or reset to 50 / 50 (or drag divider)")
                    ShortcutHint(keys: "⌃⌥T / K", detail: "Open new-tab app picker (T) or unified quick switcher (K)")
                    if settings.swipeFingers != 0 {
                        ShortcutHint(keys: "Swipe", detail: "Left or right for tabs, up or down for desktops (replaces Mission Control for that number of fingers)")
                    }
                    ShortcutHint(keys: "Mouse", detail: "Drag to reorder; middle-click to close; double-click bar to open app; ⌥-click a tab to split right; right-click to pin or split; right-click the bar's open space to move or auto-hide it")
                }
                .padding(.vertical, 2)
            }

            Section("Permissions & System") {
                LabeledContent {
                    Button { diagnostics.run() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                } label: {
                    HStack(spacing: 8) {
                        Text("Status")
                        StatusLight(status: diagnostics.overall)
                    }
                    Text(diagnostics.summary)
                }
                LabeledContent("Accessibility") {
                    HStack(spacing: 8) {
                        StatusLight(status: diagnostics.permissions)
                        if !diagnostics.accessibility {
                            Button("Open Privacy Settings…") { PermissionsOnboarding.requestAccess() }
                        }
                    }
                }
                LabeledContent("Live hover previews") {
                    HStack(spacing: 8) {
                        StatusLight(status: diagnostics.previews)
                        if !diagnostics.screenRecording {
                            Button("Enable Screen Recording…") {
                                WindowThumbnailStore.requestScreenRecordingAccess()
                                WindowThumbnailStore.openScreenRecordingSettings()
                            }
                        } else {
                            Text("Enabled").foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle("Haptic feedback", isOn: $settings.haptics)
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                Toggle(isOn: $settings.showMenuBarIcon) {
                    Text("Show in menu bar")
                    Text("Re-open DeskTabs from Finder or Spotlight anytime to access Settings.")
                }
            }

            Section("Updates") {
                Toggle(isOn: $updater.checksAutomatically) {
                    Text("Check for updates automatically")
                    Text(updater.unavailableReason ?? "Asks GitHub for a new version once a day.")
                }
                .disabled(updater.unavailableReason != nil)
                Toggle(isOn: $updater.installsAutomatically) {
                    Text("Install updates automatically")
                    Text(updater.unavailableReason != nil ? "Not available in this copy of DeskTabs."
                        : updater.checksAutomatically
                        ? "Downloads new versions in the background and installs them when you quit DeskTabs."
                        : "Turn on automatic checks to use this.")
                }
                .disabled(!updater.checksAutomatically)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { settings.restoreDefaults() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 610)
        .onAppear { diagnostics.run() }
    }
}

private struct ShortcutHint: View {
    let keys: String
    let detail: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(keys)
                .font(.callout.monospaced())
                .foregroundStyle(.primary)
                .frame(width: 92, alignment: .leading)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// Click, then press a key combination with at least one of ⌃ ⌥ ⌘; Esc cancels, Delete clears.
struct ShortcutRecorder: View {
    @Binding var shortcut: Settings.Shortcut?
    @StateObject private var recorder = Recorder()

    final class Recorder: ObservableObject {
        @Published var recording = false
        private var monitor: Any?

        func start(_ done: @escaping (Settings.Shortcut?, Bool) -> Void) {
            recording = true
            ShortcutRecording.set(true)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let mods = event.modifierFlags.intersection([.control, .option, .shift, .command])
                if event.keyCode == 53 { self?.stop(); return nil }
                if event.keyCode == 51 || event.keyCode == 117 { done(nil, true); self?.stop(); return nil }
                guard !mods.intersection([.control, .option, .command]).isEmpty else { NSSound.beep(); return nil }
                var raw: UInt64 = 0
                if mods.contains(.control) { raw |= 0x40000 }
                if mods.contains(.option) { raw |= 0x80000 }
                if mods.contains(.shift) { raw |= 0x20000 }
                if mods.contains(.command) { raw |= 0x100000 }
                let symbols = (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "")
                    + (mods.contains(.shift) ? "⇧" : "") + (mods.contains(.command) ? "⌘" : "")
                let key = (event.charactersIgnoringModifiers ?? "?").uppercased()
                done(Settings.Shortcut(keyCode: Int64(event.keyCode), flags: raw, display: symbols + key), true)
                self?.stop()
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if recording { ShortcutRecording.set(false) }
            recording = false
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if recording { ShortcutRecording.set(false) }
        }
    }

    var body: some View {
        Button(recorder.recording ? "Press a shortcut…" : shortcut?.display ?? "Record Shortcut") {
            if recorder.recording { recorder.stop() } else {
                recorder.start { new, changed in if changed { shortcut = new } }
            }
        }
        .accessibilityHint("Then press a key combination. Delete clears it.")
        .onDisappear { recorder.stop() }
    }
}

private struct StatusLight: View {
    let status: Diagnostics.Status
    var body: some View {
        Circle()
            .fill(status == .ok ? Color.green : status == .warning ? Color.yellow : Color.red)
            .frame(width: 9, height: 9)
            .accessibilityLabel(status == .ok ? "OK" : status == .warning ? "Warning" : "Problem")
    }
}

private struct Swatch: View {
    let color: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                .padding(3)
                .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.7 : 0), lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
