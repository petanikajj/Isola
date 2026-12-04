import CoreGraphics

/// Recognizes one two-finger swipe from scroll deltas. Pure, so the controller only translates events into calls.
nonisolated struct IslandSwipe {
    enum Direction { case left, right, up, down }
    enum Action { case open, close, next, previous }

    /// Finger travel on the dominant axis before a swipe counts, and how much it must beat the other axis by.
    static let threshold: CGFloat = 40
    static let dominance: CGFloat = 1.5

    private var x: CGFloat = 0
    private var y: CGFloat = 0
    private var fired = false

    /// How far a sideways swipe has pulled so far, easing off like a rubber band (at most 16 pt). 0 once it fired.
    var pull: CGFloat { !fired && abs(x) > abs(y) ? 16 * tanh(x / 40) : 0 }

    mutating func begin() { self = IslandSwipe() }

    /// `inverted` is isDirectionInvertedFromDevice (natural scrolling). Finger down is +y, finger right is +x.
    /// Returns a direction once per gesture; the rest of it, and its momentum, returns nil.
    mutating func move(dx: CGFloat, dy: CGFloat, inverted: Bool) -> Direction? {
        guard !fired else { return nil }
        let sign: CGFloat = inverted ? 1 : -1
        x += dx * sign
        y += dy * sign
        let (ax, ay) = (abs(x), abs(y))
        if ax >= Self.threshold, ax >= ay * Self.dominance {
            fired = true
            return x > 0 ? .right : .left
        }
        if ay >= Self.threshold, ay >= ax * Self.dominance {
            fired = true
            return y > 0 ? .down : .up
        }
        return nil
    }

    /// Down opens a closed island, up closes an open one, left/right skip tracks (only with a track playing).
    static func action(for direction: Direction, state: IslandState, canSkip: Bool) -> Action? {
        switch direction {
        case .down: state == .expanded ? nil : .open
        case .up: state == .expanded ? .close : nil
        case .left: canSkip ? .next : nil
        case .right: canSkip ? .previous : nil
        }
    }
}
