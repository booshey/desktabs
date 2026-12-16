import ApplicationServices
import DesktabCore
import Foundation

/// Shallow, bounded Accessibility inspector for browser chrome: reads the active tab's title (to distinguish
/// custom Chrome window names and Safari profile prefixes) and any toolbar profile button label without ever
/// descending into web page content.
@MainActor
enum BrowserWindowInspector {
    struct Info {
        let activeTabTitle: String?
        let axProfileLabel: String?
    }

    private static let skippedRoles: Set<String> = [
        "AXWebArea", kAXScrollAreaRole, kAXTextAreaRole, kAXTableRole, kAXOutlineRole, kAXListRole,
        kAXMenuBarRole, kAXMenuRole, kAXSheetRole,
    ]

    /// Inspects a browser `window` and resolves the tab label to show in the Desktab tab bar.
    static func tabLabel(for window: AXUIElement, bundleID: String?, appName: String, windowTitle: String) -> String {
        guard let kind = BrowserLabel.browserKind(bundleID: bundleID) else {
            return appName.isEmpty ? windowTitle : appName
        }
        let info = inspect(window, kind: kind)
        return BrowserLabel.tabLabel(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle,
            activeTabTitle: info.activeTabTitle,
            axProfileLabel: info.axProfileLabel
        )
    }

    static func inspect(_ window: AXUIElement, kind: BrowserLabel.BrowserKind) -> Info {
        var visited = 0
        var activeTab: String?
        var profileLabel: String?
        walk(window, depth: 0, kind: kind, visited: &visited, activeTab: &activeTab, profileLabel: &profileLabel)
        return Info(activeTabTitle: activeTab, axProfileLabel: profileLabel)
    }

    private static func walk(_ element: AXUIElement, depth: Int, kind: BrowserLabel.BrowserKind,
                             visited: inout Int, activeTab: inout String?, profileLabel: inout String?) {
        guard depth <= 5, visited < 80, activeTab == nil || profileLabel == nil else { return }
        visited += 1

        let role = AX.role(element) ?? ""
        if depth > 0, skippedRoles.contains(role) { return }

        if role == kAXTabGroupRole {
            if activeTab == nil {
                activeTab = readSelectedTabTitle(in: element)
            }
            return
        }

        if profileLabel == nil, (role == kAXButtonRole || role == kAXPopUpButtonRole || role == kAXMenuButtonRole) {
            profileLabel = readProfileLabel(from: element, kind: kind)
            return
        }

        let children: [AXUIElement] = AX.value(element, kAXChildrenAttribute) ?? []
        for child in children {
            guard visited < 80, activeTab == nil || profileLabel == nil else { break }
            walk(child, depth: depth + 1, kind: kind, visited: &visited, activeTab: &activeTab, profileLabel: &profileLabel)
        }
    }

    private static func readSelectedTabTitle(in tabGroup: AXUIElement) -> String? {
        let tabs: [AXUIElement] = AX.value(tabGroup, kAXTabsAttribute)
            ?? (AX.value(tabGroup, kAXChildrenAttribute) as [AXUIElement]? ?? []).filter {
                let r = AX.role($0)
                let sr: String? = AX.value($0, kAXSubroleAttribute)
                return r == kAXRadioButtonRole || sr == "AXTabButton"
            }
        for tab in tabs {
            let valueSelected = (AX.value(tab, kAXValueAttribute) as NSNumber?)?.intValue == 1
            let attrSelected = (AX.value(tab, kAXSelectedAttribute) as Bool?) == true
            guard valueSelected || attrSelected else { continue }
            if let title: String = AX.value(tab, kAXTitleAttribute), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            if let desc: String = AX.value(tab, kAXDescriptionAttribute), !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return desc
            }
        }
        return nil
    }

    private static func readProfileLabel(from button: AXUIElement, kind: BrowserLabel.BrowserKind) -> String? {
        let identifier: String = AX.value(button, kAXIdentifierAttribute) ?? ""
        let title: String = AX.value(button, kAXTitleAttribute) ?? ""
        let desc: String = AX.value(button, kAXDescriptionAttribute) ?? ""
        let help: String = AX.value(button, kAXHelpAttribute) ?? ""

        let idLower = identifier.lowercased()
        let descLower = desc.lowercased()
        let helpLower = help.lowercased()

        let isProfileControl: Bool
        switch kind {
        case .chromium:
            isProfileControl = idLower.contains("avatar")
                || idLower.contains("profile")
                || descLower.contains("profile")
                || helpLower.contains("profile")
                || title == "Incognito" || title == "Guest"
                || desc == "Incognito" || desc == "Guest"
        case .safari:
            isProfileControl = idLower.contains("profile") || descLower.contains("profile")
        case .gecko, .other:
            isProfileControl = idLower.contains("profile") || descLower.contains("profile")
        }
        guard isProfileControl else { return nil }

        for candidate in [title, desc, help] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}
