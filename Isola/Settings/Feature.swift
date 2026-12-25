import Foundation

enum Feature: String, CaseIterable, Identifiable, Codable {
    case media, systemHUD, shelf, notifications, calendar, reminders, menuBarStats, clipboard, keepAwake, cameraMirror,
         liveInfo, ai, devActivities, notchShare, smartContext, focusCoach, translate, macCare, downloads, appVolume, windowSnap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: "Now Playing"
        case .systemHUD: "System HUDs"
        case .shelf: "File Shelf"
        case .notifications: "Notifications"
        case .calendar: "Calendar"
        case .reminders: "Reminders"
        case .clipboard: "Clipboard History"
        case .keepAwake: "Keep Awake"
        case .cameraMirror: "Camera Mirror"
        case .menuBarStats: "System Stats"
        case .liveInfo: "Weather, Sports & Stocks"
        case .ai: "On-device AI"
        case .devActivities: "Developer Activities"
        case .notchShare: "Notch-to-Notch Sharing"
        case .smartContext: "Smart Context"
        case .focusCoach: "Focus Coach"
        case .translate: "Translate & Define"
        case .macCare: "Mac Care"
        case .downloads: "Downloads"
        case .appVolume: "App Volume"
        case .windowSnap: "Window Snapping"
        }
    }

    var symbol: String {
        switch self {
        case .media: "music.note"
        case .systemHUD: "speaker.wave.2.fill"
        case .shelf: "tray.full.fill"
        case .notifications: "bell.badge.fill"
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .clipboard: "doc.on.clipboard"
        case .keepAwake: "cup.and.saucer.fill"
        case .cameraMirror: "camera.fill"
        case .menuBarStats: "cpu"
        case .liveInfo: "cloud.sun.fill"
        case .ai: "sparkles"
        case .devActivities: "hammer.fill"
        case .notchShare: "dot.radiowaves.left.and.right"
        case .smartContext: "wand.and.stars"
        case .focusCoach: "timer"
        case .translate: "character.book.closed.fill"
        case .macCare: "wand.and.sparkles"
        case .downloads: "arrow.down.circle.fill"
        case .appVolume: "slider.vertical.3"
        case .windowSnap: "rectangle.split.2x1.fill"
        }
    }

    var summary: String {
        switch self {
        case .media: "Track info, artwork and playback controls for the current song."
        case .systemHUD: "Volume, brightness, battery, Bluetooth, Focus and mic/camera popups in the notch."
        case .shelf: "Drop files on the notch to park them, then drag them out anywhere."
        case .notifications: "Mirrors notification banners in the island."
        case .calendar: "Your next events at a glance."
        case .reminders: "See and complete reminders without leaving your app."
        case .clipboard: "Re-copy anything you copied recently."
        case .keepAwake: "Prevent your Mac from sleeping with one click."
        case .cameraMirror: "A quick mirror to check yourself before a call."
        case .menuBarStats: "Usage in the panel, menu bar items, and CPU, memory, disk and heat alerts."
        case .liveInfo: "The panel's Weather tab, menu bar items, and rain, score and price alerts."
        case .ai: "Select text and press ⌃⌥A to ask Apple's on-device model about it."
        case .devActivities: "Claude Code, terminal commands, GitHub CI, servers."
        case .notchShare: "Send files to your other Macs on the same network."
        case .smartContext: "Puts Now Playing or the Shelf first, depending on what you're doing."
        case .focusCoach: "Focus sessions with break reminders and gentle nudges."
        case .translate: "Select text and press ⌃⌥D to translate or define it."
        case .macCare: "Keyboard cleaning mode, app uninstaller and cleanup."
        case .downloads: "Safari downloads in the island; finished files land on the Shelf."
        case .appVolume: "A volume slider and mute button for each app playing sound."
        case .windowSnap: "Drag a window into the notch and pick where it goes on the screen."
        }
    }

    var isExperimental: Bool { self == .notifications }

    var enabledByDefault: Bool {
        switch self {
        case .media, .systemHUD, .shelf, .calendar, .reminders, .keepAwake,
             .menuBarStats, .liveInfo, .macCare: true
        default: false
        }
    }

    var isAvailable: Bool {
        guard self == .ai else { return true }
        #if arch(arm64)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    var hasWidget: Bool {
        switch self {
        case .media, .shelf, .calendar, .reminders, .clipboard, .keepAwake, .cameraMirror,
             .ai, .focusCoach, .translate, .devActivities, .macCare, .appVolume,
             .liveInfo, .menuBarStats: true   // the panel's Weather and Usage tabs
        default: false
        }
    }

    /// Widgets shown in the island; every other widget opens from the Isola menu bar icon.
    var livesInIsland: Bool { self == .media || self == .shelf }
}
