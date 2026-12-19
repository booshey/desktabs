import Foundation

/// Pure logic for choosing the tab label shown in the DeskTabs tab bar.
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

    /// Computes the tab label for a window in the DeskTabs tab bar.
    /// `knownProfileNames` are the browser's own profile names, when it publishes them (Firefox does). A Firefox
    /// title ends in the profile name with nothing to mark it, so only a listed name is read as a profile.
    public static func tabLabel(bundleID: String?, appName: String, windowTitle: String,
                                activeTabTitle: String? = nil, axProfileLabel: String? = nil,
                                knownProfileNames: [String] = []) -> String {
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
                                               knownProfileNames: knownProfileNames) {
                return profile
            }
            if let ax = cleanedAXProfile { return ax }
            return fallback

        case .other:
            if let ax = cleanedAXProfile { return ax }
            return fallback
        }
    }

    // MARK: - Toolbar profile controls

    /// The text a toolbar control shows for the current profile, or nil when the control is not a profile
    /// control. The arguments are the control's Accessibility identifier, title, description and help text.
    public static func profileControlLabel(kind: BrowserKind, identifier: String, title: String,
                                           description: String, help: String) -> String? {
        let identifier = identifier.lowercased()
        var isProfileControl = identifier.contains("profile") || description.lowercased().contains("profile")
        var nameCandidates = [title, description]
        switch kind {
        case .chromium:
            isProfileControl = isProfileControl || identifier.contains("avatar") || mentionsProfile(help)
                || chromiumPrivateControlNames.contains(title) || chromiumPrivateControlNames.contains(description)
            nameCandidates.append(help)
        case .safari, .gecko:
            // The tooltip says what the control does ("Switch profile"), so it marks the control but never names it.
            isProfileControl = isProfileControl || mentionsProfile(help)
        case .other:
            nameCandidates.append(help)
        }
        guard isProfileControl else { return nil }
        return nameCandidates.map(clean).first { !$0.isEmpty }
    }

    private static let chromiumPrivateControlNames: Set<String> = ["Incognito", "Guest"]

    /// Whether `text` contains "profile" or "profiles" as a whole word, so "Open the profiler" does not count.
    private static func mentionsProfile(_ text: String) -> Bool {
        text.lowercased().components(separatedBy: CharacterSet.letters.inverted)
            .contains { $0 == "profile" || $0 == "profiles" }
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
                // With the tab bar hidden on a lone Start Page tab there is no tab title to compare against, and the
                // window title is "<Profile> — Start Page". English only: Safari translates "Start Page".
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

    /// Firefox joins the page title, the profile name (only when there are several profiles) and the browser name
    /// with " — ", and on macOS leaves the browser name out whenever there is a page title. Nothing marks the
    /// profile segment, so it counts as one only when the tab title shows where the page title ends or when it
    /// is one of `knownProfileNames`.
    private static func parseGeckoProfile(windowTitle: String, activeTabTitle: String?,
                                          knownProfileNames: [String]) -> String? {
        guard !windowTitle.isEmpty else { return nil }
        if let tab = activeTabTitle, normalizeForMatch(tab) == normalizeForMatch(windowTitle) { return nil }
        if isGeckoPrivateTitle(windowTitle) { return "Private" }

        var pageAndProfile = windowTitle
        var endsWithBrowserName = false
        if let browser = geckoSuffixes.first(where: { windowTitle.hasSuffix(" — \($0)") }) {
            pageAndProfile = clean(String(windowTitle.dropLast(" — \(browser)".count)))
            endsWithBrowserName = true
        }

        if let tab = activeTabTitle {
            if normalizeForMatch(pageAndProfile) == normalizeForMatch(tab) { return nil }
            let tabPrefix = "\(tab) — "
            if pageAndProfile.hasPrefix(tabPrefix),
               let profile = sanitizeProfile(String(pageAndProfile.dropFirst(tabPrefix.count))) {
                return profile
            }
        }

        // Longest first, so a profile named "Client — Acme" is not cut down to a profile named "Acme".
        let knownNames = knownProfileNames.map(clean).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        // "<Profile> — <Browser>" is a window with no page title.
        if endsWithBrowserName, knownNames.contains(pageAndProfile) { return pageAndProfile }
        return knownNames.first { pageAndProfile.hasSuffix(" — \($0)") }
    }

    private static func isGeckoPrivateTitle(_ title: String) -> Bool {
        title.contains("(Private Browsing)") || title.hasSuffix(" — Private Browsing")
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
