import Testing
import CoreGraphics
@testable import Isola

struct IslandSwipeTests {
    typealias Direction = IslandSwipe.Direction

    /// Deltas as the system reports them for a finger moving `finger`; natural scrolling reports them as is.
    private func deltas(_ finger: Direction, _ amount: CGFloat, inverted: Bool) -> (dx: CGFloat, dy: CGFloat) {
        let s: CGFloat = inverted ? 1 : -1
        switch finger {
        case .left: return (-amount * s, 0)
        case .right: return (amount * s, 0)
        case .up: return (0, -amount * s)
        case .down: return (0, amount * s)
        }
    }

    @Test(arguments: [true, false], [Direction.left, .right, .up, .down])
    func recognizesEachDirection(inverted: Bool, finger: Direction) {
        var swipe = IslandSwipe()
        swipe.begin()
        var result: Direction?
        for _ in 0..<5 {
            let d = deltas(finger, 10, inverted: inverted)
            result = swipe.move(dx: d.dx, dy: d.dy, inverted: inverted) ?? result
        }
        #expect(result == finger)
    }

    @Test func belowThresholdDoesNothing() {
        var swipe = IslandSwipe()
        swipe.begin()
        #expect(swipe.move(dx: 0, dy: 39, inverted: true) == nil)
    }

    @Test func diagonalDoesNothingUntilOneAxisWins() {
        var swipe = IslandSwipe()
        swipe.begin()
        #expect(swipe.move(dx: 40, dy: 40, inverted: true) == nil)
        #expect(swipe.move(dx: 0, dy: 40, inverted: true) == .down)   // x 40, y 80
    }

    @Test func firesOncePerGesture() {
        var swipe = IslandSwipe()
        swipe.begin()
        #expect(swipe.move(dx: 0, dy: 50, inverted: true) == .down)
        #expect(swipe.move(dx: 0, dy: 50, inverted: true) == nil)
        #expect(swipe.move(dx: -90, dy: 0, inverted: true) == nil)
    }

    @Test func nextGestureStartsOver() {
        var swipe = IslandSwipe()
        swipe.begin()
        #expect(swipe.move(dx: 0, dy: 50, inverted: true) == .down)
        swipe.begin()
        #expect(swipe.move(dx: -50, dy: 0, inverted: true) == .left)
    }

    @Test func beginDropsPartialMovement() {
        var swipe = IslandSwipe()
        swipe.begin()
        #expect(swipe.move(dx: 30, dy: 0, inverted: true) == nil)
        swipe.begin()
        #expect(swipe.move(dx: 30, dy: 0, inverted: true) == nil)
    }

    @Test func actionTable() {
        typealias A = IslandSwipe.Action
        for state in [IslandState.compact, .peek] {
            #expect(IslandSwipe.action(for: .down, state: state, canSkip: false) == A.open)
            #expect(IslandSwipe.action(for: .up, state: state, canSkip: true) == nil)
        }
        #expect(IslandSwipe.action(for: .up, state: .expanded, canSkip: false) == A.close)
        #expect(IslandSwipe.action(for: .down, state: .expanded, canSkip: true) == nil)
        for state in [IslandState.compact, .peek, .expanded] {
            #expect(IslandSwipe.action(for: .left, state: state, canSkip: true) == A.next)
            #expect(IslandSwipe.action(for: .right, state: state, canSkip: true) == A.previous)
            #expect(IslandSwipe.action(for: .left, state: state, canSkip: false) == nil)
            #expect(IslandSwipe.action(for: .right, state: state, canSkip: false) == nil)
        }
    }

    /// The cover follows sideways fingers, never further than 16 pt, and lets go once the swipe fired.
    @Test func pullFollowsTheFingers() {
        var swipe = IslandSwipe()
        swipe.begin()
        _ = swipe.move(dx: 0, dy: 10, inverted: true)
        #expect(swipe.pull == 0)
        swipe.begin()
        _ = swipe.move(dx: 20, dy: 2, inverted: true)
        #expect(swipe.pull > 5 && swipe.pull < 16)
        _ = swipe.move(dx: 30, dy: 0, inverted: true)
        #expect(swipe.pull == 0)
        swipe.begin()
        _ = swipe.move(dx: -20, dy: 0, inverted: true)
        #expect(swipe.pull < -5)
    }
}
