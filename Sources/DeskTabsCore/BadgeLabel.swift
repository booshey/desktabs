import Foundation

/// Normalizes raw macOS Dock `AXStatusLabel` strings to whether an app has an active notification badge.
public enum BadgeLabel {
    public static func hasBadge(for raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let count = Int(trimmed) {
            return count > 0
        }
        return true
    }
}
