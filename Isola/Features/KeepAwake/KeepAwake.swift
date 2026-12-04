import AppKit
import IOKit.pwr_mgt
import Observation

/// Holds a display-sleep assertion until turned off or the timer runs out.
@Observable final class KeepAwake {
    private(set) var isOn = false
    private(set) var until: Date?

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var assertionID: IOPMAssertionID = 0
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAssertion() }
        }
        // Belt and braces after sleep: if the deadline passed while the lid was closed, stop right away.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, let until = self.until, until <= .now { self.turnOff() }
            }
        }
        observeFeature()
    }

    /// Turning the feature off in Settings hides the widget, so it must also drop the assertion —
    /// otherwise the display could never sleep again with no control left to stop it.
    private func observeFeature() {
        withObservationTracking {
            _ = preferences.isEnabled(.keepAwake)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if !self.preferences.isEnabled(.keepAwake) { self.turnOff() }
                self.observeFeature()
            }
        }
    }

    /// Duration the widget's cup button uses; nil means indefinitely.
    var defaultDuration: TimeInterval? { preferences.keepAwakeDefault }

    func turnOn(for duration: TimeInterval?) {
        releaseAssertion()
        timer?.cancel()
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Isola keep awake" as CFString, &id)
        guard result == kIOReturnSuccess else {
            timer = nil
            isOn = false
            until = nil
            return
        }
        assertionID = id
        isOn = true
        until = duration.map { Date.now.addingTimeInterval($0) }
        if let duration {
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.turnOff()
            }
        }
        postToggle(on: true, duration: duration)
    }

    func turnOff() {
        guard isOn else { return }
        timer?.cancel()
        timer = nil
        releaseAssertion()
        isOn = false
        until = nil
        postToggle(on: false, duration: nil)
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    private func postToggle(on: Bool, duration: TimeInterval?) {
        guard preferences.isEnabled(.keepAwake) else { return }
        let subtitle: String? = on ? (duration.map { "for \(Self.durationText($0))" } ?? "until turned off") : nil
        model.post(IslandActivity(
            id: "awake.toggle", priority: 20, duration: 2,
            kind: .message(symbol: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                           title: on ? "Keep Awake On" : "Keep Awake Off", subtitle: subtitle),
            tint: on ? .yellow : .white, mark: .toggle(on)))
    }

    /// "15 min", "1 h", "1 h 30 min".
    static func durationText(_ seconds: TimeInterval) -> String {
        label(minutes: Int((seconds / 60).rounded()))
    }

    /// "42 min left", "1 h 5 min left". Rounds up, so the last minute still reads as 1 min.
    static func remainingText(_ seconds: TimeInterval) -> String {
        label(minutes: max(1, Int((seconds / 60).rounded(.up)))) + " left"
    }

    private static func label(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}
