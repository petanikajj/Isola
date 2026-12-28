import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = IslandModel()
    let preferences = Preferences.shared

    private var settings: SettingsWindowController!   // built in applicationDidFinishLaunching
    private var statusItem: StatusItemController?
    private var media: MediaService?
    private var shelf: ShelfStore?
    private var hud: HUDService?
    private var calendar: CalendarService?
    private var reminders: RemindersService?
    private var clipboard: ClipboardStore?
    private var keepAwake: KeepAwake?
    private var appVolumes: AppVolumes?
    private var notifications: NotificationMirror?
    private var stats: SystemStats?
    private var weather: WeatherService?
    private var sports: SportsService?
    private var stocks: StocksService?
    private var menuBar: MenuBarController?
    private var focusCoach: FocusCoach?
    private var translate: TranslateService?
    private var ai: AIService?
    private var notchShare: NotchShare?
    private var downloads: Downloads?
    private var dev: DevActivities?
    private let macCare = MacCare()
    private var notchWindow: NotchWindowController?
    private var welcome: WelcomeWindowController?
    private var testIndex = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One island only: an isola:// link can launch a second copy (e.g. a Debug build next to an installed one).
        // The older copy stays; when two start at once, only one of them quits.
        let me = NSRunningApplication.current
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != me && !$0.isTerminated }
            .filter { ($0.launchDate ?? .distantPast, $0.processIdentifier) < (me.launchDate ?? .now, me.processIdentifier) }
        if !others.isEmpty {
            // Opened again (from Finder, Spotlight, another copy): the running Isola shows itself instead.
            DistributedNotificationCenter.default().postNotificationName(Self.showRequest, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        // macOS sends an app without a Dock icon the "reopen" event, but AppKit doesn't pass it on to the delegate.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(reopen(_:reply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass),
                                                     andEventID: AEEventID(kAEReopenApplication))
        DistributedNotificationCenter.default().addObserver(forName: Self.showRequest, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settings?.show() }
        }
        Watchdog.start()
        preferences.followMovedApp()
        statusItem = StatusItemController(preferences: preferences) { [weak self] in self?.settings?.show() }
        let media = MediaService(model: model, preferences: preferences)
        let shelf = ShelfStore(model: model, preferences: preferences)
        let hud = HUDService(model: model, preferences: preferences)
        self.media = media
        self.shelf = shelf
        self.hud = hud
        let calendar = CalendarService(model: model, preferences: preferences)
        let reminders = RemindersService(preferences: preferences)
        let clipboard = ClipboardStore(model: model, preferences: preferences)
        let keepAwake = KeepAwake(model: model, preferences: preferences)
        let appVolumes = AppVolumes(preferences: preferences)
        let notifications = NotificationMirror(model: model, preferences: preferences)
        self.calendar = calendar
        self.reminders = reminders
        self.clipboard = clipboard
        self.keepAwake = keepAwake
        self.appVolumes = appVolumes
        self.notifications = notifications
        let stats = SystemStats(model: model, preferences: preferences)
        let weather = WeatherService(model: model, preferences: preferences)
        let sports = SportsService(model: model, preferences: preferences)
        let stocks = StocksService(model: model, preferences: preferences)
        let menuBar = MenuBarController(preferences: preferences, stats: stats, weather: weather, sports: sports, stocks: stocks)
        self.stats = stats
        self.weather = weather
        self.sports = sports
        self.stocks = stocks
        self.menuBar = menuBar
        media.start()
        hud.start()
        calendar.start()
        reminders.start()
        clipboard.start()
        notifications.start()
        stats.start()
        weather.start()
        sports.start()
        stocks.start()
        menuBar.start()
        Updates.shared.start()
        let focusCoach = FocusCoach(model: model, preferences: preferences)
        let translate = TranslateService(model: model, preferences: preferences)
        let ai = AIService(model: model, preferences: preferences)
        let notchShare = NotchShare(model: model, preferences: preferences, shelf: shelf)
        let dev = DevActivities(model: model, preferences: preferences)
        self.focusCoach = focusCoach
        self.translate = translate
        self.ai = ai
        self.notchShare = notchShare
        self.dev = dev
        settings = SettingsWindowController(preferences: preferences, notchShare: notchShare, dev: dev, weather: weather,
                                            onTestActivity: { [weak self] in self?.postTestActivity() },
                                            onClearClipboard: { [weak self] in self?.clipboard?.clear() })
        translate.start()
        ai.start()
        notchShare.start()
        dev.start()
        // --test-downloads <folder> watches that folder instead of Downloads, whatever the feature switch says.
        let testDownloads = CommandLine.arguments.firstIndex(of: "--test-downloads")
            .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
        let downloads = testDownloads.map { Downloads(model: model, preferences: preferences, shelf: shelf, ignoresSwitch: true,
                                                      folder: URL(filePath: $0, directoryHint: .isDirectory)) }
            ?? Downloads(model: model, preferences: preferences, shelf: shelf)
        self.downloads = downloads
        downloads.start()

        // The island and the menu bar panel share the same service instances.
        func withServices(_ view: some View) -> AnyView {
            AnyView(view
                .environment(media)
                .environment(shelf)
                .environment(model)
                .environment(calendar)
                .environment(reminders)
                .environment(clipboard)
                .environment(keepAwake)
                .environment(appVolumes)
                .environment(focusCoach)
                .environment(translate)
                .environment(ai)
                .environment(notchShare)
                .environment(dev)
                .environment(weather)
                .environment(stats)
                .environment(macCare))
        }
        statusItem?.withServices = { withServices($0) }
        macCare.closePanel = { [weak self] in self?.statusItem?.close() }
        macCare.post = { [weak self] in self?.model.post($0) }
        model.openExtra = { [weak self] in self?.statusItem?.show($0) }
        let root = withServices(IslandView(model: model, preferences: preferences) { [weak self] in self?.settings?.show() })
        let window = NotchWindowController(model: model, preferences: preferences, media: media, rootView: root)
        window.start()
        notchWindow = window
        // --welcome shows the first-run guide again.
        welcome = WelcomeWindowController(preferences: preferences, weather: weather) { [weak self] in self?.settings?.show() }
        welcome?.showIfNeeded(force: CommandLine.arguments.contains("--welcome"))

        // Test hooks: --expand opens the island; --show <feature> opens it scrolled to that widget (or the menu
        // bar panel on that tab for a widget that lives there). The island stays open until the cursor visits it.
        let args = CommandLine.arguments
        if args.contains("--expand") || args.contains("--show") {
            let feature = args.firstIndex(of: "--show").flatMap { args.indices.contains($0 + 1) ? Feature(rawValue: args[$0 + 1]) : nil }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                self?.model.show(feature ?? .media)
            }
        }
        // --settings [page] opens the settings window, optionally on a SettingsPage (general, appearance, island, …).
        // --test-freeze blocks the main thread so the watchdog restarts Isola.
        if args.contains("--test-freeze") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Thread.sleep(forTimeInterval: 600) }
        }
        if let i = args.firstIndex(of: "--settings") {
            let tab = args.indices.contains(i + 1) && !args[i + 1].hasPrefix("--") ? args[i + 1] : nil
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.settings.show(tab: tab)
            }
        }
        // --maccare uninstall [app path] | clean [scan] opens the Mac Care window on that tab, loading the app or scanning.
        if let i = args.firstIndex(of: "--maccare") {
            let tab = args.indices.contains(i + 1) ? args[i + 1] : ""
            let extra = args.indices.contains(i + 2) ? args[i + 2] : nil
            Task { [macCare] in
                try? await Task.sleep(for: .seconds(1))
                if tab == "clean" {
                    macCare.openCleaner()
                    if extra == "scan" { macCare.cleaner.scan() }
                } else {
                    macCare.openUninstaller()
                    if let extra { macCare.uninstaller.load(URL(filePath: extra)) }
                }
            }
        }
        // --test-device <model key>|keyboard|disconnect posts a fake Bluetooth event (card or peek); keys in HeadphoneModel.testKeys.
        if let i = args.firstIndex(of: "--test-device") {
            let which = args.indices.contains(i + 1) ? args[i + 1] : "airpods"
            let model = HeadphoneModel.testKeys[which] ?? .airpodsPro2USBC
            let event = switch which {
            case "keyboard": DeviceEvent(name: "Magic Keyboard", connected: true, battery: DeviceBattery(single: 72),
                                         symbol: "keyboard.fill")
            case "disconnect": DeviceEvent(name: "AirPods Pro", connected: false, model: .airpodsPro2)
            case "airpods", "pro2usbc": DeviceEvent(name: "My Buds ⚡️", connected: true,
                                                    battery: DeviceBattery(left: 90, right: 85, case: 60), model: model, exactModel: true)
            default: DeviceEvent(name: model.displayName, connected: true,
                                 battery: model.isEarbuds && model.family != .neckband ? DeviceBattery(left: 90, right: 85, case: 60) : DeviceBattery(single: 80),
                                 model: model, exactModel: true)
            }
            Task { [hud] in
                try? await Task.sleep(for: .seconds(1))
                hud.bluetooth.post(event)
            }
        }
        // --test-output acts as if the sound had just moved to the current output (the real device, nothing faked).
        if args.contains("--test-output") {
            Task { [hud] in
                try? await Task.sleep(for: .seconds(1))
                hud.outputChanged(force: true)
            }
        }
        // --test-popups shows every popup once, with sample data, as the features post them.
        if args.contains("--test-popups") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                for sample in Self.popupSamples {
                    var activity = sample
                    activity.priority = 60
                    activity.duration = 1.9
                    self?.model.post(activity)
                    try? await Task.sleep(for: .seconds(2.6))
                }
            }
        }
        // --test-cleanup opens Clean up, scans and ticks everything found. Nothing is moved: only Move to Trash does that.
        if args.contains("--test-cleanup") {
            Task { [macCare] in
                try? await Task.sleep(for: .seconds(1))
                macCare.show(.clean)
                macCare.cleaner.scan()
                while macCare.cleaner.scanning { try? await Task.sleep(for: .milliseconds(200)) }
                macCare.cleaner.selectAll(true)
            }
        }
        // --test-volume <app name> <0...1> sets an app's level, as its App Volume slider would.
        if let i = args.firstIndex(of: "--test-volume"), args.indices.contains(i + 2), let level = Float(args[i + 2]) {
            let name = args[i + 1]
            Task {
                try? await Task.sleep(for: .seconds(2))
                for app in Set(AudioProcesses.current().map(\.app)) where NSRunningApplication(processIdentifier: app)?.localizedName == name {
                    appVolumes.setLevel(level, for: app)
                }
            }
        }
        // --test-snap <app name> snaps that app's two front windows to the halves of the screen, showing each step.
        if let i = args.firstIndex(of: "--test-snap"), args.indices.contains(i + 1) {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                await window.testSnap(app: args[i + 1])
            }
        }
        // --test-skip plays made-up songs through Now Playing and skips them; the real player isn't touched.
        if args.contains("--test-skip") { Task { [weak self] in await self?.testSkip() } }
        if CommandLine.arguments.contains("--test-activity") {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.postTestActivity()
            }
        }
    }

    private static let showRequest = Notification.Name("app.isola.show")

    /// Isola has no window of its own: opening it while it runs brings up Settings.
    @objc private func reopen(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        settings?.show()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "isola" { dev?.handle(url) }
    }

    private func testSkip() async {
        guard let media else { return }
        let songs: [(String, String, NSColor)] = [("Blue Hour", "Northern Lights", .systemBlue), ("Ember", "The Kilns", .systemOrange),
                                                  ("Meadow", "Green Field", .systemGreen), ("Violet", "Dusk", .systemPurple)]
        func show(_ i: Int, picture: Int?, hasArt: Bool = true, size: CGFloat = 200, album: String? = nil) {
            let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                songs[picture ?? 0].2.setFill(); rect.fill()
                NSColor.white.withAlphaComponent(0.85).setFill()
                let inset = size * (0.15 + CGFloat(picture ?? 0) * 0.06)
                NSBezierPath(ovalIn: rect.insetBy(dx: inset, dy: inset)).fill()
                return true
            }
            media.apply(.init(nowPlaying: .init(title: songs[i].0, artist: songs[i].1, duration: 200, elapsed: 1, timestamp: .now, rate: 1,
                                                bundleID: nil, artworkID: hasArt ? "1" : nil, album: album),
                              isPlaying: true, artwork: picture == nil ? nil : image.tiffRepresentation))
        }
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        await pause(2000)
        show(0, picture: 0)
        func skip(_ forward: Bool) async { await pause(1800); media.skipForTest(forward); await pause(250) }
        await pause(1800); media.skipForTest(true); await pause(40); show(1, picture: 1)                // at once
        await pause(1800); media.skipForTest(false); await pause(40); show(0, picture: 0)
        // Every way players answer a skip:
        await skip(true); show(1, picture: 1)                                                           // title and cover together
        await skip(true); show(2, picture: nil); await pause(600); show(2, picture: 2)                  // old cover, then the new one
        await skip(true); show(3, picture: nil, hasArt: false); await pause(400); show(3, picture: 3)   // no cover, then the new one
        await skip(false); show(2, picture: 2, size: 60); await pause(500); show(2, picture: 2)         // small, then sharp
        await skip(false); show(2, picture: 1); await pause(150); show(1, picture: nil, album: "A")     // cover first, then the title
        await skip(true); show(0, picture: nil, album: "A")                                             // same album: same cover
        await skip(false); await pause(2200)                                                            // no answer at all
        await skip(false); show(0, picture: nil, album: "A")                                            // starts the song again
    }

    /// Cycles through three real popups, above anything that may be showing.
    func postTestActivity() {
        let samples = Self.popupSamples.filter { ["test.volume", "test.charging", "test.focus on"].contains($0.id) }
        model.post(samples[testIndex % samples.count])
        testIndex += 1
    }

    private static var popupSamples: [IslandActivity] {
        func popup(_ id: String, _ symbol: String, _ tint: ActivityTint, _ mark: PopupMark?, app: String? = nil) -> IslandActivity {
            IslandActivity(id: "test.\(id)", priority: 60, duration: 2, kind: .message(symbol: symbol, title: id, subtitle: nil),
                           tint: tint, mark: mark, appPath: app)
        }
        func level(_ id: String, _ symbol: String, _ value: Double, _ tint: ActivityTint = .white) -> IslandActivity {
            IslandActivity(id: "test.\(id)", priority: 60, duration: 2, kind: .hud(symbol: symbol, value: value, label: id), tint: tint)
        }
        func device(_ id: String, _ connected: Bool, _ battery: DeviceBattery) -> IslandActivity {
            IslandActivity(id: "test.\(id)", priority: 60, duration: 2,
                           kind: .device(DeviceEvent(name: id, connected: connected, battery: battery, symbol: "headphones")))
        }
        let app = "/System/Applications/Notes.app"
        return [
            popup("cleaned up", "trash.fill", .green, .check),
            popup("focus on", "moon.fill", .accent, .toggle(true)), popup("focus off", "moon.fill", .white, .toggle(false)),
            popup("caps lock", "capslock.fill", .white, .toggle(true)), popup("awake", "cup.and.saucer.fill", .yellow, .toggle(true)),
            level("volume", "speaker.wave.2.fill", 0.6), level("brightness", "sun.max.fill", 0.8), level("backlight", "light.max", 0.4),
            level("charging", "battery.100.bolt", 0.63, .green), level("low battery", "battery.25", 0.18, .red),
            device("connected", true, DeviceBattery(single: 72)), device("connected, level unknown", true, DeviceBattery()),
            device("disconnected", false, DeviceBattery()),
            popup("notification", "bell.fill", .white, .symbol("bell.fill"), app: app),
            popup("microphone", "mic.fill", .orange, .app(app)), popup("camera and mic", "video.fill", .green, .symbol("mic.fill")),
            popup("copied", "doc.on.clipboard", .white, .check), popup("shelf", "tray.and.arrow.down.fill", .white, .check),
            popup("received", "dot.radiowaves.left.and.right", .accent, .symbol("arrow.down.circle.fill")),
            popup("sent", "paperplane.fill", .accent, .check), popup("not sent", "paperplane.fill", .red, .cross),
            popup("claude done", "sparkle", .orange, .check), popup("claude waiting", "sparkle", .orange, .symbol("questionmark.circle.fill")),
        ] + CodingAgent.allCases.dropFirst().flatMap { agent in [
            popup("\(agent.name) done", agent.symbol, agent.tint, .check), popup("\(agent.name) waiting", agent.symbol, agent.tint, .symbol("questionmark.circle.fill")),
        ] } + [
            popup("command", "terminal.fill", .white, .check), popup("ci failed", "hammer.fill", .white, .cross),
            popup("calendar", "calendar", .accent, .symbol("clock.fill")), popup("rain", "cloud.rain.fill", .accent, .symbol("umbrella.fill")),
            popup("stock", "chart.line.uptrend.xyaxis", .green, .symbol("arrow.up")),
            popup("goal", "soccerball", .green, .symbol("plus.circle.fill")),
            popup("focus done", "cup.and.saucer.fill", .green, .check), popup("nudge", "eye", .orange, .app(app)),
            popup("hot", "thermometer.high", .red, .alert),
        ]
    }

}
