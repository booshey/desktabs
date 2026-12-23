import AppKit

/// Base for DeskTabs' custom-drawn buttons: hover, press, disabled, keyboard focus, and VoiceOver behavior.
/// Subclasses draw themselves in `updateAppearance()`.
@MainActor
class PressableView: NSView {
    var onClick: (() -> Void)?
    var accentColor: NSColor = .systemBlue { didSet { updateAppearance() } }
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            setAccessibilityEnabled(isEnabled)
            window?.invalidateCursorRects(for: self)
            updateAppearance()
        }
    }

    private(set) var isHovered = false
    private(set) var isPressed = false
    private var tracking: NSTrackingArea?

    init(accessibilityLabel: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func updateAppearance() {}

    /// Draws the pill behind a tab bar button and returns the color for its icon. `isOn` tints it with the accent;
    /// `isRaised` keeps the hover look while its menu is open.
    func applyBarButtonStyle(isOn: Bool, isRaised: Bool = false) -> NSColor {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var foreground = NSColor.labelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isOn {
                layer?.backgroundColor = accentColor.withAlphaComponent(isPressed ? 0.34 : isHovered ? 0.28 : 0.22).cgColor
                layer?.borderWidth = 0.75
                layer?.borderColor = accentColor.withAlphaComponent(0.6).cgColor
                foreground = accentColor
            } else if isHovered || isRaised, isEnabled {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(isPressed ? 0.18 : 0.12)
                    : NSColor.black.withAlphaComponent(isPressed ? 0.12 : 0.07)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
            } else {
                layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.055)
                    : NSColor.white.withAlphaComponent(0.32)).cgColor
                layer?.borderWidth = 0.5
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.14)
                    : NSColor.black.withAlphaComponent(0.09)).cgColor
                foreground = isEnabled ? .secondaryLabelColor : .disabledControlTextColor
            }
        }
        return foreground
    }

    // MARK: - Keyboard and VoiceOver

    /// Matches `NSButton`: reachable with Tab only when the user turned on keyboard navigation.
    override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 0
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard isEnabled, event.charactersIgnoringModifiers == " " || event.charactersIgnoringModifiers == "\r" else {
            super.keyDown(with: event)
            return
        }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    // MARK: - Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateAppearance()
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }
}
