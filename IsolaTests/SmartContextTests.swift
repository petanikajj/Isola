import Testing
import Foundation
@testable import Isola

@MainActor
struct SmartContextTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let all: [Feature] = [.media, .shelf]

    private func context(bundle: String? = nil, category: String? = nil, inCall: Bool = false,
                         playing: Bool = false, meeting: Bool = false) -> ContextSnapshot {
        ContextSnapshot(bundleID: bundle, appCategory: category, inCall: inCall, isPlaying: playing, meetingNow: meeting)
    }

    @Test func otherAppsKeepTheUsersOrder() {
        for order in [all, all.reversed()] {
            #expect(SmartContext.order(order, for: context()) == order)
            #expect(SmartContext.order(order, for: context(bundle: "com.apple.dt.Xcode", inCall: true)) == order)
        }
    }

    @Test func browserPutsTheShelfFirst() {
        #expect(SmartContext.order(all, for: context(bundle: "com.apple.Safari")) == [.shelf, .media])
        #expect(SmartContext.order(all, for: context(bundle: "com.apple.Safari", inCall: true, playing: true)) == [.shelf, .media])
    }

    @Test func playingPutsNowPlayingFirst() {
        #expect(SmartContext.order([.shelf, .media], for: context(bundle: "com.apple.Safari", playing: true)) == [.media, .shelf])
        #expect(SmartContext.order([.shelf, .media], for: context(category: "public.app-category.music")) == [.media, .shelf])
    }

    @Test func notDuringACall() {
        #expect(SmartContext.order([.shelf, .media], for: context(playing: true, meeting: true)) == [.shelf, .media])
    }

    @Test func neverAddsWidgets() {
        #expect(SmartContext.order([.media], for: context(bundle: "com.apple.Safari")) == [.media])
    }

    @Test func meetingNowNeedsTimedEventWithLinkInWindow() {
        func event(start: TimeInterval, length: TimeInterval = 1800, allDay: Bool = false, link: Bool = true) -> CalendarItem {
            CalendarItem(id: "e", title: "e", start: now.addingTimeInterval(start),
                         end: now.addingTimeInterval(start + length), isAllDay: allDay, color: nil,
                         meetingURL: link ? URL(string: "https://meet.google.com/abc") : nil)
        }
        #expect(SmartContext.meetingNow([event(start: 600)], at: now))          // starts in 10 min
        #expect(SmartContext.meetingNow([event(start: -900)], at: now))         // running
        #expect(!SmartContext.meetingNow([event(start: 601)], at: now))         // too early
        #expect(!SmartContext.meetingNow([event(start: -1900)], at: now))       // already ended
        #expect(!SmartContext.meetingNow([event(start: 0, allDay: true)], at: now))
        #expect(!SmartContext.meetingNow([event(start: 0, link: false)], at: now))
        #expect(!SmartContext.meetingNow([], at: now))
    }
}
