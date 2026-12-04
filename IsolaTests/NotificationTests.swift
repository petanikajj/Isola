import Testing
import AppKit
@testable import Isola

struct NotificationTests {
    @Test func chromeOnlyIsNil() {
        #expect(NotificationMirror.parse(texts: ["Notification Center", "Options", ""]) == nil)
        #expect(NotificationMirror.parse(texts: []) == nil)
    }

    @Test func titleAndBodyWithoutKnownApp() {
        let r = NotificationMirror.parse(texts: ["Anna", "Are you coming tonight?"])
        #expect(r?.app == nil)
        #expect(r?.title == "Anna")
        #expect(r?.body == "Are you coming tonight?")
    }

    @Test func dedupesRepeatsAndDropsChrome() {
        let r = NotificationMirror.parse(texts: ["Options", "Build failed", "Build failed", "see log", "Close"])
        #expect(r?.title == "Build failed")
        #expect(r?.body == "see log")
    }

    @Test func leadingRunningAppNameIsApp() {
        let r = NotificationMirror.parse(texts: ["Mail", "Subject line", "Preview text"], appNames: ["Mail"])
        #expect(r?.app == "Mail")
        #expect(r?.title == "Subject line")
        #expect(r?.body == "Preview text")
    }

    @Test func titleOnly() {
        let r = NotificationMirror.parse(texts: ["Reminder"])
        #expect(r?.title == "Reminder")
        #expect(r?.body == nil)
    }

    /// Each banner once; the opened Notification Center's history is not news, and neither are desktop widgets.
    @Test func onlyNewBannersCount() {
        #expect(NotificationMirror.fresh(["a", "b", "a"], seen: ["b"]) == ["a"])
        #expect(NotificationMirror.fresh(["a", "b", "c", "d"], seen: []) == [])
        #expect(NotificationMirror.isBanner("AXNotificationCenterBanner") && NotificationMirror.isBanner("AXNotificationCenterAlert"))
        #expect(!NotificationMirror.isBanner("AXUnknown") && !NotificationMirror.isBanner(nil))
    }
}
