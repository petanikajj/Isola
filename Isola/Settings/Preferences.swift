import Foundation
import Observation
import OSLog
import ServiceManagement
import SwiftUI

enum IslandStyle: String, CaseIterable, Identifiable {
    case notch, pill, floating

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notch: "Notch"
        case .pill: "Dynamic Island"
        case .floating: "Floating"
        }
    }

    var summary: String {
        switch self {
        case .notch: "Grows out of the camera notch, as it does today."
        case .pill: "A black pill at the top of the screen, like iPhone."
        case .floating: "A rounded card that floats below the menu bar."
        }
    }
}

enum IslandAnimation: String, CaseIterable, Identifiable {
    case bouncy, smooth, snappy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bouncy: "Dynamic Island"
        case .smooth: "Smooth"
        case .snappy: "Snappy"
        }
    }

    /// Width and height spring separately so the island stretches (gooey) instead of scaling.
    /// Opening: height trails width. Closing: tighter and quicker.
    func morph(opening: Bool) -> (width: Animation, height: Animation) {
        switch (self, opening) {
        case (.bouncy, true): (.spring(duration: 0.5, bounce: 0.3), .spring(duration: 0.56, bounce: 0.24))
        case (.bouncy, false): (.spring(duration: 0.34, bounce: 0.1), .spring(duration: 0.32, bounce: 0.08))
        case (.smooth, true): (.spring(duration: 0.5, bounce: 0.05), .spring(duration: 0.52, bounce: 0.05))
        case (.smooth, false): (.spring(duration: 0.38, bounce: 0), .spring(duration: 0.38, bounce: 0))
        case (.snappy, true): (.spring(duration: 0.3, bounce: 0.15), .spring(duration: 0.32, bounce: 0.15))
        case (.snappy, false): (.spring(duration: 0.24, bounce: 0.05), .spring(duration: 0.24, bounce: 0.05))
        }
    }

    /// Content shows up just after the shape starts growing...
    var contentIn: Animation {
        switch self {
        case .bouncy: .spring(duration: 0.4, bounce: 0.2).delay(0.07)
        case .smooth: .easeOut(duration: 0.3).delay(0.05)
        case .snappy: .easeOut(duration: 0.18)
        }
    }

    /// ...and leaves before it shrinks.
    var contentOut: Animation { .easeOut(duration: self == .snappy ? 0.08 : 0.12) }

    /// Peak scale of the "bloop" when something new arrives.
    var pulseScale: CGFloat {
        switch self {
        case .bouncy: 1.07
        case .smooth: 1.04
        case .snappy: 1.03
        }
    }
}

enum HoverEffect: String, CaseIterable, Identifiable {
    case squish, glow, none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .squish: "Grow slightly"
        case .glow: "Glow"
        case .none: "None"
        }
    }
}

enum HapticEvent: String, CaseIterable, Identifiable {
    case open, hover, close, activity, levelSteps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: "When it opens"
        case .hover: "When the cursor reaches it"
        case .close: "When it closes"
        case .activity: "On new activities"
        case .levelSteps: "Volume & brightness steps"
        }
    }
}

enum IslandTheme: String, CaseIterable, Identifiable {
    case black, albumAccent, glass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .black: "Pure black"
        case .albumAccent: "Album accent"
        case .glass: "Liquid Glass"
        }
    }

    var isAvailable: Bool {
        if self == .glass {
            if #available(macOS 26, *) { return true }
            return false
        }
        return true
    }
}

enum FullscreenBehavior: String, CaseIterable, Identifiable {
    case hide, show, perApp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hide: "Hide"
        case .show: "Show"
        case .perApp: "Show for chosen apps"
        }
    }
}

enum HUDKind: String, CaseIterable, Identifiable {
    case volume, brightness, keyboardBacklight, capsLock, battery, bluetooth, focus, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .keyboardBacklight: "Keyboard Backlight"
        case .capsLock: "Caps Lock"
        case .battery: "Battery"
        case .bluetooth: "Bluetooth Devices"
        case .focus: "Focus"
        case .privacy: "Mic & Camera Indicator"
        }
    }

    var symbol: String {
        switch self {
        case .volume: "speaker.wave.2.fill"
        case .brightness: "sun.max.fill"
        case .keyboardBacklight: "light.max"
        case .capsLock: "capslock.fill"
        case .battery: "battery.100percent"
        case .bluetooth: "headphones"
        case .focus: "moon.fill"
        case .privacy: "video.fill"
        }
    }
}

enum MenuBarItemKind: String, CaseIterable, Identifiable, Codable {
    case cpu, memory, gpu, network, temperature, disk, weather, sports, stocks

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .network: "Network"
        case .temperature: "Temperature"
        case .disk: "Disk"
        case .weather: "Weather"
        case .sports: "Sports"
        case .stocks: "Stocks & Crypto"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .network: "network"
        case .temperature: "thermometer.medium"
        case .disk: "internaldrive"
        case .weather: "cloud.sun"
        case .sports: "sportscourt"
        case .stocks: "chart.line.uptrend.xyaxis"
        }
    }

    var feature: Feature {
        switch self {
        case .cpu, .memory, .gpu, .network, .temperature, .disk: .menuBarStats
        case .weather, .sports, .stocks: .liveInfo
        }
    }
}

enum IslandAlertKind: String, CaseIterable, Identifiable {
    case cpuHog, memoryPressure, lowDisk, highTemperature, rainSoon, scoreChange, priceMove

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpuHog: "An app is hogging the CPU"
        case .memoryPressure: "Memory pressure is high"
        case .lowDisk: "Low disk space"
        case .highTemperature: "Your Mac is hot"
        case .rainSoon: "Rain is coming soon"
        case .scoreChange: "Favorite team scores"
        case .priceMove: "Big price moves (5%+)"
        }
    }

    var feature: Feature {
        switch self {
        case .cpuHog, .memoryPressure, .lowDisk, .highTemperature: .menuBarStats
        case .rainSoon, .scoreChange, .priceMove: .liveInfo
        }
    }
}

enum TemperatureUnit: String, CaseIterable, Identifiable {
    case celsius, fahrenheit

    var id: String { rawValue }
    var symbol: String { self == .celsius ? "°C" : "°F" }
}

struct WeatherPlace: Codable, Equatable, Hashable {
    var name: String
    var latitude: Double
    var longitude: Double
}

@Observable
final class Preferences {
    static let shared = Preferences()

    private static let log = Logger(subsystem: "app.isola", category: "preferences")

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var syncingLaunchAtLogin = false

    var openOnHover: Bool { didSet { defaults.set(openOnHover, forKey: "isola.openOnHover") } }
    var openOnClick: Bool { didSet { defaults.set(openOnClick, forKey: "isola.openOnClick") } }
    var swipeGestures: Bool { didSet { defaults.set(swipeGestures, forKey: "isola.swipeGestures") } }
    var downloadsToShelf: Bool { didSet { defaults.set(downloadsToShelf, forKey: "isola.downloadsToShelf") } }
    var checkForUpdates: Bool { didSet { defaults.set(checkForUpdates, forKey: "isola.checkForUpdates") } }
    var hoverDelay: Double { didSet { defaults.set(hoverDelay, forKey: "isola.hoverDelay") } }
    var theme: IslandTheme { didSet { defaults.set(theme.rawValue, forKey: "isola.theme") } }
    var fullscreenBehavior: FullscreenBehavior {
        didSet { defaults.set(fullscreenBehavior.rawValue, forKey: "isola.fullscreenBehavior") }
    }
    var fullscreenAllowedBundleIDs: [String] {
        didSet { defaults.set(fullscreenAllowedBundleIDs, forKey: "isola.fullscreenAllowedBundleIDs") }
    }
    var enabledFeatures: Set<Feature> {
        didSet { defaults.set(enabledFeatures.map(\.rawValue).sorted(), forKey: "isola.enabledFeatures") }
    }
    var widgetOrder: [Feature] {
        didSet { defaults.set(widgetOrder.map(\.rawValue), forKey: "isola.widgetOrder") }
    }
    var enabledHUDs: Set<HUDKind> {
        didSet { defaults.set(enabledHUDs.map(\.rawValue).sorted(), forKey: "isola.enabledHUDs") }
    }
    var islandStyle: IslandStyle {
        didSet { defaults.set(islandStyle.rawValue, forKey: "isola.islandStyle") }
    }
    var islandAnimation: IslandAnimation {
        didSet { defaults.set(islandAnimation.rawValue, forKey: "isola.islandAnimation") }
    }
    var hoverEffect: HoverEffect {
        didSet { defaults.set(hoverEffect.rawValue, forKey: "isola.hoverEffect") }
    }
    var hapticEvents: Set<HapticEvent> {
        didSet { defaults.set(hapticEvents.map(\.rawValue).sorted(), forKey: "isola.hapticEvents") }
    }
    var replaceSystemHUD: Bool { didSet { defaults.set(replaceSystemHUD, forKey: "isola.replaceSystemHUD") } }
    var realAudioVisualizer: Bool {
        didSet { defaults.set(realAudioVisualizer, forKey: "isola.realAudioVisualizer") }
    }
    /// The open island: the Shelf on the left and Now Playing on the right, or the other way round.
    var shelfOnLeft: Bool {
        didSet { defaults.set(shelfOnLeft, forKey: "isola.shelfOnLeft") }
    }
    /// AirPods/Beats connecting show a battery circle and the model beside the notch instead of the plain peek (key kept from the 3D days).
    var airPods3D: Bool { didSet { defaults.set(airPods3D, forKey: "isola.airPods3D") } }
    static let clipboardLimits = [25, 50, 100, 200]
    var clipboardLimit: Int { didSet { defaults.set(clipboardLimit, forKey: "isola.clipboardLimit") } }
    /// nil = until turned off; stored as seconds, 0 meaning nil.
    var keepAwakeDefault: TimeInterval? {
        didSet { defaults.set(keepAwakeDefault ?? 0, forKey: "isola.keepAwakeDefault") }
    }
    var menuBarItems: Set<MenuBarItemKind> {
        didSet { defaults.set(menuBarItems.map(\.rawValue).sorted(), forKey: "isola.menuBarItems") }
    }
    var islandAlerts: Set<IslandAlertKind> {
        didSet { defaults.set(islandAlerts.map(\.rawValue).sorted(), forKey: "isola.islandAlerts") }
    }
    var temperatureUnit: TemperatureUnit {
        didSet { defaults.set(temperatureUnit.rawValue, forKey: "isola.temperatureUnit") }
    }
    /// Weather follows the Mac's location (WeatherLocator fills in `locatedPlace`); off = the chosen city, `weatherPlace`.
    var weatherUsesLocation: Bool { didSet { defaults.set(weatherUsesLocation, forKey: "isola.weatherUsesLocation") } }
    var weatherPlace: WeatherPlace? {
        didSet { defaults.set(weatherPlace.flatMap { try? JSONEncoder().encode($0) }, forKey: "isola.weatherPlace") }
    }
    var locatedPlace: WeatherPlace? {
        didSet { defaults.set(locatedPlace.flatMap { try? JSONEncoder().encode($0) }, forKey: "isola.locatedPlace") }
    }
    /// The place the weather is for. Until the first fix that is the stored city, so nothing goes blank.
    var shownWeatherPlace: WeatherPlace? { weatherUsesLocation ? locatedPlace ?? weatherPlace : weatherPlace }
    /// ESPN "sport/league" paths, e.g. "soccer/eng.1".
    var sportsLeagues: [String] { didSet { defaults.set(sportsLeagues, forKey: "isola.sportsLeagues") } }
    var favoriteTeams: [String] { didSet { defaults.set(favoriteTeams, forKey: "isola.favoriteTeams") } }
    /// Yahoo Finance symbols.
    var watchlist: [String] { didSet { defaults.set(watchlist, forKey: "isola.watchlist") } }
    static let focusLengths = [15, 25, 45, 60]
    static let breakLengths = [5, 10, 15]
    var focusMinutes: Int { didSet { defaults.set(focusMinutes, forKey: "isola.focusMinutes") } }
    var breakMinutes: Int { didSet { defaults.set(breakMinutes, forKey: "isola.breakMinutes") } }
    /// Bundle ids of apps Focus Coach nudges about.
    var focusDistractions: [String] { didSet { defaults.set(focusDistractions, forKey: "isola.focusDistractions") } }
    static let translateLanguages = ["en", "es", "fr", "de", "it", "pt", "nl", "sv", "pl", "uk", "ru", "tr",
                                     "ar", "hi", "ja", "ko", "zh-Hans", "zh-Hant"]
    /// BCP-47 code the Translate widget translates into.
    var translateTarget: String { didSet { defaults.set(translateTarget, forKey: "isola.translateTarget") } }
    /// GitHub "owner/repo" names watched for CI results.
    var devRepos: [String] { didSet { defaults.set(devRepos, forKey: "isola.devRepos") } }
    var launchAtLogin: Bool {
        didSet {
            guard !syncingLaunchAtLogin, launchAtLogin != oldValue else { return }
            let service = SMAppService.mainApp
            do {
                if launchAtLogin {
                    if service.status != .enabled { try service.register() }
                    defaults.set(Bundle.main.bundlePath, forKey: "isola.loginItemPath")
                } else if service.status == .enabled {
                    try service.unregister()
                }
            } catch {
                Self.log.error("Launch at login failed: \(error.localizedDescription)")
            }
            // Switched off by the user in System Settings earlier: only they can allow it again, there.
            if launchAtLogin, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            syncLaunchAtLogin()
        }
    }

    /// A login item opens the copy of Isola that registered it. After a move (from Downloads into Applications,
    /// or a new build installed elsewhere), register again so login opens this copy.
    func followMovedApp() {
        let path = Bundle.main.bundlePath
        let service = SMAppService.mainApp
        guard service.status == .enabled, defaults.string(forKey: "isola.loginItemPath") != path else { return }
        do {
            try service.unregister()
            try service.register()
            defaults.set(path, forKey: "isola.loginItemPath")
        } catch {
            Self.log.error("Moving the login item failed: \(error.localizedDescription)")
        }
    }

    /// Login Items can also be changed in System Settings, so this re-reads what macOS says.
    func syncLaunchAtLogin() {
        let actual = SMAppService.mainApp.status == .enabled
        guard actual != launchAtLogin else { return }
        syncingLaunchAtLogin = true
        launchAtLogin = actual
        syncingLaunchAtLogin = false
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        openOnHover = defaults.object(forKey: "isola.openOnHover") as? Bool ?? true
        openOnClick = defaults.object(forKey: "isola.openOnClick") as? Bool ?? true
        swipeGestures = defaults.object(forKey: "isola.swipeGestures") as? Bool ?? false
        downloadsToShelf = defaults.object(forKey: "isola.downloadsToShelf") as? Bool ?? true
        checkForUpdates = defaults.object(forKey: "isola.checkForUpdates") as? Bool ?? true
        hoverDelay = min(max(defaults.object(forKey: "isola.hoverDelay") as? Double ?? 0.15, 0), 1)
        theme = defaults.string(forKey: "isola.theme").flatMap(IslandTheme.init) ?? .black
        fullscreenBehavior = defaults.string(forKey: "isola.fullscreenBehavior").flatMap(FullscreenBehavior.init) ?? .hide
        fullscreenAllowedBundleIDs = defaults.stringArray(forKey: "isola.fullscreenAllowedBundleIDs") ?? []

        if let raw = defaults.stringArray(forKey: "isola.enabledFeatures") {
            var stored = Set(raw.compactMap(Feature.init))
            // Default-on features added since the list was stored start on once; after that the user's choice sticks.
            // Before this key existed every feature but Mac Care had been seen.
            let seen = defaults.stringArray(forKey: "isola.seenFeatures")
                ?? Feature.allCases.map(\.rawValue).filter { $0 != Feature.macCare.rawValue }
            let added = Feature.allCases.filter { $0.enabledByDefault && !seen.contains($0.rawValue) }
            if !added.isEmpty {
                stored.formUnion(added)
                defaults.set(stored.map(\.rawValue).sorted(), forKey: "isola.enabledFeatures")   // no didSet in init
            }
            enabledFeatures = stored
        } else {
            enabledFeatures = Set(Feature.allCases.filter(\.enabledByDefault))
        }
        defaults.set(Feature.allCases.map(\.rawValue), forKey: "isola.seenFeatures")

        // Keep stored order, drop unknowns/duplicates, append newly added widgets.
        var order: [Feature] = []
        // Quick Notes was removed; the Usage tab takes its slot.
        let stored = (defaults.stringArray(forKey: "isola.widgetOrder") ?? []).map { $0 == "notes" ? Feature.menuBarStats.rawValue : $0 }
        for feature in stored.compactMap(Feature.init)
        where feature.hasWidget && !order.contains(feature) {
            order.append(feature)
        }
        for feature in Feature.allCases where feature.hasWidget && !order.contains(feature) {
            order.append(feature)
        }
        widgetOrder = order

        // A stored list (even an empty one) wins; unknown raw values are dropped.
        let hudValues = defaults.stringArray(forKey: "isola.enabledHUDs") ?? HUDKind.allCases.map(\.rawValue)
        enabledHUDs = Set(hudValues.compactMap(HUDKind.init))
        islandStyle = defaults.string(forKey: "isola.islandStyle").flatMap(IslandStyle.init) ?? .notch
        islandAnimation = defaults.string(forKey: "isola.islandAnimation").flatMap(IslandAnimation.init) ?? .bouncy
        hoverEffect = defaults.string(forKey: "isola.hoverEffect").flatMap(HoverEffect.init) ?? .squish
        let hapticValues = defaults.stringArray(forKey: "isola.hapticEvents") ?? [HapticEvent.open.rawValue]
        hapticEvents = Set(hapticValues.compactMap(HapticEvent.init))
        replaceSystemHUD = defaults.object(forKey: "isola.replaceSystemHUD") as? Bool ?? true
        realAudioVisualizer = defaults.object(forKey: "isola.realAudioVisualizer") as? Bool ?? false
        shelfOnLeft = defaults.object(forKey: "isola.shelfOnLeft") as? Bool ?? false
        airPods3D = defaults.object(forKey: "isola.airPods3D") as? Bool ?? true

        let limit = defaults.object(forKey: "isola.clipboardLimit") as? Int ?? 50
        clipboardLimit = Self.clipboardLimits.contains(limit) ? limit : 50
        let awake = defaults.object(forKey: "isola.keepAwakeDefault") as? Double ?? 3600
        keepAwakeDefault = awake > 0 ? awake : nil

        // None by default: CPU, memory, temperature and weather live in the Isola panel (Usage and Weather tabs),
        // and the space beside the notch is tight. Each can still be added under Settings → Menu Bar.
        menuBarItems = Set((defaults.stringArray(forKey: "isola.menuBarItems") ?? [])
            .compactMap(MenuBarItemKind.init))
        islandAlerts = Set((defaults.stringArray(forKey: "isola.islandAlerts") ?? IslandAlertKind.allCases.map(\.rawValue))
            .compactMap(IslandAlertKind.init))
        temperatureUnit = defaults.string(forKey: "isola.temperatureUnit").flatMap(TemperatureUnit.init) ?? .celsius
        weatherUsesLocation = defaults.object(forKey: "isola.weatherUsesLocation") as? Bool ?? true
        weatherPlace = defaults.data(forKey: "isola.weatherPlace").flatMap { try? JSONDecoder().decode(WeatherPlace.self, from: $0) }
        locatedPlace = defaults.data(forKey: "isola.locatedPlace").flatMap { try? JSONDecoder().decode(WeatherPlace.self, from: $0) }
        sportsLeagues = defaults.stringArray(forKey: "isola.sportsLeagues") ?? []
        favoriteTeams = defaults.stringArray(forKey: "isola.favoriteTeams") ?? []
        watchlist = defaults.stringArray(forKey: "isola.watchlist") ?? []

        let focus = defaults.object(forKey: "isola.focusMinutes") as? Int ?? 25
        focusMinutes = Self.focusLengths.contains(focus) ? focus : 25
        let rest = defaults.object(forKey: "isola.breakMinutes") as? Int ?? 5
        breakMinutes = Self.breakLengths.contains(rest) ? rest : 5
        focusDistractions = defaults.stringArray(forKey: "isola.focusDistractions") ?? []
        // Chinese is listed by script ("zh-Hans"); every other language by its code alone.
        let own = Locale.current.language, code = own.languageCode?.identifier ?? "en"
        let target = defaults.string(forKey: "isola.translateTarget")
            ?? (code == "zh" ? "zh-\(own.script?.identifier ?? "Hans")" : code)
        translateTarget = Self.translateLanguages.contains(target) ? target : "en"
        devRepos = defaults.stringArray(forKey: "isola.devRepos") ?? []

        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func isEnabled(_ feature: Feature) -> Bool {
        enabledFeatures.contains(feature) && feature.isAvailable
    }

    var visibleWidgets: [Feature] { widgetOrder.filter(isEnabled) }

    func showsMenuBarItem(_ kind: MenuBarItemKind) -> Bool {
        isEnabled(kind.feature) && menuBarItems.contains(kind)
    }

    func alertEnabled(_ kind: IslandAlertKind) -> Bool { islandAlerts.contains(kind) }

    /// Whether anything could set the alert off; its switch is dimmed otherwise.
    func alertAvailable(_ kind: IslandAlertKind) -> Bool {
        guard isEnabled(kind.feature) else { return false }
        return switch kind {
        case .scoreChange: !sportsLeagues.isEmpty && !favoriteTeams.isEmpty
        case .priceMove: !watchlist.isEmpty
        default: true
        }
    }

    func setEnabled(_ feature: Feature, _ on: Bool) {
        if on { enabledFeatures.insert(feature) } else { enabledFeatures.remove(feature) }
    }
}
