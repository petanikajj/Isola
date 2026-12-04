import AppKit
import Observation

@Observable final class FocusCoach {
    enum Phase: String { case idle, focus, breakTime }

    struct Stats: Codable, Equatable {
        var day: Date
        var focusSeconds: TimeInterval = 0
        var sessions = 0
    }

    private(set) var phase: Phase = .idle
    private(set) var endsAt: Date?
    private(set) var pausedRemaining: TimeInterval?
    var focusMinutes: Int { preferences.focusMinutes }
    var isPaused: Bool { pausedRemaining != nil }

    private var stats: Stats
    var todayFocusSeconds: TimeInterval { Self.rolled(stats, now: .now).focusSeconds }
    var todaySessions: Int { Self.rolled(stats, now: .now).sessions }

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var total: TimeInterval = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var nudgeTask: Task<Void, Never>?
    @ObservationIgnored private var lastNudge: [String: Date] = [:]

    init(model: IslandModel, preferences: Preferences, directory: URL? = nil) {
        self.model = model
        self.preferences = preferences
        let dir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Isola", isDirectory: true)
        fileURL = dir.appendingPathComponent("focus.json")
        stats = JSONFile.load(Stats.self, from: fileURL).map { Self.rolled($0, now: .now) }
            ?? Stats(day: Calendar.current.startOfDay(for: .now))
        // A closed lid isn't focus time: pause, so neither the timer nor the frontmost app gets the credit.
        // A break goes on: that's what the lid was closed for.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .focus { self?.pause() } }
        }
        // Quitting mid-session still credits the time so far.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        stopWhenDisabled()
    }

    private func stopWhenDisabled() {
        withObservationTracking { _ = preferences.isEnabled(.focusCoach) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if !self.preferences.isEnabled(.focusCoach) { self.stop() }
                self.stopWhenDisabled()
            }
        }
    }

    // MARK: Pure helpers

    static func remaining(endsAt: Date?, paused: TimeInterval?, now: Date) -> TimeInterval {
        if let paused { return paused }
        guard let endsAt else { return 0 }
        return max(0, endsAt.timeIntervalSince(now))
    }

    static func progress(remaining: TimeInterval, total: TimeInterval) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, 1 - remaining / total))
    }

    /// Fresh stats when the calendar day changed.
    static func rolled(_ stats: Stats, now: Date, calendar: Calendar = .current) -> Stats {
        calendar.isDate(stats.day, inSameDayAs: now) ? stats : Stats(day: calendar.startOfDay(for: now))
    }

    /// How long an app may stay in front before its nudge: a minute, and at least 5 since its last one.
    static func nudgeDelay(last: Date?, now: Date) -> TimeInterval {
        max(60, last.map { 300 - now.timeIntervalSince($0) } ?? 0)
    }

    // MARK: Controls

    func remaining(at date: Date) -> TimeInterval { Self.remaining(endsAt: endsAt, paused: pausedRemaining, now: date) }
    func progress(at date: Date) -> Double { Self.progress(remaining: remaining(at: date), total: total) }

    func start() {
        guard phase == .idle else { return }
        begin(.focus, minutes: preferences.focusMinutes)
    }

    func pause() {
        guard phase != .idle, !isPaused else { return }
        pausedRemaining = remaining(at: .now)
        endsAt = nil
        timer?.cancel()
        stopTracking()
    }

    func resume() {
        guard let left = pausedRemaining else { return }
        pausedRemaining = nil
        endsAt = Date().addingTimeInterval(left)
        plan()
        if phase == .focus { startTracking() }
    }

    func stop() {
        leave()
        phase = .idle
        endsAt = nil
        pausedRemaining = nil
        timer?.cancel()
    }

    func skip() {
        switch phase {
        case .idle: break
        case .focus:
            leave()
            begin(.breakTime, minutes: preferences.breakMinutes)
        case .breakTime: stop()
        }
    }

    // MARK: Phases

    private func begin(_ next: Phase, minutes: Int) {
        guard minutes > 0 else { stop(); return }
        phase = next
        total = TimeInterval(minutes * 60)
        pausedRemaining = nil
        endsAt = Date().addingTimeInterval(total)
        plan()
        if next == .focus { startTracking() }
    }

    /// Credits the focused time so far (not a session) and stops app tracking. No-op outside focus.
    private func leave() {
        guard phase == .focus else { return }
        let focused = total - remaining(at: .now)
        stopTracking()
        var s = Self.rolled(stats, now: .now)
        s.focusSeconds += max(0, focused)
        s.day = .now   // not midnight, which is yesterday in a time zone further west
        stats = s
        save()
    }

    // One task sleeping until endsAt; nothing runs while idle or paused.
    private func plan() {
        timer?.cancel()
        guard let endsAt else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, endsAt.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.phaseEnded()
        }
    }

    private func phaseEnded() {
        if phase == .focus {
            leave()
            stats.sessions += 1
            save()
            let n = preferences.breakMinutes
            post("focus.phase", priority: 30, duration: 6, symbol: "cup.and.saucer.fill", title: "Focus done",
                 subtitle: "Take \(n) min", tint: .green, mark: .check)
            begin(.breakTime, minutes: n)
        } else {
            post("focus.phase", priority: 30, duration: 6, symbol: "timer", title: "Break over",
                 subtitle: "Ready for another?", tint: .orange, mark: .symbol("play.fill"))
            stop()
        }
    }

    private func post(_ id: String, priority: Int, duration: TimeInterval, symbol: String, title: String,
                      subtitle: String, tint: ActivityTint, mark: PopupMark) {
        guard preferences.isEnabled(.focusCoach) else { return }
        model.post(IslandActivity(id: id, priority: priority, duration: duration,
                                  kind: .message(symbol: symbol, title: title, subtitle: subtitle), tint: tint, mark: mark))
    }

    // MARK: Distraction nudges

    private func startTracking() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        }
        activated(NSWorkspace.shared.frontmostApplication)
    }

    private func stopTracking() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        nudgeTask?.cancel()
    }

    private func activated(_ app: NSRunningApplication?) {
        nudgeTask?.cancel()
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        let name = app.localizedName ?? app.bundleIdentifier ?? "App"
        guard let id = app.bundleIdentifier, preferences.focusDistractions.contains(id) else { return }
        let delay = Self.nudgeDelay(last: lastNudge[id], now: .now)
        nudgeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, phase == .focus, !isPaused,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
            lastNudge[id] = .now
            post("focus.nudge", priority: 25, duration: 5, symbol: "eye", title: "Back to focus?",
                 subtitle: name, tint: .orange, mark: app.bundleURL.map { .app($0.path) } ?? .alert)
        }
    }

    private func save() {
        JSONFile.save(stats, to: fileURL)
    }
}
