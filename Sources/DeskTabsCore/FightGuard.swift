import Foundation

/// Stops DeskTabs from repeatedly fighting an app that moves its own window back. Gives up on a window once it has
/// had to be corrected `limit` times within `period`, until the user interacts with it again.
public struct FightGuard: Sendable {
    public static let limit = 3
    public static let period: TimeInterval = 5
    public static let failedLimit = 10

    private var times: [UInt32: [TimeInterval]] = [:]
    private var failedTimes: [UInt32: [TimeInterval]] = [:]
    private var givenUp: Set<UInt32> = []

    public init() {}

    public mutating func corrected(id: UInt32, at now: TimeInterval) -> Bool {
        count(id, at: now, failedSet: false)
    }

    public mutating func correctedAfterFailedSet(id: UInt32, at now: TimeInterval) -> Bool {
        count(id, at: now, failedSet: true)
    }

    private mutating func count(_ id: UInt32, at now: TimeInterval, failedSet: Bool) -> Bool {
        if givenUp.contains(id) { return true }
        let recent = ((failedSet ? failedTimes : times)[id] ?? []).filter { now - $0 < Self.period }
        if recent.count >= (failedSet ? Self.failedLimit : Self.limit) {
            times[id] = nil
            failedTimes[id] = nil
            givenUp.insert(id)
            return true
        }
        if failedSet { failedTimes[id] = recent + [now] } else { times[id] = recent + [now] }
        return false
    }

    public func hasGivenUp(id: UInt32) -> Bool { givenUp.contains(id) }

    public mutating func userTouched(id: UInt32) { forget(id: id) }

    public mutating func forget(id: UInt32) {
        times[id] = nil
        failedTimes[id] = nil
        givenUp.remove(id)
    }
}
