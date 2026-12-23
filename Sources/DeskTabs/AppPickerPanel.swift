import AppKit
import DeskTabsCore
import QuartzCore

/// One installed macOS application that can be launched from the DeskTabs app picker or quick switcher.
struct LaunchableApp {
    let url: URL
    let name: String
    let bundleID: String?
    let icon: NSImage
    let isRunning: Bool

    var recentKey: String { (bundleID ?? url.path).lowercased() }
}

/// How an app picked from the launcher should be opened.
enum AppLaunchMode {
    case open
    case newWindow
    /// `newWindow` skips a window the app already has in this tab strip.
    case splitRight(leftID: UInt32?, newWindow: Bool)
}

/// Presentation mode for `AppPickerPanel`.
enum AppPickerMode {
    case newTab
    case splitLaunch(leftID: UInt32)
    case quickSwitcher(tabs: [SwitcherTab])
}

/// An open window in the quick switcher, which lists every display's tabs.
struct SwitcherTab {
    let item: TabBarItemState
    let displayID: UInt32
    /// Set when the window is on a desktop that isn't showing.
    let desktopName: String?

    var isActive: Bool { item.isActive && desktopName == nil }

    /// The app, unless the title already names it, and the desktop to switch to.
    var detail: String {
        let app = item.appName == item.displayTitle ? "" : item.appName
        return [app, desktopName ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Where the picker appears. Rects are in AX coordinates.
enum AppPickerPlacement {
    case besideBar(CGRect)
    case overPane(CGRect)
    case centered
}

/// Discovers and caches installed macOS applications and tracks recently launched apps.
@MainActor
final class AppCatalog {
    private static let recentsDefaultsKey = "recentLaunchedApps"

    private struct DiscoveredApp: Sendable {
        let url: URL
        let name: String
        let bundleID: String?
    }

    private var cached: [DiscoveredApp] = []
    private var isScanning = false
    private var pendingCallbacks: [([LaunchableApp]) -> Void] = []

    var recentKeys: [String] {
        UserDefaults.standard.stringArray(forKey: Self.recentsDefaultsKey) ?? []
    }

    func recordLaunch(of app: LaunchableApp) {
        let updated = RecentAppsOrder.record(app.recentKey, in: recentKeys)
        UserDefaults.standard.set(updated, forKey: Self.recentsDefaultsKey)
    }

    /// Immediately returns cached apps (if available) with live running status, and triggers a background refresh.
    func loadApps(onUpdate: @escaping ([LaunchableApp]) -> Void) {
        if !cached.isEmpty {
            onUpdate(hydrate(cached))
        }
        pendingCallbacks.append(onUpdate)
        guard !isScanning else { return }
        isScanning = true

        let selfBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let selfBundlePath = Bundle.main.bundleURL.standardizedFileURL.path
        DispatchQueue.global(qos: .userInitiated).async {
            let discovered = Self.scanApplications(excludingBundleID: selfBundleID, excludingPath: selfBundlePath)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.cached = discovered
                    self.isScanning = false
                    let hydrated = self.hydrate(discovered)
                    let callbacks = self.pendingCallbacks
                    self.pendingCallbacks.removeAll()
                    for callback in callbacks {
                        callback(hydrated)
                    }
                }
            }
        }
    }

    private func hydrate(_ entries: [DiscoveredApp]) -> [LaunchableApp] {
        let runningBundleIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated && $0.activationPolicy == .regular }
                .compactMap { $0.bundleIdentifier?.lowercased() }
        )
        let workspace = NSWorkspace.shared
        return entries.map { entry in
            let icon = workspace.icon(forFile: entry.url.path)
            icon.size = NSSize(width: 24, height: 24)
            let running = entry.bundleID.map { runningBundleIDs.contains($0.lowercased()) } ?? false
            return LaunchableApp(
                url: entry.url,
                name: entry.name,
                bundleID: entry.bundleID,
                icon: icon,
                isRunning: running
            )
        }
    }

    private nonisolated static func scanApplications(excludingBundleID: String?, excludingPath: String) -> [DiscoveredApp] {
        let fm = FileManager.default
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            homeApps,
        ]

        var seenKeys: Set<String> = []
        var results: [DiscoveredApp] = []

        func consider(appURL: URL) {
            let standardized = appURL.standardizedFileURL
            if standardized.path == excludingPath { return }

            let bundle = Bundle(url: standardized)
            let info = bundle?.infoDictionary
            if let isAgent = info?["LSUIElement"] as? Bool, isAgent { return }
            if let isAgentStr = info?["LSUIElement"] as? String, isAgentStr == "1" || isAgentStr.lowercased() == "true" { return }
            if let isBG = info?["LSBackgroundOnly"] as? Bool, isBG { return }
            if let isBGStr = info?["LSBackgroundOnly"] as? String, isBGStr == "1" || isBGStr.lowercased() == "true" { return }

            let bundleID = bundle?.bundleIdentifier
            if let bundleID, let excludingBundleID, bundleID.lowercased() == excludingBundleID { return }

            let dedupeKey = bundleID?.lowercased() ?? standardized.path.lowercased()
            guard seenKeys.insert(dedupeKey).inserted else { return }

            var displayName = fm.displayName(atPath: standardized.path)
            if displayName.hasSuffix(".app") {
                displayName.removeLast(4)
            }
            if displayName.isEmpty {
                displayName = standardized.deletingPathExtension().lastPathComponent
            }
            results.append(DiscoveredApp(url: standardized, name: displayName, bundleID: bundleID))
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        for root in roots {
            guard let topLevel = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                continue
            }
            for item in topLevel {
                if item.pathExtension.lowercased() == "app" {
                    consider(appURL: item)
                } else if let values = try? item.resourceValues(forKeys: Set(keys)),
                          values.isDirectory == true,
                          values.isPackage != true,
                          let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
                    for subItem in subItems where subItem.pathExtension.lowercased() == "app" {
                        consider(appURL: subItem)
                    }
                }
            }
        }

        // Include Finder so users can open a new Finder window from the tab bar.
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
        if fm.fileExists(atPath: finderURL.path) {
            consider(appURL: finderURL)
        }

        results.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return results
    }
}

/// Floating popover-style app picker & unified quick switcher.
@MainActor
final class AppPickerPanel: NSPanel, NSTextFieldDelegate {
    var onSelectApp: ((LaunchableApp, AppLaunchMode) -> Void)?
    var onSelectTab: ((SwitcherTab, Bool) -> Void)?
    var onDismiss: (() -> Void)?
    var accentColor: NSColor = .systemBlue {
        didSet {
            guard accentColor != oldValue else { return }
            for row in selectableRows { row.accentColor = accentColor }
            updateAppearance()
        }
    }

    private enum DisplayEntry {
        case section(String)
        case tab(SwitcherTab)
        case app(LaunchableApp)
        case loading
    }

    private static let popoverWidth: CGFloat = 304
    private static let quickSwitcherWidth: CGFloat = 380
    private static let outerPadding: CGFloat = 8
    private static let searchHeight: CGFloat = 32
    private static let separatorGap: CGFloat = 7
    private static let sectionHeight: CGFloat = 22
    private static let appRowHeight: CGFloat = 36
    private static let tabRowHeight: CGFloat = 42
    private static let footerHeight: CGFloat = 22
    private static let maxListHeight: CGFloat = 320
    private static let minListHeight: CGFloat = 72

    private let catalog = AppCatalog()
    private let effectView = NSVisualEffectView()
    private let searchContainer = NSView()
    private let searchIcon = NSImageView()
    private let searchField = NSTextField()
    private let separator = NSView()
    private let scrollView = NSScrollView()
    private let documentView = AppPickerFlippedView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let footerSeparator = NSView()
    private let footerLabel = NSTextField(labelWithString: "")

    private var mode: AppPickerMode = .newTab
    private var allApps: [LaunchableApp] = []
    private var hasLoadedApps = false
    private var displayEntries: [DisplayEntry] = []
    private var renderedViews: [(view: NSView, height: CGFloat)] = []
    private var selectableRows: [AppPickerRowView] = []
    private var selectableItems: [DisplayEntry] = []
    private var selectedIndex: Int = 0

    private var placement: AppPickerPlacement = .centered
    private var barPosition: TabBarPosition = .top
    private var barFrameAX: CGRect = .zero
    private var visibleFrameAX: CGRect = .zero
    private var primaryHeight: CGFloat = 0
    private var globalClickMonitor: Any?
    private var isClosing = false

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: Self.popoverWidth, height: 340),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovableByWindowBackground = false

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 14
        effectView.layer?.masksToBounds = true

        searchContainer.wantsLayer = true
        searchContainer.layer?.cornerRadius = 8
        searchContainer.layer?.masksToBounds = true

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")
        searchIcon.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.imageAlignment = .alignCenter
        searchContainer.addSubview(searchIcon)

        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 13, weight: .regular)
        searchField.textColor = .labelColor
        searchField.placeholderString = "Open App…"
        searchField.delegate = self
        searchContainer.addSubview(searchField)

        separator.wantsLayer = true

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = documentView

        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        footerSeparator.wantsLayer = true
        footerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.alignment = .center
        footerLabel.lineBreakMode = .byTruncatingTail

        let root = AppPickerFlippedView()
        root.wantsLayer = true
        root.addSubview(effectView)
        root.addSubview(searchContainer)
        root.addSubview(separator)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)
        root.addSubview(footerSeparator)
        root.addSubview(footerLabel)
        contentView = root

        updateAppearance()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func show(mode: AppPickerMode, placement: AppPickerPlacement, barPosition: TabBarPosition,
              barFrameAX: CGRect, visibleFrameAX: CGRect, primaryHeight: CGFloat) {
        isClosing = false
        self.mode = mode
        self.placement = placement
        self.barPosition = barPosition
        self.barFrameAX = barFrameAX
        self.visibleFrameAX = visibleFrameAX
        self.primaryHeight = primaryHeight

        switch mode {
        case .newTab:
            searchField.placeholderString = "Open App…"
            footerLabel.stringValue = "↩ Open   ⇧↩ New Window   ⌥↩ Split"
        case .splitLaunch:
            searchField.placeholderString = "Open App in Split View…"
            footerLabel.stringValue = "↩ Open in Split View   ⇧↩ New Window in Split"
        case .quickSwitcher:
            searchField.placeholderString = "Switch Tab or Open App…"
            footerLabel.stringValue = "↩ Switch / Open   ⇧↩ New Window   ⌥↩ Split"
        }

        searchField.stringValue = ""
        selectedIndex = 0
        applyFilter()
        repositionAndLayout()

        installGlobalClickMonitor()

        alphaValue = 0
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(searchField)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }

        catalog.loadApps { [weak self] apps in
            guard let self else { return }
            self.allApps = apps
            self.hasLoadedApps = true
            self.applyFilter()
            self.repositionAndLayout()
        }
    }

    func hide(notify: Bool = true) {
        guard !isClosing else { return }
        let wasVisible = isVisible
        isClosing = true
        removeGlobalClickMonitor()
        if wasVisible {
            alphaValue = 0
            orderOut(nil)
        }
        if notify && wasVisible {
            onDismiss?()
        }
        isClosing = false
    }

    override func resignKey() {
        super.resignKey()
        if isVisible && !isClosing {
            hide(notify: true)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        hide(notify: true)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        selectedIndex = 0
        applyFilter()
        repositionAndLayout()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            activateSelected(modifiers: mods)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(notify: true)
            return true
        default:
            return false
        }
    }

    // MARK: - Filtering & Selection

    private func applyFilter() {
        let query = searchField.stringValue
        let isSearching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var entries: [DisplayEntry] = []

        switch mode {
        case .quickSwitcher(let tabs):
            let tabPairs = tabs.map {
                (primary: $0.item.displayTitle, secondary: $0.detail)
            }
            let matchedTabs = AppPickerFilter.matchingIndices(in: tabPairs, query: query).map { tabs[$0] }
            if !matchedTabs.isEmpty {
                entries.append(.section("Open Windows"))
                for tab in matchedTabs { entries.append(.tab(tab)) }
            }

            let appNames = allApps.map(\.name)
            let matchedApps = AppPickerFilter.matchingIndices(in: appNames, query: query).map { allApps[$0] }
            if !matchedApps.isEmpty {
                entries.append(.section("Applications"))
                for app in matchedApps { entries.append(.app(app)) }
            }

        case .newTab, .splitLaunch:
            if isSearching {
                let appNames = allApps.map(\.name)
                let matchedApps = AppPickerFilter.matchingIndices(in: appNames, query: query).map { allApps[$0] }
                for app in matchedApps { entries.append(.app(app)) }
            } else {
                let recents = catalog.recentKeys
                let byKey = Dictionary(allApps.map { ($0.recentKey, $0) }, uniquingKeysWith: { first, _ in first })
                let recentApps = recents.compactMap { byKey[$0] }
                let recentSet = Set(recentApps.map(\.recentKey))
                let restApps = allApps.filter { !recentSet.contains($0.recentKey) }

                if !recentApps.isEmpty {
                    entries.append(.section("Recent"))
                    for app in recentApps { entries.append(.app(app)) }
                    if !restApps.isEmpty {
                        entries.append(.section("All Apps"))
                        for app in restApps { entries.append(.app(app)) }
                    }
                } else {
                    for app in allApps { entries.append(.app(app)) }
                }
            }
        }

        if !hasLoadedApps { entries += Array(repeating: .loading, count: 3) }
        displayEntries = entries
        selectableItems = entries.filter {
            switch $0 {
            case .tab, .app: true
            case .section, .loading: false
            }
        }
        if selectableItems.isEmpty {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(selectedIndex, 0), selectableItems.count - 1)
        }
        rebuildRows()
    }

    private func rebuildRows() {
        for item in renderedViews { item.view.removeFromSuperview() }
        renderedViews.removeAll()
        selectableRows.removeAll()

        var selectableCounter = 0
        for entry in displayEntries {
            switch entry {
            case .section(let title):
                let header = AppPickerSectionHeaderView(title: title)
                documentView.addSubview(header)
                renderedViews.append((header, Self.sectionHeight))

            case .loading:
                let placeholder = AppPickerSkeletonRowView()
                documentView.addSubview(placeholder)
                renderedViews.append((placeholder, Self.appRowHeight))

            case .tab(let tab):
                let idx = selectableCounter
                selectableCounter += 1
                let row = AppPickerRowView(tab: tab)
                row.accentColor = accentColor
                row.isHighlightedRow = idx == selectedIndex
                row.onHover = { [weak self] in
                    self?.setSelectedIndex(idx, scrollToVisible: false)
                }
                row.onClick = { [weak self] modifiers in
                    self?.selectTab(tab, split: modifiers.contains(.option))
                }
                documentView.addSubview(row)
                selectableRows.append(row)
                renderedViews.append((row, Self.tabRowHeight))

            case .app(let app):
                let idx = selectableCounter
                selectableCounter += 1
                let row = AppPickerRowView(app: app)
                row.accentColor = accentColor
                row.isHighlightedRow = idx == selectedIndex
                row.onHover = { [weak self] in
                    self?.setSelectedIndex(idx, scrollToVisible: false)
                }
                row.onClick = { [weak self] modifiers in
                    self?.selectApp(app, modifiers: modifiers)
                }
                row.onNewWindowClick = { [weak self] in
                    self?.selectApp(app, modifiers: .shift)
                }
                documentView.addSubview(row)
                selectableRows.append(row)
                renderedViews.append((row, Self.appRowHeight))
            }
        }

        emptyLabel.isHidden = !displayEntries.isEmpty
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        emptyLabel.stringValue = query.isEmpty
            ? "No apps in your Applications folders.\nInstall one, then open this list again."
            : "Nothing matches “\(query.prefix(24))\(query.count > 24 ? "…" : "")”.\nTry part of the app’s name."
    }

    private func moveSelection(by delta: Int) {
        guard !selectableItems.isEmpty else { return }
        let next = (selectedIndex + delta + selectableItems.count) % selectableItems.count
        setSelectedIndex(next, scrollToVisible: true)
    }

    private func setSelectedIndex(_ index: Int, scrollToVisible: Bool) {
        guard index != selectedIndex, selectableRows.indices.contains(index) else { return }
        selectedIndex = index
        for (i, row) in selectableRows.enumerated() {
            row.isHighlightedRow = i == selectedIndex
        }
        if scrollToVisible {
            documentView.scrollToVisible(selectableRows[index].frame.insetBy(dx: 0, dy: -6))
        }
    }

    private func activateSelected(modifiers: NSEvent.ModifierFlags) {
        guard selectableItems.indices.contains(selectedIndex) else { return }
        switch selectableItems[selectedIndex] {
        case .tab(let tab):
            selectTab(tab, split: modifiers.contains(.option))
        case .app(let app):
            selectApp(app, modifiers: modifiers)
        case .section, .loading:
            break
        }
    }

    private func selectTab(_ tab: SwitcherTab, split: Bool) {
        hide(notify: false)
        onSelectTab?(tab, split)
    }

    private func selectApp(_ app: LaunchableApp, modifiers: NSEvent.ModifierFlags) {
        let newWindow = modifiers.contains(.shift)
        let launchMode: AppLaunchMode
        if case .splitLaunch(let leftID) = mode {
            launchMode = .splitRight(leftID: leftID, newWindow: newWindow)
        } else if modifiers.contains(.option) {
            launchMode = .splitRight(leftID: nil, newWindow: newWindow)
        } else {
            launchMode = newWindow ? .newWindow : .open
        }
        catalog.recordLaunch(of: app)
        hide(notify: false)
        onSelectApp?(app, launchMode)
    }

    // MARK: - Layout & Appearance

    private func repositionAndLayout() {
        guard primaryHeight > 0 else { return }
        let p = Self.outerPadding
        let isQuickSwitcher: Bool = {
            if case .quickSwitcher = mode { return true }
            return false
        }()
        let panelWidth = isQuickSwitcher ? Self.quickSwitcherWidth : Self.popoverWidth

        let headerBottom = p + Self.searchHeight + Self.separatorGap
        let contentHeight = renderedViews.reduce(CGFloat(0)) { $0 + $1.height }
        let listHeight = min(Self.maxListHeight, max(Self.minListHeight, contentHeight))
        let footerBlock = 1 + Self.footerHeight
        let panelHeight = headerBottom + 1 + Self.separatorGap + listHeight + p + footerBlock
        let panelSize = CGSize(width: panelWidth, height: panelHeight)

        let axFrame: CGRect
        switch placement {
        case .besideBar(let anchor):
            axFrame = TabBarLayout.previewCardFrame(
                anchorRect: anchor,
                cardSize: panelSize,
                barPosition: barPosition,
                barFrame: barFrameAX,
                visibleFrame: visibleFrameAX,
                spacing: 8,
                margin: 10
            )
        case .overPane(let pane):
            axFrame = TabBarLayout.paneCardFrame(pane: pane, cardSize: panelSize, visibleFrame: visibleFrameAX)
        case .centered:
            let x = (visibleFrameAX.midX - panelSize.width / 2).rounded()
            let idealY = visibleFrameAX.minY + max(64, (visibleFrameAX.height * 0.14).rounded())
            let maxY = max(visibleFrameAX.minY + 12, visibleFrameAX.maxY - 12 - panelSize.height)
            let y = min(idealY, maxY).rounded()
            axFrame = CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
        }

        let cocoaFrame = cocoaRect(fromAX: axFrame, primaryHeight: primaryHeight)
        if frame != cocoaFrame {
            setFrame(cocoaFrame, display: true)
        }

        let bounds = CGRect(origin: .zero, size: panelSize)
        contentView?.frame = bounds
        effectView.frame = bounds

        let innerWidth = panelSize.width - 2 * p
        searchContainer.frame = CGRect(x: p, y: p, width: innerWidth, height: Self.searchHeight)
        searchIcon.frame = CGRect(x: 9, y: ((Self.searchHeight - 16) / 2).rounded(), width: 16, height: 16)
        let fieldX: CGFloat = 30
        searchField.frame = CGRect(
            x: fieldX,
            y: ((Self.searchHeight - 19) / 2).rounded(),
            width: max(40, innerWidth - fieldX - 8),
            height: 19
        )

        separator.frame = CGRect(x: p, y: headerBottom, width: innerWidth, height: 1)

        let listY = headerBottom + 1 + Self.separatorGap
        scrollView.frame = CGRect(x: p, y: listY, width: innerWidth, height: listHeight)
        documentView.frame = CGRect(x: 0, y: 0, width: innerWidth, height: max(listHeight, contentHeight))
        var y: CGFloat = 0
        for item in renderedViews {
            item.view.frame = CGRect(x: 0, y: y, width: innerWidth, height: item.height)
            y += item.height
        }

        emptyLabel.frame = CGRect(x: p, y: listY + ((listHeight - 34) / 2).rounded(), width: innerWidth, height: 34)

        let footerSepY = listY + listHeight + p
        footerSeparator.frame = CGRect(x: p, y: footerSepY, width: innerWidth, height: 1)
        footerLabel.frame = CGRect(x: p, y: footerSepY + 4, width: innerWidth, height: 14)

        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            effectView.layer?.borderWidth = 1
            effectView.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.18)
                : NSColor.black.withAlphaComponent(0.10)).cgColor

            searchContainer.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.055)).cgColor
            searchContainer.layer?.borderWidth = 0.5
            searchContainer.layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.12)
                : NSColor.black.withAlphaComponent(0.08)).cgColor

            let sepColor = (isDark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
            separator.layer?.backgroundColor = sepColor
            footerSeparator.layer?.backgroundColor = sepColor
        }
    }

    private func installGlobalClickMonitor() {
        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hide(notify: true)
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }
}

private final class AppPickerFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Placeholder shown while the first scan for installed apps runs.
private final class AppPickerSkeletonRowView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: CGRect(x: 8, y: 7, width: 22, height: 22), xRadius: 6, yRadius: 6).fill()
        NSBezierPath(roundedRect: CGRect(x: 39, y: 13, width: 120, height: 10), xRadius: 5, yRadius: 5).fill()
    }
}

@MainActor
private final class AppPickerSectionHeaderView: NSView {
    private let label = NSTextField(labelWithString: "")

    init(title: String) {
        super.init(frame: .zero)
        label.stringValue = title.uppercased()
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 8, y: 5, width: max(20, bounds.width - 16), height: 13)
    }
}

@MainActor
private final class AppPickerRowView: NSView {
    var onHover: (() -> Void)?
    var onClick: ((NSEvent.ModifierFlags) -> Void)?
    var onNewWindowClick: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isHighlightedRow: Bool = false { didSet { if isHighlightedRow != oldValue { updateAppearance(); needsLayout = true } } }

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let statusDot = NSView()
    private let newWindowPill = NSView()
    private let newWindowIcon = NSImageView()
    private let showsStatusDot: Bool
    private let marksActiveTab: Bool
    private let supportsNewWindowButton: Bool
    private var isPressed = false
    private var isNewWindowHovered = false
    private var isNewWindowPressed = false
    private var tracking: NSTrackingArea?

    init(app: LaunchableApp) {
        self.showsStatusDot = app.isRunning
        self.marksActiveTab = false
        self.supportsNewWindowButton = app.isRunning
        super.init(frame: .zero)
        setupCommon(icon: app.icon, primary: app.name, secondary: "")
        if app.isRunning { setAccessibilityValue("running") }
    }

    init(tab: SwitcherTab) {
        self.showsStatusDot = tab.isActive
        self.marksActiveTab = tab.isActive
        self.supportsNewWindowButton = false
        super.init(frame: .zero)
        setupCommon(icon: tab.item.appIcon, primary: tab.item.displayTitle, secondary: tab.detail)
        if tab.isActive { setAccessibilityValue("active tab") }
    }

    private func setupCommon(icon: NSImage?, primary: String, secondary: String) {
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(secondary.isEmpty ? primary : "\(primary), \(secondary)")

        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        titleLabel.stringValue = primary
        titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        addSubview(titleLabel)

        subtitleLabel.stringValue = secondary
        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.cell?.truncatesLastVisibleLine = true
        subtitleLabel.isHidden = secondary.isEmpty
        addSubview(subtitleLabel)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3
        statusDot.isHidden = !showsStatusDot
        addSubview(statusDot)

        newWindowPill.wantsLayer = true
        newWindowPill.layer?.cornerRadius = 10
        newWindowPill.layer?.masksToBounds = true
        newWindowPill.isHidden = true
        newWindowPill.toolTip = "Open New Window (⇧↩)"
        addSubview(newWindowPill)

        newWindowIcon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Open New Window")
        newWindowIcon.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
        newWindowIcon.imageAlignment = .alignCenter
        newWindowPill.addSubview(newWindowIcon)

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func accessibilityPerformPress() -> Bool {
        onClick?([])
        return true
    }

    private var showsNewWindowPill: Bool {
        supportsNewWindowButton && isHighlightedRow
    }

    private var newWindowRect: CGRect {
        let size: CGFloat = 20
        return CGRect(
            x: bounds.width - 8 - size,
            y: ((bounds.height - size) / 2).rounded(),
            width: size,
            height: size
        )
    }

    override func layout() {
        super.layout()
        let iconSize: CGFloat = 22
        let leftPad: CGFloat = 8
        iconView.frame = CGRect(
            x: leftPad,
            y: ((bounds.height - iconSize) / 2).rounded(),
            width: iconSize,
            height: iconSize
        )

        let showNewBtn = showsNewWindowPill
        newWindowPill.frame = newWindowRect
        newWindowIcon.frame = newWindowPill.bounds
        newWindowPill.isHidden = !showNewBtn

        let dotSize: CGFloat = 6
        let rightPad: CGFloat = 10
        statusDot.frame = CGRect(
            x: bounds.width - rightPad - dotSize,
            y: ((bounds.height - dotSize) / 2).rounded(),
            width: dotSize,
            height: dotSize
        )
        statusDot.isHidden = !showsStatusDot || showNewBtn

        let textX = leftPad + iconSize + 9
        let trailingReserve: CGFloat = showNewBtn ? 34 : (showsStatusDot ? (rightPad + dotSize + 8) : rightPad)
        let textW = max(20, bounds.width - textX - trailingReserve)
        if subtitleLabel.isHidden {
            titleLabel.frame = CGRect(
                x: textX,
                y: ((bounds.height - 17) / 2).rounded(),
                width: textW,
                height: 17
            )
        } else {
            titleLabel.frame = CGRect(x: textX, y: 5, width: textW, height: 16)
            subtitleLabel.frame = CGRect(x: textX, y: 22, width: textW, height: 14)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isPressed {
                layer?.backgroundColor = accentColor.withAlphaComponent(isDark ? 0.34 : 0.24).cgColor
                titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
            } else if isHighlightedRow {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.12)
                    : NSColor.black.withAlphaComponent(0.07)).cgColor
                titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
            }
            // Accent marks the active tab; a running app is only information.
            statusDot.layer?.backgroundColor = (marksActiveTab ? accentColor : .secondaryLabelColor).withAlphaComponent(0.85).cgColor

            if isNewWindowPressed {
                newWindowPill.layer?.backgroundColor = accentColor.withAlphaComponent(0.35).cgColor
                newWindowIcon.contentTintColor = accentColor
            } else if isNewWindowHovered {
                newWindowPill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.20)
                    : NSColor.black.withAlphaComponent(0.12)).cgColor
                newWindowIcon.contentTintColor = .labelColor
            } else {
                newWindowPill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.10)
                    : NSColor.black.withAlphaComponent(0.06)).cgColor
                newWindowIcon.contentTintColor = .secondaryLabelColor
            }
        }
    }

    private func isOverNewWindow(_ event: NSEvent) -> Bool {
        guard showsNewWindowPill else { return false }
        let p = convert(event.locationInWindow, from: nil)
        return newWindowRect.insetBy(dx: -2, dy: -2).contains(p)
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?()
        isNewWindowHovered = isOverNewWindow(event)
        updateAppearance()
    }

    override func mouseMoved(with event: NSEvent) {
        let over = isOverNewWindow(event)
        if over != isNewWindowHovered {
            isNewWindowHovered = over
            updateAppearance()
        }
    }

    override func mouseExited(with event: NSEvent) {
        isNewWindowHovered = false
        isNewWindowPressed = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        if isOverNewWindow(event) {
            isNewWindowPressed = true
            isPressed = false
            updateAppearance()
            return
        }
        isPressed = true
        isNewWindowPressed = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        if isNewWindowPressed {
            let hit = isOverNewWindow(event)
            isNewWindowPressed = false
            updateAppearance()
            if hit { onNewWindowClick?() }
            return
        }
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick?(event.modifierFlags)
        }
    }
}
