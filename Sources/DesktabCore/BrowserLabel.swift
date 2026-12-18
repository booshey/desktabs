import Foundation

/// Pure logic for choosing the tab label shown in the Desktab tab bar.
/// Non-browser apps display their app name; browser windows display their custom window name (when named, e.g.
/// Chrome's Window › Name Window…), else their profile label, else the browser's app name.
public enum BrowserLabel {
    public enum BrowserKind: Equatable, Sendable {
        case chromium
        case safari
        case gecko
        case other
    }

    private static let chromiumBundles: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.google.Chrome.dev",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.vivaldi.Vivaldi",
        "com.vivaldi.Vivaldi.snapshot",
        "com.operasoftware.Opera",
        "com.operasoftware.OperaGX",
        "org.chromium.Chromium",
        "im.nibor.Helium",
        "ai.perplexity.comet",
        "company.thebrowser.dia",
    ]

    private static let safariBundles: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
    ]

    private static let geckoBundles: Set<String> = [
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "app.zen-browser.zen",
        "io.gitlab.librewolf-community.librewolf",
    ]

    private static let otherBrowserBundles: Set<String> = [
        "company.thebrowser.Browser",   // Arc
        "com.kagi.kagimacOS",           // Orion
        "com.sigmaos.sigmaos.macos",    // SigmaOS
    ]

    private static let chromiumSuffixes: [String] = [
        "Google Chrome Canary",
        "Google Chrome Beta",
        "Google Chrome Dev",
        "Google Chrome",
        "Brave Browser Beta",
        "Brave Browser Nightly",
        "Brave Browser",
        "Brave",
        "Microsoft Edge Beta",
        "Microsoft Edge Dev",
        "Microsoft Edge Canary",
        "Microsoft Edge",
        "Vivaldi Snapshot",
        "Vivaldi",
        "Opera GX",
        "Opera",
        "Chromium",
        "Helium",
        "Comet",
        "Dia",
    ]

    private static let geckoSuffixes: [String] = [
        "Mozilla Firefox",
        "Firefox Developer Edition",
        "Firefox Nightly",
        "Zen Browser",
        "LibreWolf",
    ]

    private static let genericProfilePlaceholders: Set<String> = [
        "you", "profile", "profiles", "avatar", "account", "menu", "person",
    ]

    public static func browserKind(bundleID: String?) -> BrowserKind? {
        guard let bundleID else { return nil }
        if chromiumBundles.contains(bundleID) { return .chromium }
        if safariBundles.contains(bundleID) { return .safari }
        if geckoBundles.contains(bundleID) { return .gecko }
        if otherBrowserBundles.contains(bundleID) { return .other }
        return nil
    }

    public static func isBrowser(bundleID: String?) -> Bool {
        browserKind(bundleID: bundleID) != nil
    }

    /// Computes the tab label for a window in the Desktab tab bar.
    public static func tabLabel(bundleID: String?, appName: String, windowTitle: String,
                                activeTabTitle: String? = nil, axProfileLabel: String? = nil,
                                siblingWindowTitles: [String] = []) -> String {
        let fallback = clean(appName).isEmpty ? clean(windowTitle) : clean(appName)
        guard let kind = browserKind(bundleID: bundleID) else { return fallback }

        let cleanedTitle = clean(windowTitle)
        let cleanedTab = activeTabTitle.map(clean).flatMap { $0.isEmpty ? nil : $0 }
        let cleanedAXProfile = sanitizeProfile(axProfileLabel)

        switch kind {
        case .chromium:
            let parsed = parseChromiumTitle(cleanedTitle, activeTabTitle: cleanedTab)
            if let head = parsed.head, let tab = cleanedTab, !matchesTabTitle(head: head, tabTitle: tab) {
                return head   // Custom browser window name (e.g. Chrome Window › Name Window…)
            }
            if let profile = sanitizeProfile(parsed.profile) { return profile }
            if let ax = cleanedAXProfile { return ax }
            return fallback

        case .safari:
            if let prefix = safariPrefix(windowTitle: cleanedTitle, activeTabTitle: cleanedTab) {
                return prefix
            }
            if cleanedTitle == "Private Browsing" { return "Private Browsing" }
            if let ax = cleanedAXProfile { return ax }
            return fallback

        case .gecko:
            if let profile = parseGeckoProfile(windowTitle: cleanedTitle, activeTabTitle: cleanedTab,
                                               siblingWindowTitles: siblingWindowTitles) {
                return profile
            }
            if let ax = cleanedAXProfile { return ax }
            return fallback

        case .other:
            if let ax = cleanedAXProfile { return ax }
            return fallback
        }
    }

    // MARK: - Chromium title parsing

    private struct ChromiumParsed {
        let head: String?
        let profile: String?
    }

    private static func parseChromiumTitle(_ title: String, activeTabTitle: String?) -> ChromiumParsed {
        guard !title.isEmpty else { return ChromiumParsed(head: nil, profile: nil) }
        var working = title
        var privateLabel: String?

        for (tag, label) in [(" (Incognito)", "Incognito"), (" (InPrivate)", "InPrivate"), (" (Private)", "Private"),
                             (" (Guest)", "Guest")] {
            if working.hasSuffix(tag) {
                working = String(working.dropLast(tag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                privateLabel = label
                break
            }
        }

        // Case 1: "<Head> - <Browser> - <Profile>"
        for browser in chromiumSuffixes {
            let marker = " - \(browser) - "
            if let range = working.range(of: marker, options: .backwards) {
                let head = clean(String(working[..<range.lowerBound]))
                let profile = clean(String(working[range.upperBound...]))
                return ChromiumParsed(head: head.isEmpty ? nil : head,
                                      profile: profile.isEmpty ? privateLabel : profile)
            }
        }

        // Case 2: "<Head> - <Browser>" or "<ActiveTab> - <Profile> - <Browser>"
        for browser in chromiumSuffixes {
            let suffix = " - \(browser)"
            if working.hasSuffix(suffix) {
                let beforeBrowser = clean(String(working.dropLast(suffix.count)))
                if let tab = activeTabTitle, !tab.isEmpty,
                   normalizeForMatch(beforeBrowser) != normalizeForMatch(tab),
                   let dash = beforeBrowser.range(of: " - ", options: .backwards) {
                    let head = clean(String(beforeBrowser[..<dash.lowerBound]))
                    let tail = clean(String(beforeBrowser[dash.upperBound...]))
                    if matchesTabTitle(head: head, tabTitle: tab), !tail.isEmpty {
                        return ChromiumParsed(head: head, profile: privateLabel ?? tail)
                    }
                }
                return ChromiumParsed(head: beforeBrowser.isEmpty ? nil : beforeBrowser, profile: privateLabel)
            }
        }

        return ChromiumParsed(head: working.isEmpty ? nil : working, profile: privateLabel)
    }

    private static func matchesTabTitle(head: String, tabTitle: String) -> Bool {
        let a = normalizeForMatch(head)
        let b = normalizeForMatch(tabTitle)
        guard !a.isEmpty, !b.isEmpty else { return true }
        if a == b { return true }
        if b.hasPrefix(a) || a.hasPrefix(b) { return true }
        return false
    }

    private static func normalizeForMatch(_ s: String) -> String {
        let trimmed = clean(s).trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        return trimmed.lowercased()
    }

    // MARK: - Safari title parsing

    private static func safariPrefix(windowTitle: String, activeTabTitle: String?) -> String? {
        guard !windowTitle.isEmpty else { return nil }
        for sep in [" — ", " - "] {
            if windowTitle.hasPrefix("Private Browsing\(sep)") {
                return "Private Browsing"
            }
            if let tab = activeTabTitle, !tab.isEmpty {
                let suffix = "\(sep)\(tab)"
                if windowTitle.count > suffix.count, windowTitle.hasSuffix(suffix) {
                    let prefix = clean(String(windowTitle.dropLast(suffix.count)))
                    if !prefix.isEmpty { return prefix }
                }
                if let range = windowTitle.range(of: sep) {
                    let prefix = clean(String(windowTitle[..<range.lowerBound]))
                    let rest = clean(String(windowTitle[range.upperBound...]))
                    if !prefix.isEmpty, !rest.isEmpty, matchesTabTitle(head: rest, tabTitle: tab),
                       !matchesTabTitle(head: windowTitle, tabTitle: tab) {
                        return prefix
                    }
                }
            } else {
                // When Safari's tab bar is hidden on a single Start Page tab, the title is "<Profile> — Start Page".
                let startPageSuffix = "\(sep)Start Page"
                if windowTitle.count > startPageSuffix.count, windowTitle.hasSuffix(startPageSuffix) {
                    let prefix = clean(String(windowTitle.dropLast(startPageSuffix.count)))
                    if !prefix.isEmpty { return prefix }
                }
            }
        }
        return nil
    }

    // MARK: - Firefox / Gecko title parsing

    private static func parseGeckoProfile(windowTitle: String, activeTabTitle: String?,
                                          siblingWindowTitles: [String]) -> String? {
        guard !windowTitle.isEmpty else { return nil }
        if isGeckoPrivateTitle(windowTitle) { return "Private" }

        // Case 1: "<TabTitle> — <Profile> — <Browser>" or "<TabTitle> — <Browser>"
        for suffix in geckoSuffixes {
            let marker = " — \(suffix)"
            guard windowTitle.hasSuffix(marker) else { continue }
            let beforeBrowser = clean(String(windowTitle.dropLast(marker.count)))
            if let tab = activeTabTitle, !tab.isEmpty {
                if normalizeForMatch(beforeBrowser) == normalizeForMatch(tab) { return nil }
                let tabPrefix = "\(tab) — "
                if beforeBrowser.hasPrefix(tabPrefix) {
                    let profile = clean(String(beforeBrowser.dropFirst(tabPrefix.count)))
                    if let valid = sanitizeProfile(profile) { return valid }
                }
                if let dash = beforeBrowser.range(of: " — ", options: .backwards) {
                    let head = clean(String(beforeBrowser[..<dash.lowerBound]))
                    let tail = clean(String(beforeBrowser[dash.upperBound...]))
                    if matchesTabTitle(head: head, tabTitle: tab), let valid = sanitizeProfile(tail) {
                        return valid
                    }
                }
                return nil
            }
            if let dash = beforeBrowser.range(of: " — ", options: .backwards) {
                let tail = clean(String(beforeBrowser[dash.upperBound...]))
                if let valid = sanitizeProfile(tail), !isGeckoSuffix(valid) {
                    return valid
                }
            }
            return nil
        }

        // Case 2: macOS Firefox 138+ Profiles omit the browser name: "<TabTitle> — <Profile>"
        guard let dash = windowTitle.range(of: " — ", options: .backwards) else { return nil }
        let head = clean(String(windowTitle[..<dash.lowerBound]))
        let tail = clean(String(windowTitle[dash.upperBound...]))
        guard !head.isEmpty, let valid = sanitizeProfile(tail), !isGeckoSuffix(valid) else { return nil }

        if let tab = activeTabTitle, !tab.isEmpty {
            if normalizeForMatch(windowTitle) == normalizeForMatch(tab) { return nil }
            return matchesTabTitle(head: head, tabTitle: tab) ? valid : nil
        }

        // All windows in a Firefox process share one profile. If sibling windows exist and don't
        // also carry this trailing " — <Profile>" suffix, the em-dash belongs to the page title.
        let comparableSiblings = siblingWindowTitles.map(clean).filter { !$0.isEmpty && !isGeckoPrivateTitle($0) }
        if !comparableSiblings.isEmpty {
            let expectedSuffix = " — \(tail)"
            guard comparableSiblings.allSatisfy({ $0.hasSuffix(expectedSuffix) || $0 == tail }) else {
                return nil
            }
        }
        return valid
    }

    private static func isGeckoPrivateTitle(_ title: String) -> Bool {
        title == "Private Browsing"
            || title.contains("(Private Browsing)")
            || title.hasSuffix(" — Private Browsing")
    }

    private static func isGeckoSuffix(_ value: String) -> Bool {
        geckoSuffixes.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }

    // MARK: - Helpers

    private static func sanitizeProfile(_ value: String?) -> String? {
        guard let value else { return nil }
        var s = clean(value)
        for prefix in ["Profile: ", "Profile — ", "Profile - ", "Current profile: "] {
            if s.lowercased().hasPrefix(prefix.lowercased()) {
                s = clean(String(s.dropFirst(prefix.count)))
            }
        }
        s = unwrapParenthesizedProfile(s)
        guard !s.isEmpty, !genericProfilePlaceholders.contains(s.lowercased()) else { return nil }
        return s
    }

    /// Unwraps Chromium's `"Name (Profile)"` format (account name + local profile name in parentheses)
    /// to just `"Profile"`. If the parenthetical is a generic placeholder (e.g. `"Work (Profile)"`),
    /// strips the parenthetical and keeps `"Work"` instead.
    private static func unwrapParenthesizedProfile(_ s: String) -> String {
        guard s.hasSuffix(")") else { return s }
        let closeIdx = s.index(before: s.endIndex)
        var depth = 0
        var openIdx: String.Index?
        var idx = closeIdx
        while true {
            let ch = s[idx]
            if ch == ")" {
                depth += 1
            } else if ch == "(" {
                depth -= 1
                if depth == 0 {
                    openIdx = idx
                    break
                }
            }
            if idx == s.startIndex { break }
            idx = s.index(before: idx)
        }
        guard let openIdx, openIdx > s.startIndex else { return s }
        let beforeOpen = s.index(before: openIdx)
        guard s[beforeOpen] == " " else { return s }

        let outer = clean(String(s[..<beforeOpen]))
        let inner = clean(String(s[s.index(after: openIdx)..<closeIdx]))
        guard !outer.isEmpty, !inner.isEmpty else { return s }

        if genericProfilePlaceholders.contains(inner.lowercased()) {
            return outer
        }
        return inner
    }

    private static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
