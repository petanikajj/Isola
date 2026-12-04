import AppKit
import ApplicationServices
import AVFoundation
import CoreBluetooth
import EventKit

enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        // Literal key: the kAXTrustedCheckOptionPrompt global is not concurrency-safe under Swift 6.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Focus assertions live in a TCC-protected folder; readable only with Full Disk Access.
    static var fullDiskAccess: Bool {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/DoNotDisturb/DB/Assertions.json")
        // access(2)/isReadableFile only checks POSIX bits; actually opening the file is what TCC gates.
        let fd = open(file.path, O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// nil = not asked yet.
    static var calendar: Bool? { eventKit(.event) }
    static var reminders: Bool? { eventKit(.reminder) }

    private static func eventKit(_ type: EKEntityType) -> Bool? {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: true
        case .notDetermined: nil
        default: false
        }
    }

    static var camera: Bool? {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: nil
        default: false
        }
    }

    private static var bluetooth: CBCentralManager?

    /// Creating a central is what shows macOS's Bluetooth prompt.
    static func requestBluetooth() { bluetooth = CBCentralManager(delegate: nil, queue: nil) }

    static func openPrivacyPane(_ anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}
