import EventKit
import SwiftUI
import Observation

struct CalendarItem: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color?
    let meetingURL: URL?
    /// EventKit's id; every occurrence of a recurring event shares it, so `id` adds the start.
    var eventIdentifier: String? = nil

    /// "All day" or the time, with the weekday when it doesn't start today.
    func when(now: Date, calendar: Calendar = .current) -> String {
        let today = calendar.isDate(start, inSameDayAs: now)
        // An all-day event that began earlier is on today.
        if isAllDay { return today || start < now ? "All day" : start.formatted(.dateTime.weekday(.abbreviated)) }
        let time = Date.FormatStyle.dateTime.hour().minute()
        return start.formatted(today ? time : time.weekday(.abbreviated))
    }
}

enum MeetingLink {
    /// Allowed host (or any subdomain of it) and, where needed, the paths its meeting links start with.
    private static let hosts: [(host: String, paths: [String])] = [
        ("zoom.us", ["/j/", "/my/", "/w/", "/s/"]), ("meet.google.com", []), ("teams.microsoft.com", ["/l/meetup-join", "/meet/"]),
        ("teams.live.com", []), ("webex.com", []), ("facetime.apple.com", []), ("whereby.com", []), ("around.co", [])]
    private static let urlPattern = try! Regex(#"(?:https?|zoommtg)://[^\s<>"')\]]+"#)

    /// First meeting URL in `text`, if any.
    static func find(in text: String) -> URL? {
        for match in text.matches(of: urlPattern) {
            let raw = String(text[match.range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
            if let url = URL(string: raw), isMeeting(url) { return url }
        }
        return nil
    }

    private static func isMeeting(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let scheme = url.scheme?.lowercased()
        return hosts.contains { allowed in
            (host == allowed.host || host.hasSuffix("." + allowed.host))
                && (scheme == "zoommtg" || allowed.paths.isEmpty
                    || allowed.paths.contains(where: url.path.lowercased().hasPrefix))
        }
    }
}

@Observable final class CalendarService {
    nonisolated enum AlertPhase: Equatable { case soon, now }
    struct AlertPlan: Equatable { let date: Date; let eventID: String; let phase: AlertPhase }

    private(set) var access: AccessState
    private(set) var events: [CalendarItem] = []

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var started = false
    @ObservationIgnored private var alertTask: Task<Void, Never>?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
        access = AccessState(EKEventStore.authorizationStatus(for: .event))
    }

    func start() {
        guard !started else { return }
        started = true
        refreshOnEnable()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: EventStore.shared, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    /// Refreshes when the feature is switched on (and clears when switched off).
    private func refreshOnEnable() {
        withObservationTracking { _ = preferences.isEnabled(.calendar) } onChange: { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.refreshOnEnable()
            }
        }
    }

    func requestAccess() async {
        if access == .denied { Permissions.openPrivacyPane("Privacy_Calendars"); return }
        _ = try? await EventStore.shared.requestFullAccessToEvents()
        refresh()
    }

    func join(_ item: CalendarItem) {
        if let url = item.meetingURL { NSWorkspace.shared.open(url) }
    }

    func open(_ item: CalendarItem) {
        // Best effort: Calendar.app's show-event scheme.
        if let id = item.eventIdentifier, let url = URL(string: "ical://ekevent/\(id)?method=show&options=more") { NSWorkspace.shared.open(url) }
    }

    private func refresh() {
        guard preferences.isEnabled(.calendar) else { events = []; replan(); return }
        access = AccessState(EKEventStore.authorizationStatus(for: .event))
        guard access == .granted else { events = []; replan(); return }
        let store = EventStore.shared
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
        let accepted = store.events(matching: predicate)
            .filter { event in
                event.status != .canceled && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            }
            .sorted { $0.startDate < $1.startDate }
        // Timed events first: all-day ones start at midnight and would otherwise fill the widget's three
        // rows (and the cap) with birthdays and holidays, hiding the next meeting and its alerts.
        let timed = accepted.filter { !$0.isAllDay }.prefix(8)
        let allDay = accepted.filter(\.isAllDay).prefix(3)
        let items = (timed + allDay)
            .map { event in
                let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
                return CalendarItem(
                    id: "\(event.eventIdentifier ?? UUID().uuidString)@\(event.startDate.timeIntervalSince1970)",
                    title: event.title ?? "Untitled",
                    start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                    color: event.calendar.map { Color(cgColor: $0.cgColor) },
                    meetingURL: text.lazy.compactMap(MeetingLink.find(in:)).first, eventIdentifier: event.eventIdentifier)
            }
        if Array(items) != events { events = Array(items) }
        replan()
    }

    // MARK: Alerts

    /// Everything due at the earliest future boundary (5 min before start, or start) among timed events.
    nonisolated static func nextAlerts(events: [CalendarItem], now: Date) -> [AlertPlan] {
        let coming = events.filter { !$0.isAllDay }
            .flatMap { [AlertPlan(date: $0.start.addingTimeInterval(-300), eventID: $0.id, phase: .soon),
                        AlertPlan(date: $0.start, eventID: $0.id, phase: .now)] }
            .filter { $0.date > now }
        guard let date = coming.map(\.date).min() else { return [] }
        // "Now" is posted last, so it ends up on top of another event's "in 5 min".
        return coming.filter { $0.date == date }.sorted { $0.phase == .soon && $1.phase == .now }
    }

    // One sleeping task aimed at the next boundary; re-planned on every refresh.
    private func replan() {
        alertTask?.cancel()
        let plans = Self.nextAlerts(events: events, now: .now)
        guard let date = plans.first?.date else { return }
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
            guard !Task.isCancelled, let self else { return }
            plans.forEach(fire)
            replan()
        }
    }

    private func fire(_ plan: AlertPlan) {
        // Skip stale alerts (e.g. the Mac slept through the boundary).
        guard preferences.isEnabled(.calendar), Date().timeIntervalSince(plan.date) < 60,
              let item = events.first(where: { $0.id == plan.eventID }) else { return }
        model.post(IslandActivity(id: "calendar.\(plan.eventID)", priority: 25, duration: 60,
                                  kind: .message(symbol: "calendar", title: item.title,
                                                 subtitle: plan.phase == .soon ? "in 5 min" : "now"),
                                  tint: .accent, mark: .symbol(plan.phase == .soon ? "clock.fill" : "bell.fill")))
    }
}
