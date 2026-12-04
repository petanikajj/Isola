import AppKit
import Testing
import Foundation
@testable import Isola

@MainActor
final class MenuBarPreferencesTests {
    private let box = DefaultsBox()
    private func makeDefaults() -> UserDefaults { box.make() }

    @Test func defaults() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.menuBarItems.isEmpty)   // all of them live in the panel's Usage and Weather tabs
        #expect(p.weatherUsesLocation)
        #expect(p.islandAlerts == Set(IslandAlertKind.allCases))
        #expect(p.temperatureUnit == .celsius)
        #expect(p.weatherPlace == nil)
        #expect(p.sportsLeagues.isEmpty)
        #expect(p.favoriteTeams.isEmpty)
        #expect(p.watchlist.isEmpty)
    }

    /// Quick Notes was removed: a stored widget order hands its slot to the Usage tab.
    @Test func notesSlotGoesToUsage() {
        let d = makeDefaults()
        d.set(["media", "shelf", "calendar", "notes", "clipboard", "menuBarStats"], forKey: "isola.widgetOrder")
        let order = Preferences(defaults: d).widgetOrder
        #expect(Array(order.prefix(5)) == [.media, .shelf, .calendar, .menuBarStats, .clipboard])
        #expect(order.filter { $0 == .menuBarStats }.count == 1)
    }

    @Test func roundTrip() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        p.menuBarItems = [.gpu, .stocks]
        p.islandAlerts = [.lowDisk]
        p.temperatureUnit = .fahrenheit
        p.sportsLeagues = ["soccer/eng.1"]
        p.favoriteTeams = ["Arsenal"]
        p.watchlist = ["^GSPC", "AAPL"]
        let q = Preferences(defaults: d)
        #expect(q.menuBarItems == [.gpu, .stocks])
        #expect(q.islandAlerts == [.lowDisk])
        #expect(q.temperatureUnit == .fahrenheit)
        #expect(q.sportsLeagues == ["soccer/eng.1"])
        #expect(q.favoriteTeams == ["Arsenal"])
        #expect(q.watchlist == ["^GSPC", "AAPL"])
    }

    @Test func emptySelectionsStayEmpty() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        p.menuBarItems = []
        p.islandAlerts = []
        p.watchlist = []
        let q = Preferences(defaults: d)
        #expect(q.menuBarItems.isEmpty)
        #expect(q.islandAlerts.isEmpty)
        #expect(q.watchlist.isEmpty)
    }

    @Test func weatherPlaceRoundTripsAndClears() {
        let d = makeDefaults()
        let p = Preferences(defaults: d)
        let place = WeatherPlace(name: "Prague, Czechia", latitude: 50.08, longitude: 14.44)
        p.weatherPlace = place
        #expect(Preferences(defaults: d).weatherPlace == place)
        p.weatherPlace = nil
        #expect(Preferences(defaults: d).weatherPlace == nil)
    }

    @Test func locatedPlaceNeverReplacesTheChosenCity() {
        let d = makeDefaults()
        let paris = WeatherPlace(name: "Paris, France", latitude: 48.85, longitude: 2.35)
        let brno = WeatherPlace(name: "Brno", latitude: 49.2, longitude: 16.61)
        Preferences(defaults: d).weatherPlace = paris   // all an older version stored
        let p = Preferences(defaults: d)
        #expect(p.weatherUsesLocation && p.shownWeatherPlace == paris)   // until the first fix
        p.locatedPlace = brno
        #expect(p.shownWeatherPlace == brno)
        let q = Preferences(defaults: d)
        #expect(q.shownWeatherPlace == brno && q.weatherPlace == paris)
        q.weatherUsesLocation = false
        #expect(q.shownWeatherPlace == paris)
    }

    @Test func weatherLabelAndUnit() {
        let p = Preferences(defaults: makeDefaults())
        p.weatherUsesLocation = false
        let weather = WeatherService(model: IslandModel(), preferences: p)
        #expect(weather.label(for: .weather)?.text == "Set city")
        #expect(weather.degrees(20) == "20°")
        p.temperatureUnit = .fahrenheit
        #expect(weather.degrees(20) == "68°")
    }

    @Test func alertsNeedTheirFeatureAndSomethingToWatch() {
        let p = Preferences(defaults: makeDefaults())
        let always: [IslandAlertKind] = [.cpuHog, .memoryPressure, .lowDisk, .highTemperature, .rainSoon]
        #expect(IslandAlertKind.allCases.filter(p.alertAvailable) == always)
        p.sportsLeagues = ["soccer/eng.1"]
        p.favoriteTeams = ["Arsenal"]
        p.watchlist = ["AAPL"]
        #expect(IslandAlertKind.allCases.allSatisfy(p.alertAvailable))
        p.setEnabled(.menuBarStats, false)
        #expect(IslandAlertKind.allCases.filter(p.alertAvailable) == [.rainSoon, .scoreChange, .priceMove])
    }

    @Test func menuBarItemsUseTheSymbolsFromSettings() {
        let stats = SystemStats(model: IslandModel(), preferences: Preferences(defaults: makeDefaults()))
        #expect(stats.label(for: .network)?.symbol == MenuBarItemKind.network.symbol)
        #expect(stats.label(for: .cpu)?.symbol == MenuBarItemKind.cpu.symbol)
    }

    @Test func closedPopoverDropsItsView() {
        let p = Preferences(defaults: makeDefaults()), model = IslandModel()
        let controller = MenuBarController(
            preferences: p, stats: SystemStats(model: model, preferences: p), weather: WeatherService(model: model, preferences: p),
            sports: SportsService(model: model, preferences: p), stocks: StocksService(model: model, preferences: p))
        let popover = NSPopover()
        popover.contentViewController = NSViewController()
        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
        #expect(popover.contentViewController == nil)
    }

    @Test func unknownRawValuesAreDropped() {
        let d = makeDefaults()
        d.set(["cpu", "bogus"], forKey: "isola.menuBarItems")
        d.set(["priceMove", "bogus"], forKey: "isola.islandAlerts")
        let p = Preferences(defaults: d)
        #expect(p.menuBarItems == [.cpu])
        #expect(p.islandAlerts == [.priceMove])
    }

    @Test func disabledMenuBarStatsStaysDisabledAcrossLaunches() {
        let d = makeDefaults()
        d.set(["media"], forKey: "isola.enabledFeatures")
        Preferences(defaults: d).setEnabled(.menuBarStats, false)
        #expect(!Preferences(defaults: d).isEnabled(.menuBarStats))
        #expect(!Preferences(defaults: d).isEnabled(.menuBarStats))
    }

    @Test func freshInstallEnablesBoth() {
        let p = Preferences(defaults: makeDefaults())
        #expect(p.isEnabled(.menuBarStats))
        #expect(p.isEnabled(.liveInfo))
    }

    @Test func showsMenuBarItemNeedsFeatureAndSelection() {
        let p = Preferences(defaults: makeDefaults())
        p.menuBarItems = [.cpu, .weather]
        #expect(p.showsMenuBarItem(.cpu))
        #expect(!p.showsMenuBarItem(.gpu))
        p.setEnabled(.menuBarStats, false)
        #expect(!p.showsMenuBarItem(.cpu))
        #expect(p.showsMenuBarItem(.weather))
        p.setEnabled(.liveInfo, false)
        #expect(!p.showsMenuBarItem(.weather))
    }

    @Test func alertEnabledFollowsSet() {
        let p = Preferences(defaults: makeDefaults())
        p.islandAlerts = [.rainSoon]
        #expect(p.alertEnabled(.rainSoon))
        #expect(!p.alertEnabled(.cpuHog))
    }

    @Test func kindsMapToFeatures() {
        for kind in [MenuBarItemKind.cpu, .memory, .gpu, .network, .temperature, .disk] { #expect(kind.feature == .menuBarStats) }
        for kind in [MenuBarItemKind.weather, .sports, .stocks] { #expect(kind.feature == .liveInfo) }
    }
}
