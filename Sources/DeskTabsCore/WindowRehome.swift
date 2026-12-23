import CoreGraphics

/// A wrapped window that ends up on another display or desktop joins the tab group there instead of snapping back.
public enum WindowRehome {
    public enum Decision: Equatable, Sendable {
        /// Still belongs to its current group.
        case stay
        /// On another desktop: re-sync moves it to that desktop's group.
        case resync
        /// Mostly on another display: joins the showing desktop's group there.
        case join(display: UInt32)
    }

    /// `parkedAmong` is set for a window waiting on a desktop that isn't showing, and lists the Mission Control
    /// desktops that still exist. Where such a window sits says nothing about its group, so it only leaves when its own
    /// Mission Control desktop is gone.
    public static func decide(frame: CGRect, space: UInt64?, groupSpace: UInt64, groupDisplay: UInt32,
                              arriving: Bool, parkedAmong existing: Set<UInt64>? = nil, displays: [Display]) -> Decision {
        guard !arriving else { return .stay }
        if let existing { return existing.isEmpty || existing.contains(groupSpace) ? .stay : .resync }
        if let space, space != groupSpace { return .resync }
        guard let other = display(holdingMostOf: frame, in: displays), other.id != groupDisplay else { return .stay }
        return .join(display: other.id)
    }

    /// The display holding more than half of `frame`'s area, if any.
    static func display(holdingMostOf frame: CGRect, in displays: [Display]) -> Display? {
        let area = frame.width * frame.height
        guard area > 0 else { return nil }
        return displays.first { d in
            let i = d.frame.intersection(frame)
            return !i.isNull && i.width * i.height > area / 2
        }
    }
}
