import Testing
import Foundation
@testable import Isola

@MainActor
struct FocusTests {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func remainingAndProgress() {
        let end = t0.addingTimeInterval(600)
        #expect(FocusCoach.remaining(endsAt: end, paused: nil, now: t0) == 600)
        #expect(FocusCoach.remaining(endsAt: end, paused: nil, now: t0.addingTimeInterval(700)) == 0)
        #expect(FocusCoach.remaining(endsAt: nil, paused: 120, now: t0.addingTimeInterval(9999)) == 120)
        #expect(FocusCoach.remaining(endsAt: nil, paused: nil, now: t0) == 0)
        #expect(FocusCoach.progress(remaining: 150, total: 600) == 0.75)
        #expect(FocusCoach.progress(remaining: 900, total: 600) == 0)
        #expect(FocusCoach.progress(remaining: 0, total: 0) == 0)
    }

    @Test func dayRolloverResetsStats() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let day = cal.startOfDay(for: t0)
        let stats = FocusCoach.Stats(day: day, focusSeconds: 900, sessions: 2)
        #expect(FocusCoach.rolled(stats, now: day.addingTimeInterval(3600), calendar: cal) == stats)
        let next = FocusCoach.rolled(stats, now: day.addingTimeInterval(86_400 + 60), calendar: cal)
        #expect(next.sessions == 0 && next.focusSeconds == 0)
        #expect(next.day == day.addingTimeInterval(86_400))
    }

    @Test func nudgeThrottle() {
        #expect(FocusCoach.nudgeDelay(last: nil, now: t0) == 60)
        // Back 4 min after the last nudge and staying: nudged once 5 min have passed, not never.
        #expect(FocusCoach.nudgeDelay(last: t0, now: t0.addingTimeInterval(200)) == 100)
        #expect(FocusCoach.nudgeDelay(last: t0, now: t0.addingTimeInterval(300)) == 60)
    }
}
