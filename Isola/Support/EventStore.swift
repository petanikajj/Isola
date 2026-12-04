import EventKit

/// One store for Calendar and Reminders; EventKit wants a long-lived instance.
enum EventStore {
    static let shared = EKEventStore()
}

enum AccessState { case unknown, granted, denied }

extension AccessState {
    init(_ status: EKAuthorizationStatus) {
        switch status {
        case .fullAccess: self = .granted
        case .notDetermined: self = .unknown
        default: self = .denied
        }
    }
}
