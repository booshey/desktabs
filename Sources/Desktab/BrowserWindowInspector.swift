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
        let siblings = kind == .gecko ? siblingWindowTitles(for: window) : []
        return BrowserLabel.tabLabel(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle,
            activeTabTitle: info.activeTabTitle,
            axProfileLabel: info.axProfileLabel,
            siblingWindowTitles: siblings
        )
    }

    static func inspect(_ window: AXUIElement, kind: BrowserLabel.BrowserKind) -> Info {
        var visited = 0
        var activeTab: String?
        var profileLabel: String?
        walk(window, depth: 0, kind: kind, visited: &visited, activeTab: &activeTab, profileLabel: &profileLabel)
        if kind == .safari, activeTab == nil {
            activeTab = readSafariWebAreaTitle(in: window)
        }
        return Info(activeTabTitle: activeTab, axProfileLabel: profileLabel)
    }

    private static func walk(_ element: AXUIElement, depth: Int, kind: BrowserLabel.BrowserKind,
                             visited: inout Int, activeTab: inout String?, profileLabel: inout String?) {
        guard depth <= 10, visited < 160, activeTab == nil || profileLabel == nil else { return }
        visited += 1

        let role = AX.role(element) ?? ""
        if depth > 0, skippedRoles.contains(role) { return }

        if role == kAXTabGroupRole {
            if activeTab == nil {
                activeTab = readSelectedTabTitle(in: element)
            }
            return
        }

        // Safari places tabs as AXRadioButton (subrole AXTabButton) inside AXToolbar -> AXOpaqueProviderGroup,
        // outside its AXTabGroup (which wraps BrowserView).
        if role == kAXRadioButtonRole, (AX.value(element, kAXSubroleAttribute) as String?) == "AXTabButton" {
            if activeTab == nil, isSelectedTab(element) {
                activeTab = readTabTitle(from: element)
            }
            return
        }

        if profileLabel == nil, (role == kAXButtonRole || role == kAXPopUpButtonRole || role == kAXMenuButtonRole) {
            profileLabel = readProfileLabel(from: element, kind: kind)
            return
        }

        let children: [AXUIElement] = AX.value(element, kAXChildrenAttribute) ?? []
        for child in children {
            guard visited < 160, activeTab == nil || profileLabel == nil else { break }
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
        for tab in tabs where isSelectedTab(tab) {
            if let title = readTabTitle(from: tab) { return title }
        }
        return nil
    }

    private static func isSelectedTab(_ tab: AXUIElement) -> Bool {
        let valueSelected = (AX.value(tab, kAXValueAttribute) as NSNumber?)?.intValue == 1
        let attrSelected = (AX.value(tab, kAXSelectedAttribute) as Bool?) == true
        return valueSelected || attrSelected
    }

    private static func readTabTitle(from tab: AXUIElement) -> String? {
        if let title: String = AX.value(tab, kAXTitleAttribute), !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        if let desc: String = AX.value(tab, kAXDescriptionAttribute), !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return desc
        }
        return nil
    }

    /// Fallback for Safari when the tab bar is hidden (single tab in Separate tab bar mode):
    /// reads only `AXTitle` from the `AXWebArea` under `AXSplitGroup -> AXTabGroup -> ... -> AXScrollArea`,
    /// never descending into web page content.
    private static func readSafariWebAreaTitle(in window: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 30 {
            let (el, depth) = queue.removeFirst()
            visited += 1
            let role = AX.role(el) ?? ""
            if role == "AXWebArea" {
                if let title: String = AX.value(el, kAXTitleAttribute),
                   !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return title
                }
                return nil
            }
            guard depth < 6 else { continue }
            if depth > 0, role != kAXSplitGroupRole, role != kAXTabGroupRole,
               role != kAXGroupRole, role != kAXScrollAreaRole {
                continue
            }
            let children: [AXUIElement] = AX.value(el, kAXChildrenAttribute) ?? []
            for child in children {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    private static func siblingWindowTitles(for window: AXUIElement) -> [String] {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid != 0 else { return [] }
        let app = AXUIElementCreateApplication(pid)
        let windows: [AXUIElement] = AX.value(app, kAXWindowsAttribute) ?? []
        var titles: [String] = []
        for other in windows {
            if CFEqual(other, window) { continue }
            let subrole: String? = AX.value(other, kAXSubroleAttribute)
            guard subrole == nil || subrole == kAXStandardWindowSubrole else { continue }
            if let title: String = AX.value(other, kAXTitleAttribute),
               !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                titles.append(title)
            }
        }
        return titles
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
            isProfileControl = idLower.contains("profile")
                || descLower.contains("profile")
                || helpLower.contains("profile")
        case .gecko, .other:
            isProfileControl = idLower.contains("profile")
                || descLower.contains("profile")
                || helpLower.contains("profile")
        }
        guard isProfileControl else { return nil }

        for candidate in [title, desc, help] {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}
