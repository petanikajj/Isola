import Testing
import Foundation
@testable import Isola

@MainActor
struct CalendarTests {
    @Test func findsMeetingLinks() {
        let samples = [
            "Join https://us02web.zoom.us/j/123456789?pwd=abc now",
            "https://meet.google.com/abc-defg-hij",
            "<https://teams.microsoft.com/l/meetup-join/19%3ameeting_x/0?context=y>",
            "see https://acme.webex.com/meet/pat.",
            "https://facetime.apple.com/join#v=1&p=abc",
            "zoommtg://zoom.us/join?confno=123",
            "https://whereby.com/room", "https://www.around.co/r/x",
            "https://teams.microsoft.com/meet/2345678901234?p=abc", "https://acme.zoom.us/my/room", "https://acme.zoom.us/w/123?tk=x",
        ]
        for s in samples { #expect(MeetingLink.find(in: s) != nil, "\(s)") }
        #expect(MeetingLink.find(in: "https://us02web.zoom.us/j/1.")?.absoluteString == "https://us02web.zoom.us/j/1")
    }

    @Test func ignoresNonMeetingText() {
        #expect(MeetingLink.find(in: "") == nil)
        #expect(MeetingLink.find(in: "Lunch at the office, room 4") == nil)
        #expect(MeetingLink.find(in: "https://example.com/zoom") == nil)
        #expect(MeetingLink.find(in: "https://evil.example/login?next=zoom.us/j/1") == nil)
        #expect(MeetingLink.find(in: "https://notzoom.us/j/1") == nil)
        #expect(MeetingLink.find(in: "https://acme.zoom.us/j/123") != nil)
    }

    private func item(_ id: String, start: Date, allDay: Bool = false) -> CalendarItem {
        CalendarItem(id: id, title: id, start: start, end: start.addingTimeInterval(1800),
                     isAllDay: allDay, color: nil, meetingURL: nil)
    }

    @Test func alertPlanning() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let a = item("a", start: now.addingTimeInterval(600)), b = item("b", start: now.addingTimeInterval(3600))
        #expect(CalendarService.nextAlerts(events: [b, a], now: now)
                == [.init(date: now.addingTimeInterval(300), eventID: "a", phase: .soon)])
        // Inside the 5-minute window the "soon" boundary is past; the start is next.
        let mid = now.addingTimeInterval(400)
        #expect(CalendarService.nextAlerts(events: [a, b], now: mid)
                == [.init(date: now.addingTimeInterval(600), eventID: "a", phase: .now)])
        // Past events and all-day events never alert.
        #expect(CalendarService.nextAlerts(events: [a], now: now.addingTimeInterval(601)).isEmpty)
        #expect(CalendarService.nextAlerts(events: [item("d", start: now.addingTimeInterval(900), allDay: true)], now: now).isEmpty)
    }

    @Test func alertsAtTheSameMomentAllFire() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func fired(_ events: [CalendarItem]) -> [String] {
            var out: [String] = [], t = now
            while case let plans = CalendarService.nextAlerts(events: events, now: t), let first = plans.first {
                out += plans.map { "\($0.eventID) \($0.phase)" }
                t = first.date
            }
            return out
        }
        // a starts exactly when b is 5 minutes away.
        #expect(fired([item("a", start: now + 600), item("b", start: now + 900)]) == ["a soon", "b soon", "a now", "b now"])
        #expect(fired([item("a", start: now + 600), item("b", start: now + 600)]) == ["a soon", "b soon", "a now", "b now"])
    }

    @Test func rowsNameAnotherDay() {
        let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3600)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: noon)!
        let weekday = tomorrow.formatted(.dateTime.weekday(.abbreviated))
        #expect(item("a", start: noon).when(now: noon) == noon.formatted(.dateTime.hour().minute()))
        #expect(item("b", start: tomorrow).when(now: noon).contains(weekday))
        #expect(item("c", start: noon - 86_400, allDay: true).when(now: noon) == "All day")   // day two of a trip
        #expect(item("d", start: tomorrow, allDay: true).when(now: noon) == weekday)
    }

    @Test func reminderDayEndsAtMidnightWhenClocksChange() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Prague")!
        for (m, d) in [(3, 28), (6, 1), (10, 31)] {   // 23, 24 and 25 hours long
            let noon = cal.date(from: DateComponents(year: 2027, month: m, day: d, hour: 12))!
            #expect(RemindersService.endOfToday(now: noon, calendar: cal)
                    == cal.date(from: DateComponents(year: 2027, month: m, day: d + 1)))
        }
    }
}
