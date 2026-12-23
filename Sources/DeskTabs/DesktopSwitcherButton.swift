import AppKit
import DeskTabsCore

/// One desktop as the tab bar shows it.
struct TabBarDesktopState {
    let id: Int
    let name: String
    let isActive: Bool
    let items: [TabBarItemState]
}

/// The desktops tabs can move to on one display.
struct TabMoveDestinations {
    let displayID: UInt32
    let displayName: String
    let desktops: [TabBarDesktopState]

    /// Menu items for every destination: this display's desktops, `extra`, then each other display under its name.
    @MainActor
    static func menuItems(here: TabMoveDestinations?, elsewhere: [TabMoveDestinations], extra: [NSMenuItem] = [],
                          perform: @escaping (DesktopTarget) -> Void) -> [NSMenuItem] {
        func items(_ place: TabMoveDestinations) -> [NSMenuItem] {
            place.desktops.map { desktop in
                ActionMenuItem(desktop.name) { perform(DesktopTarget(display: place.displayID, desktop: desktop.id)) }
            }
        }
        var result = here.map(items) ?? []
        if !result.isEmpty, !extra.isEmpty { result.append(.separator()) }
        result += extra
        for place in elsewhere where !place.desktops.isEmpty {
            if !result.isEmpty { result.append(.separator()) }
            result.append(.sectionHeader(title: place.displayName))
            result += items(place)
        }
        return result
    }
}

/// A menu item that runs a closure.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

/// The button at the start of the tab bar: names the showing desktop and opens the list of desktops.
@MainActor
final class DesktopSwitcherButton: PressableView {
    var onCommand: ((DesktopCommand) -> Void)?
    var onMenuWillOpen: (() -> Void)?
    var onMenuDidClose: (() -> Void)?

    private static let inset: CGFloat = 12
    private static let gap: CGFloat = 4
    private static let chevronWidth: CGFloat = 10
    private static let menuGap: CGFloat = 4

    private let nameLabel = NSTextField(labelWithString: "")
    private let chevron = NSImageView()
    private var desktops: [TabBarDesktopState] = []
    private var suggestedName = ""
    private var here: TabMoveDestinations?
    private var elsewhere: [TabMoveDestinations] = []
    private var isMenuOpen = false { didSet { updateAppearance() } }

    init() {
        super.init(accessibilityLabel: "Desktop")
        setAccessibilityRole(.popUpButton)
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setAccessibilityElement(false)
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .medium)
        addSubview(nameLabel)
        addSubview(chevron)
        onClick = { [weak self] in self?.showMenu() }
        updateAppearance()
    }

    /// The width that fits the whole name. Uses the cell's size because a label's intrinsic width leaves out the cell's
    /// side padding, which cuts the name off.
    var idealWidth: CGFloat {
        (nameLabel.cell?.cellSize.width ?? 0).rounded(.up) + Self.gap + Self.chevronWidth + 2 * Self.inset
    }

    func configure(desktops: [TabBarDesktopState], suggestedName: String,
                   here: TabMoveDestinations?, elsewhere: [TabMoveDestinations]) {
        self.desktops = desktops
        self.here = here
        self.elsewhere = elsewhere
        self.suggestedName = suggestedName
        let name = desktops.first(where: \.isActive)?.name ?? ""
        nameLabel.stringValue = name
        toolTip = "\(name): switch desktops"
        setAccessibilityValue(name)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let labelHeight = nameLabel.intrinsicContentSize.height
        chevron.frame = CGRect(x: bounds.maxX - Self.inset - Self.chevronWidth, y: 0,
                               width: Self.chevronWidth, height: bounds.height)
        nameLabel.frame = CGRect(x: Self.inset, y: ((bounds.height - labelHeight) / 2).rounded(),
                                 width: max(0, chevron.frame.minX - Self.gap - Self.inset), height: labelHeight)
        noteFocusRingMaskChanged()
    }

    override func updateAppearance() {
        let color = applyBarButtonStyle(isOn: false, isRaised: isMenuOpen)
        nameLabel.textColor = .labelColor
        chevron.contentTintColor = color
    }

    // MARK: - Menu

    private func showMenu() {
        onMenuWillOpen?()
        isMenuOpen = true
        makeMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: -Self.menuGap), in: self)
        isMenuOpen = false
        onMenuDidClose?()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for desktop in desktops {
            let item = ActionMenuItem(desktop.name) { [weak self] in self?.onCommand?(.select(desktop.id)) }
            item.state = desktop.isActive ? .on : .off
            item.badge = NSMenuItemBadge(string: desktop.items.count == 1 ? "1 tab" : "\(desktop.items.count) tabs")
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("New Desktop…") { [weak self] in
            guard let self, let name = DesktopNamePrompt.newDesktop(suggested: suggestedName, returnsFocus: false) else { return }
            onCommand?(.create(name: name))
        })
        if let active = desktops.first(where: \.isActive) {
            menu.addItem(ActionMenuItem("Rename “\(active.name)”…") { [weak self] in
                guard let name = DesktopNamePrompt.rename(from: active.name) else { return }
                self?.onCommand?(.rename(active.id, name: name))
            })
            let moveAll = NSMenuItem(title: "Move All Tabs to", action: nil, keyEquivalent: "")
            let destinations = TabMoveDestinations.menuItems(here: here, elsewhere: elsewhere) { [weak self] target in
                self?.onCommand?(.moveAllTabs(to: target))
            }
            moveAll.isEnabled = !active.items.isEmpty && !destinations.isEmpty
            moveAll.toolTip = active.items.isEmpty ? "This desktop has no tabs"
                : destinations.isEmpty ? "Create another desktop first" : nil
            if moveAll.isEnabled {
                let submenu = NSMenu()
                destinations.forEach(submenu.addItem)
                moveAll.submenu = submenu
            }
            menu.addItem(moveAll)
            let delete = ActionMenuItem("Delete “\(active.name)”") { [weak self] in self?.onCommand?(.delete(active.id)) }
            delete.isEnabled = desktops.count > 1
            delete.toolTip = delete.isEnabled ? "Its tabs move to the desktop next to it" : "You need at least one desktop"
            menu.addItem(delete)
        }
        return menu
    }
}
