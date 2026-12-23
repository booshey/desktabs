import AppKit
import DeskTabsCore

/// Asks for a desktop's name in a small dialog.
@MainActor
enum DesktopNamePrompt {
    private static let fieldWidth: CGFloat = 240

    /// Returns what was typed, or nil on Cancel. Gives focus back to the app in use on Cancel, and also afterwards
    /// when `returnsFocus` is set because nothing else is about to take it.
    static func ask(title: String, button: String, initial: String, returnsFocus: Bool) -> String? {
        let previous = NSWorkspace.shared.frontmostApplication

        let label = NSTextField(labelWithString: "Name")
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        let field = NSTextField(string: initial)
        field.setAccessibilityLabel("Name")
        field.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        let stack = NSStackView(views: [label, field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.frame = CGRect(origin: .zero, size: stack.fittingSize)

        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = stack
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.layout()
        alert.window.initialFirstResponder = field

        NSApp.activate()
        let confirmed = alert.runModal() == .alertFirstButtonReturn
        if !confirmed || returnsFocus, let previous, previous != .current { previous.activate() }
        return confirmed ? field.stringValue : nil
    }

    static func newDesktop(suggested: String, returnsFocus: Bool) -> String? {
        ask(title: "New Desktop", button: "Create", initial: suggested, returnsFocus: returnsFocus)
    }

    static func rename(from name: String) -> String? {
        ask(title: "Rename Desktop", button: "Rename", initial: name, returnsFocus: true)
    }
}
