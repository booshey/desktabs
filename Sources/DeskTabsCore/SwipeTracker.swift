import CoreGraphics
import Foundation

/// One trackpad touch frame: how many fingers are down and where their centroid is, in trackpad points.
public struct TouchFrame: Equatable, Sendable {
    public let fingers: Int
    public let x: CGFloat
    public let y: CGFloat
    public let time: TimeInterval
    public init(fingers: Int, x: CGFloat, y: CGFloat, time: TimeInterval) {
        self.fingers = fingers; self.x = x; self.y = y; self.time = time
    }
}

public enum SwipeAxis: Equatable, Sendable { case horizontal, vertical }

/// Distances and velocities run along the swipe's axis: right and down are positive.
public enum SwipeEvent: Equatable, Sendable {
    case began(SwipeAxis), moved(by: CGFloat), ended(velocity: CGFloat), cancelled
    case touchedDown, lifted
}

/// Turns touch frames into swipe events: arms when exactly `fingers` are down, and the first axis to travel
/// `startDistance` is the swipe's axis until the fingers lift.
public struct SwipeTracker: Sendable {
    public var fingers: Int
    public var startDistance: CGFloat

    private enum Phase: Sendable {
        case idle
        case armed(originX: CGFloat, originY: CGFloat)
        case swiping(SwipeAxis, last: CGFloat)
        case rejected
    }
    private var phase = Phase.idle
    private var samples: [(time: TimeInterval, x: CGFloat, y: CGFloat)] = []
    private static let velocityWindow: TimeInterval = 0.1

    public init(fingers: Int = 4, startDistance: CGFloat = 12) {
        self.fingers = fingers; self.startDistance = startDistance
    }

    public var isSwiping: Bool { if case .swiping = phase { return true } else { return false } }

    /// Exactly `fingers` are down and the gesture has not been rejected: a Dock swipe starting now belongs to DeskTabs.
    public var isArmed: Bool {
        switch phase {
        case .armed, .swiping: return true
        case .idle, .rejected: return false
        }
    }

    public mutating func feed(_ frame: TouchFrame) -> [SwipeEvent] {
        let n = frame.fingers
        if case .swiping(let axis, let last) = phase {
            if n == fingers {
                record(frame)
                let position = axis == .horizontal ? frame.x : frame.y
                phase = .swiping(axis, last: position)
                return [.moved(by: position - last)]
            }
            let velocity = currentVelocity(along: axis)
            phase = n == 0 ? .idle : .rejected
            samples = []
            return [.ended(velocity: velocity)]
        }
        let ending: [SwipeEvent] = isArmed ? [.lifted] : []
        if n == 0 { phase = .idle; samples = []; return ending }
        if case .rejected = phase { return [] }
        if n > fingers { phase = .rejected; samples = []; return ending }
        if n < fingers { phase = .idle; samples = []; return ending }

        record(frame)
        guard case .armed(let ox, let oy) = phase else {
            phase = .armed(originX: frame.x, originY: frame.y)
            return [.touchedDown]
        }
        let dx = frame.x - ox, dy = frame.y - oy
        guard abs(dx) >= startDistance || abs(dy) >= startDistance else { return [] }
        if abs(dx) >= abs(dy) {
            phase = .swiping(.horizontal, last: frame.x)
            return [.began(.horizontal), .moved(by: dx)]
        }
        phase = .swiping(.vertical, last: frame.y)
        return [.began(.vertical), .moved(by: dy)]
    }

    public mutating func reset() -> [SwipeEvent] {
        let ending = endingEvents
        phase = .idle; samples = []
        return ending
    }

    /// Another recognizer (the Dock's pinch) claimed the gesture: nothing starts until every finger lifts.
    public mutating func reject() -> [SwipeEvent] {
        let ending = endingEvents
        phase = .rejected; samples = []
        return ending
    }

    private var endingEvents: [SwipeEvent] { isSwiping ? [.cancelled] : isArmed ? [.lifted] : [] }

    private mutating func record(_ frame: TouchFrame) {
        samples.append((frame.time, frame.x, frame.y))
        let cutoff = frame.time - Self.velocityWindow
        samples.removeAll { $0.time < cutoff }
    }

    private func currentVelocity(along axis: SwipeAxis) -> CGFloat {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return 0 }
        return (axis == .horizontal ? last.x - first.x : last.y - first.y) / CGFloat(last.time - first.time)
    }
}
