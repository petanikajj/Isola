import EventKit
import SwiftUI
import Observation

struct ReminderItem: Identifiable, Equatable {
    let id: String
    let title: String
    let due: Date?
    let isOverdue: Bool
    let listColor: Color?
}

@Observable final class RemindersService {
    private(set) var access: AccessState
    private(set) var reminders: [ReminderItem] = []

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var started = false

    init(preferences: Preferences) {
        self.preferences = preferences
        access = AccessState(EKEventStore.authorizationStatus(for: .reminder))
    }

    func start() {
        guard !started else { return }
        started = true
        refreshOnEnable()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: EventStore.shared, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    /// Refreshes when the feature is switched on (and clears when switched off).
    private func refreshOnEnable() {
        withObservationTracking { _ = preferences.isEnabled(.reminders) } onChange: { [weak self] in
            Task { @MainActor in
                await self?.refresh()
                self?.refreshOnEnable()
            }
        }
    }

    func requestAccess() async {
        if access == .denied { Permissions.openPrivacyPane("Privacy_Reminders"); return }
        _ = try? await EventStore.shared.requestFullAccessToReminders()
        await refresh()
    }

    func toggle(_ item: ReminderItem) {
        guard let reminder = EventStore.shared.calendarItem(withIdentifier: item.id) as? EKReminder else { return }
        reminder.isCompleted = true
        do {
            try EventStore.shared.save(reminder, commit: true)
            reminders.removeAll { $0.id == item.id }
        } catch {
            Task { await refresh() }   // show the truth: the reminder is still open
        }
    }

    /// The new reminder's id; nil when nothing was added.
    func add(title: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let list = EventStore.shared.defaultCalendarForNewReminders() else { return nil }
        let reminder = EKReminder(eventStore: EventStore.shared)
        reminder.title = title
        reminder.calendar = list
        reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        do { try EventStore.shared.save(reminder, commit: true) } catch { return nil }
        Task { await refresh() }
        return reminder.calendarItemIdentifier
    }

    /// Not start + 24 h: the days the clocks change are 23 or 25 hours long.
    nonisolated static func endOfToday(now: Date, calendar: Calendar) -> Date {
        let start = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    private func refresh() async {
        guard preferences.isEnabled(.reminders) else { reminders = []; return }
        access = AccessState(EKEventStore.authorizationStatus(for: .reminder))
        guard access == .granted else { reminders = []; return }
        let items = await Self.fetch(EventStore.shared)
        if items != reminders { reminders = items }
    }

    /// Overdue and due-today first (by due date), then undated; future-dated ones are left out.
    nonisolated private static func fetch(_ store: EKEventStore) async -> [ReminderItem] {
        await withCheckedContinuation { continuation in
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            store.fetchReminders(matching: predicate) { found in
                let cal = Calendar.current, now = Date()
                let endOfToday = Self.endOfToday(now: now, calendar: cal)
                let startOfToday = cal.startOfDay(for: now)
                var dated: [ReminderItem] = [], undated: [ReminderItem] = []
                for r in found ?? [] {
                    let comps = r.dueDateComponents
                    let due = comps.flatMap { cal.date(from: $0) }
                    let hasTime = comps?.hour != nil
                    let item = ReminderItem(
                        id: r.calendarItemIdentifier, title: r.title ?? "Untitled", due: due,
                        isOverdue: due.map { hasTime ? $0 < now : $0 < startOfToday } ?? false,
                        listColor: Color(cgColor: r.calendar.cgColor))
                    if let due { if due < endOfToday { dated.append(item) } } else { undated.append(item) }
                }
                dated.sort { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
                continuation.resume(returning: Array((dated + undated).prefix(50)))
            }
        }
    }
}
