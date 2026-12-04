import AppKit

enum Haptics {
    /// Plays the trackpad pattern for `event`, only if the user enabled it in Settings.
    static func play(_ event: HapticEvent, _ preferences: Preferences) {
        guard preferences.hapticEvents.contains(event) else { return }
        let pattern: NSHapticFeedbackManager.FeedbackPattern = switch event {
        case .open: .levelChange
        case .hover, .close, .levelSteps: .alignment
        case .activity: .generic
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
