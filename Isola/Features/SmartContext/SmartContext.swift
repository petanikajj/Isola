import AppKit

/// What the user is doing right now, read on demand when the island expands.
struct ContextSnapshot: Equatable {
    var bundleID: String?
    var appCategory: String?
    var inCall: Bool
    var isPlaying: Bool
    var meetingNow: Bool

    static let none = ContextSnapshot(bundleID: nil, appCategory: nil, inCall: false, isPlaying: false, meetingNow: false)
}

/// Reorders the island's widgets for what is going on. Pure ordering on top of a one-shot snapshot,
/// so it costs nothing while the island is closed.
enum SmartContext {
    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.brave.Browser", "com.microsoft.edgemac", "com.openai.atlas",
    ]
    private static let mediaCategories: Set<String> = [
        "public.app-category.music", "public.app-category.video", "public.app-category.entertainment",
    ]

    static func snapshot(media: MediaService, calendar: CalendarService, now: Date = .now) -> ContextSnapshot {
        // The island panel does not activate, so the frontmost app is the one the user is working in.
        let app = NSWorkspace.shared.frontmostApplication
        let category = app?.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        return ContextSnapshot(
            bundleID: app?.bundleIdentifier,
            appCategory: category,
            inCall: AudioDevices.defaultInput().map(AudioDevices.isRunningSomewhere) ?? false,
            isPlaying: media.isPlaying,
            meetingNow: meetingNow(calendar.events, at: now))
    }

    /// A timed event with a meeting link that starts within 10 minutes or is running.
    static func meetingNow(_ events: [CalendarItem], at now: Date) -> Bool {
        events.contains { !$0.isAllDay && $0.meetingURL != nil && $0.start.addingTimeInterval(-600) <= now && now <= $0.end }
    }

    /// The island only holds Now Playing and the Shelf: Now Playing leads while something plays or in a media app (not
    /// during a call or meeting), the Shelf leads in a browser, and otherwise the user's own order stands.
    static func order(_ widgets: [Feature], for context: ContextSnapshot) -> [Feature] {
        let inMeeting = context.inCall || context.meetingNow
        let first: Feature
        if !inMeeting, context.isPlaying || mediaCategories.contains(context.appCategory ?? "") {
            first = .media
        } else if browsers.contains(context.bundleID ?? "") {
            first = .shelf
        } else {
            return widgets
        }
        return widgets.filter { $0 == first } + widgets.filter { $0 != first }
    }
}
