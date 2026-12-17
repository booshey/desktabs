import Foundation

/// Case-insensitive filtering and ranking for the new-tab app picker search box.
public enum AppPickerFilter {
    /// Returns indices into `names` matching `query`, ranked by:
    /// 1. Name starts with query
    /// 2. Any word in name starts with query
    /// 3. Name contains query anywhere
    /// Ties preserve the input order (typically alphabetical).
    public static func matchingIndices(in names: [String], query: String) -> [Int] {
        matchingIndices(in: names.map { (primary: $0, secondary: "") }, query: query)
    }

    /// Matches `(primary, secondary)` text pairs (such as window title + app name) against `query`.
    public static func matchingIndices(in pairs: [(primary: String, secondary: String)], query: String) -> [Int] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(pairs.indices) }
        let needle = trimmed.lowercased()

        var prefixMatches: [Int] = []
        var wordMatches: [Int] = []
        var substringMatches: [Int] = []

        for (index, pair) in pairs.enumerated() {
            let p = pair.primary.lowercased()
            let s = pair.secondary.lowercased()
            if p.hasPrefix(needle) || s.hasPrefix(needle) {
                prefixMatches.append(index)
            } else if p.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) })
                || s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) }) {
                wordMatches.append(index)
            } else if p.contains(needle) || s.contains(needle) {
                substringMatches.append(index)
            }
        }
        return prefixMatches + wordMatches + substringMatches
    }
}

/// Maintains a capped, deduplicated MRU list of recently launched app identifiers.
public enum RecentAppsOrder {
    public static let defaultLimit = 5

    public static func record(_ key: String, in current: [String], limit: Int = defaultLimit) -> [String] {
        guard !key.isEmpty, limit > 0 else { return current }
        let normalized = key.lowercased()
        var next = current.filter { $0.lowercased() != normalized }
        next.insert(normalized, at: 0)
        if next.count > limit {
            next.removeLast(next.count - limit)
        }
        return next
    }
}
