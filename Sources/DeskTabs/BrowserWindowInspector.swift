import ApplicationServices
import DeskTabsCore
import Foundation

/// Bounded Accessibility inspector for browser chrome: reads the active tab's title (to distinguish custom
/// Chrome window names and Safari profile prefixes) and any toolbar profile button label. It reads a web area's
/// own title when Safari hides its tab bar, and never descends into web page content.
@MainActor
enum BrowserWindowInspector {
    struct Info {
        let activeTabTitle: String?
        let axProfileLabel: String?
    }

    /// How much of a window's chrome one walk may read. Every element costs a round trip to the browser.
    private struct WalkBudget {
        let maxDepth: Int
        let maxVisited: Int
    }

    /// Chromium nests its tab strip and profile button seven levels down, behind some fifty other elements.
    private static let chromiumBudget = WalkBudget(maxDepth: 10, maxVisited: 160)
    private static let defaultBudget = WalkBudget(maxDepth: 5, maxVisited: 80)
    /// Safari's web area sits a few groups below the window; the search reads nothing else on the way.
    private static let webAreaSearchBudget = WalkBudget(maxDepth: 6, maxVisited: 30)

    private static let webAreaRole = "AXWebArea"
    private static let tabButtonSubrole = "AXTabButton"

    private static let skippedRoles: Set<String> = [
        webAreaRole, kAXScrollAreaRole, kAXTextAreaRole, kAXTableRole, kAXOutlineRole, kAXListRole,
        kAXMenuBarRole, kAXMenuRole, kAXSheetRole,
    ]
    private static let profileControlRoles: Set<String> = [kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole]
    private static let webAreaAncestorRoles: Set<String> = [
        kAXSplitGroupRole, kAXTabGroupRole, kAXGroupRole, kAXScrollAreaRole,
    ]

    /// Inspects a browser `window` and resolves the tab label to show in the DeskTabs tab bar.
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
            axProfileLabel: info.axProfileLabel,
            knownProfileNames: FirefoxProfileNames.names(forBundleID: bundleID)
        )
    }

    static func inspect(_ window: AXUIElement, kind: BrowserLabel.BrowserKind) -> Info {
        var walk = Walk(kind: kind, budget: kind == .chromium ? chromiumBudget : defaultBudget)
        visit(window, depth: 0, walk: &walk)
        if kind == .safari, walk.activeTab == nil {
            walk.activeTab = readSafariWebAreaTitle(in: window)
        }
        return Info(activeTabTitle: walk.activeTab, axProfileLabel: walk.profileLabel)
    }

    /// What one walk of a window's chrome has found so far, and how much of its budget it has used.
    private struct Walk {
        let kind: BrowserLabel.BrowserKind
        let budget: WalkBudget
        var visited = 0
        var activeTab: String?
        var profileLabel: String?

        var isFinished: Bool {
            visited >= budget.maxVisited || (activeTab != nil && profileLabel != nil)
        }
    }

    private static func visit(_ element: AXUIElement, depth: Int, walk: inout Walk) {
        guard depth <= walk.budget.maxDepth, !walk.isFinished else { return }
        walk.visited += 1

        let role = AX.role(element) ?? ""
        if depth > 0, skippedRoles.contains(role) { return }

        if role == kAXTabGroupRole {
            if walk.activeTab == nil {
                walk.activeTab = readSelectedTabTitle(in: element)
            }
            return
        }

        // Safari places tabs as AXRadioButton (subrole AXTabButton) inside AXToolbar -> AXOpaqueProviderGroup,
        // outside its AXTabGroup (which wraps BrowserView).
        if role == kAXRadioButtonRole, isTabButton(element) {
            if walk.activeTab == nil, isSelectedTab(element) {
                walk.activeTab = readTabTitle(from: element)
            }
            return
        }

        if walk.profileLabel == nil, profileControlRoles.contains(role) {
            walk.profileLabel = readProfileLabel(from: element, kind: walk.kind)
            return
        }

        let children: [AXUIElement] = AX.value(element, kAXChildrenAttribute) ?? []
        for child in children {
            guard !walk.isFinished else { break }
            visit(child, depth: depth + 1, walk: &walk)
        }
    }

    private static func readSelectedTabTitle(in tabGroup: AXUIElement) -> String? {
        let tabs: [AXUIElement] = AX.value(tabGroup, kAXTabsAttribute)
            ?? (AX.value(tabGroup, kAXChildrenAttribute) as [AXUIElement]? ?? []).filter {
                AX.role($0) == kAXRadioButtonRole || isTabButton($0)
            }
        for tab in tabs where isSelectedTab(tab) {
            if let title = readTabTitle(from: tab) { return title }
        }
        return nil
    }

    private static func isTabButton(_ element: AXUIElement) -> Bool {
        (AX.value(element, kAXSubroleAttribute) as String?) == tabButtonSubrole
    }

    private static func isSelectedTab(_ tab: AXUIElement) -> Bool {
        let valueSelected = (AX.value(tab, kAXValueAttribute) as NSNumber?)?.intValue == 1
        let attrSelected = (AX.value(tab, kAXSelectedAttribute) as Bool?) == true
        return valueSelected || attrSelected
    }

    private static func readTabTitle(from tab: AXUIElement) -> String? {
        AX.nonBlankString(tab, kAXTitleAttribute) ?? AX.nonBlankString(tab, kAXDescriptionAttribute)
    }

    /// Fallback for Safari when the tab bar is hidden (single tab in Separate tab bar mode):
    /// reads only `AXTitle` from the `AXWebArea` under `AXSplitGroup -> AXTabGroup -> ... -> AXScrollArea`,
    /// never descending into web page content.
    private static func readSafariWebAreaTitle(in window: AXUIElement) -> String? {
        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var visited = 0
        while !queue.isEmpty, visited < webAreaSearchBudget.maxVisited {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let role = AX.role(element) ?? ""
            if role == webAreaRole {
                return AX.nonBlankString(element, kAXTitleAttribute)
            }
            guard depth < webAreaSearchBudget.maxDepth else { continue }
            if depth > 0, !webAreaAncestorRoles.contains(role) { continue }
            let children: [AXUIElement] = AX.value(element, kAXChildrenAttribute) ?? []
            for child in children {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    private static func readProfileLabel(from button: AXUIElement, kind: BrowserLabel.BrowserKind) -> String? {
        BrowserLabel.profileControlLabel(
            kind: kind,
            identifier: AX.value(button, kAXIdentifierAttribute) ?? "",
            title: AX.value(button, kAXTitleAttribute) ?? "",
            description: AX.value(button, kAXDescriptionAttribute) ?? "",
            help: AX.value(button, kAXHelpAttribute) ?? ""
        )
    }
}
