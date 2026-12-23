import Foundation

/// Interprets raw macOS Dock `AXStatusLabel` strings.
public enum BadgeLabel {
    /// The trimmed label, or nil when there is no active badge (missing, blank or a zero count).
    public static func active(_ raw: String?) -> String? {
        guard let label = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        if let count = count(label), count <= 0 { return nil }
        return label
    }

    /// Text for a tab's number pill, or nil when the badge isn't a number and shows as a plain dot.
    public static func pillText(_ label: String) -> String? {
        guard let count = count(label) else { return nil }
        return count > 99 ? "99+" : label
    }

    /// Whether going from one active label to another means something new arrived.
    public static func isNewAlert(from old: String?, to new: String?) -> Bool {
        guard let new else { return false }
        guard let old else { return true }
        if let oldCount = count(old), let newCount = count(new) { return newCount > oldCount }
        return new != old
    }

    /// Reads "3", "1,234" and "99+" as numbers.
    private static func count(_ label: String) -> Int? {
        Int(label.filter { !",.+\u{a0}\u{202f}".contains($0) })
    }
}
