import AppKit
import CoreGraphics
import DeskTabsCore
import Foundation
import ServiceManagement

/// User preferences for DeskTabs, persisted in UserDefaults.
@MainActor
final class Settings: ObservableObject {
    enum Modifier: String, CaseIterable, Identifiable {
        case option, control, shift, command, controlOption
        var id: String { rawValue }
        var flags: CGEventFlags {
            switch self {
            case .option: .maskAlternate
            case .control: .maskControl
            case .shift: .maskShift
            case .command: .maskCommand
            case .controlOption: [.maskControl, .maskAlternate]
            }
        }
        /// Key symbols alone, such as `⌃⌥`.
        var symbols: String { String(label.prefix { $0 != " " }) }
        var label: String {
            switch self {
            case .option: "⌥ Option"
            case .control: "⌃ Control"
            case .shift: "⇧ Shift"
            case .command: "⌘ Command"
            case .controlOption: "⌃⌥ Control-Option"
            }
        }
    }

    enum HighlightColor: String, CaseIterable, Identifiable {
        case blue, purple, pink, red, orange, yellow, green, graphite
        var id: String { rawValue }
        var nsColor: NSColor {
            switch self {
            case .blue: .systemBlue
            case .purple: .systemPurple
            case .pink: .systemPink
            case .red: .systemRed
            case .orange: .systemOrange
            case .yellow: .systemYellow
            case .green: .systemGreen
            case .graphite: .systemGray
            }
        }
    }

    struct Shortcut: Equatable {
        let keyCode: Int64
        let flags: UInt64
        let display: String
        var menuKey: String { String(display.drop { "⌃⌥⇧⌘".contains($0) }).lowercased() }
        var menuModifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: UInt(flags)) }
    }

    private let defaults = UserDefaults.standard

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "enabled") } }
    @Published var toggleShortcut: Shortcut? { didSet { save(toggleShortcut, forKey: "toggleShortcut") } }
    @Published var barPosition: TabBarPosition { didSet { defaults.set(barPosition.rawValue, forKey: "barPosition") } }
    @Published var barAutoHides: Bool { didSet { defaults.set(barAutoHides, forKey: "barAutoHides") } }
    /// Fingers for the horizontal tab-switch swipe: 4, 3, or 0 (off).
    @Published var swipeFingers: Int { didSet { defaults.set(swipeFingers, forKey: "swipeFingers") } }
    @Published var hotkeyModifier: Modifier { didSet { defaults.set(hotkeyModifier.rawValue, forKey: "hotkeyModifier") } }
    @Published var highlightColor: HighlightColor { didSet { defaults.set(highlightColor.rawValue, forKey: "highlightColor") } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                log.error("launch at login failed: \(error.localizedDescription, privacy: .public)")
            }
            objectWillChange.send()
        }
    }

    static let defaultValues: [String: Any] = [
        "enabled": true,
        "barPosition": TabBarPosition.top.rawValue,
        "barAutoHides": false,
        "swipeFingers": 4,
        "hotkeyModifier": Modifier.controlOption.rawValue,
        "highlightColor": HighlightColor.blue.rawValue,
        "haptics": true,
        "showMenuBarIcon": true,
    ]

    init() {
        defaults.register(defaults: Self.defaultValues)
        enabled = defaults.bool(forKey: "enabled")
        barPosition = TabBarPosition(rawValue: defaults.string(forKey: "barPosition") ?? "") ?? .top
        barAutoHides = defaults.bool(forKey: "barAutoHides")
        swipeFingers = defaults.integer(forKey: "swipeFingers")
        hotkeyModifier = Modifier(rawValue: defaults.string(forKey: "hotkeyModifier") ?? "") ?? .controlOption
        highlightColor = HighlightColor(rawValue: defaults.string(forKey: "highlightColor") ?? "") ?? .blue
        haptics = defaults.bool(forKey: "haptics")
        showMenuBarIcon = defaults.bool(forKey: "showMenuBarIcon")
        toggleShortcut = nil
        toggleShortcut = loadShortcut(forKey: "toggleShortcut")
    }

    var tapSettings: TapSettings {
        TapSettings(
            enabled: enabled,
            toggleShortcut: toggleShortcut.map { ($0.keyCode, $0.flags) },
            hotkeyModifier: hotkeyModifier.flags.rawValue,
            swipeFingers: swipeFingers
        )
    }

    func restoreDefaults() {
        for key in Self.defaultValues.keys { defaults.removeObject(forKey: key) }
        defaults.removeObject(forKey: "toggleShortcut")
        enabled = true
        toggleShortcut = nil
        barPosition = .top
        barAutoHides = false
        swipeFingers = 4
        hotkeyModifier = .controlOption
        highlightColor = .blue
        haptics = true
        showMenuBarIcon = true
    }

    private func save(_ shortcut: Shortcut?, forKey key: String) {
        if let s = shortcut {
            defaults.set(["keyCode": s.keyCode, "flags": s.flags, "display": s.display] as [String: Any], forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func loadShortcut(forKey key: String) -> Shortcut? {
        guard let d = defaults.dictionary(forKey: key),
              let k = (d["keyCode"] as? NSNumber)?.int64Value,
              let f = (d["flags"] as? NSNumber)?.uint64Value,
              let text = d["display"] as? String else { return nil }
        return Shortcut(keyCode: k, flags: f, display: text)
    }
}
