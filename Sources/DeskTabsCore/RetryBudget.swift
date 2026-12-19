import Foundation

/// At most `limit` retries within any `period`: bounds retries when apps take turns failing to answer AX queries.
public struct RetryBudget: Sendable {
    public let limit: Int
    public let period: TimeInterval
    private var spent: [TimeInterval] = []

    public init(limit: Int, period: TimeInterval) {
        self.limit = limit
        self.period = period
    }

    /// True, and counted, when a retry at `now` is within the budget.
    public mutating func spend(at now: TimeInterval) -> Bool {
        spent.removeAll { now - $0 >= period }
        guard spent.count < limit else { return false }
        spent.append(now)
        return true
    }
}
