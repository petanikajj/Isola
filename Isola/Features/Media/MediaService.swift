import AppKit
import CoreAudio
import CoreImage
import CoreImage.CIFilterBuiltins
import Observation
import OSLog
import SwiftUI

/// Now-playing state and transport controls. Reads the system's now-playing info through a helper:
/// Apple's /usr/bin/perl loads libIsolaMediaRemote.dylib (macOS 15.4+ only answers MediaRemote
/// for Apple-signed processes), which streams JSON lines on stdout and takes commands on stdin.
@Observable final class MediaService {
    struct NowPlaying: Equatable {
        var title: String
        var artist: String
        var duration: Double?
        var elapsed: Double
        var timestamp: Date
        var rate: Double
        var bundleID: String?
        var artworkID: String?
        var album: String? = nil
    }

    /// One helper line. `artwork` is nil when unchanged since the previous line.
    struct Update: Equatable {
        var nowPlaying: NowPlaying?
        var isPlaying: Bool
        var artwork: Data?
    }

    static let activityID = "media.nowPlaying"
    private static let log = Logger(subsystem: "app.isola", category: "media")

    private(set) var nowPlaying: NowPlaying?
    private(set) var isPlaying = false
    private(set) var artwork: NSImage?
    private(set) var accentColor: Color?
    private(set) var appIcon: NSImage?
    /// Changes with every song.
    private(set) var trackID = 0
    /// Changes when the title should slide in.
    private(set) var titleID = 0
    /// Changes when the cover should flow: once per song, when the song's own picture is here.
    private(set) var coverID = 0
    /// Changes with the picture itself; a sharper version of the same cover only fades in.
    private(set) var artworkSerial = 0
    /// 1: the next song comes in from the right. -1 after "previous".
    private(set) var skipDirection: CGFloat = 1
    /// Skipped and off screen, from the click until the player has answered with the next song's.
    private(set) var coverGone = false
    private(set) var titleGone = false
    /// After a skip the way is clear; a song that changes on its own waits for the old one to leave.
    private(set) var entryDelay = MediaService.leaving
    private(set) var nextCount = 0
    private(set) var previousCount = 0
    /// How far fingers on the island are pulling the cover, before the swipe counts.
    var pull: CGFloat = 0
    private(set) var outputDevices: [AudioDevice] = []
    private(set) var currentOutput: AudioDeviceID?
    let visualizer: AudioVisualizer

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdin: FileHandle?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var artworkData: Data?
    /// This song's picture hasn't come yet: the next new one is it.
    @ObservationIgnored private var coverPending = false
    @ObservationIgnored var songChangedAt = Date.distantPast
    @ObservationIgnored private var coverCameFirstAt = Date.distantPast
    @ObservationIgnored private var skipTask: Task<Void, Never>?
    @ObservationIgnored private var titleTask: Task<Void, Never>?
    @ObservationIgnored private var leftAt = Date.distantPast
    /// What the player answered while the old song was still on its way out.
    @ObservationIgnored private var early: [Update] = []
    nonisolated static let leaving = 0.17
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var screensAsleep = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var launchedAt: Date?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var audioObserver: AudioObserver?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
        visualizer = AudioVisualizer(preferences: preferences)
        trackBars()
    }

    func start() {
        signal(SIGPIPE, SIG_IGN) // writing a command to a dead helper must not kill the app
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopHelper() }
        }
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screensAsleep = asleep
                    self?.syncVisualizer()
                }
            }
        }
        audioObserver = AudioDevices.observe { [weak self] event in
            switch event {
            case .devicesChanged, .defaultOutputChanged: self?.refreshDevices()
            case .defaultInputChanged, .outputVolumeChanged: break   // fires per volume step; nothing to refresh
            }
            if event == .defaultOutputChanged { self?.visualizer.restartIfRunning() }
        }
        refreshDevices()
        trackPreferences()
        launchHelper()
    }

    // MARK: Controls

    func togglePlayPause() { send("toggle") }
    func next() { nextCount += 1; skip(1, "next") }
    func previous() { previousCount += 1; skip(-1, "previous") }

    /// What a skip looks like, without telling the player (--test-skip).
    func skipForTest(_ forward: Bool) {
        if forward { nextCount += 1 } else { previousCount += 1 }
        skip(forward ? 1 : -1, nil)
    }

    /// The song leaves right at the click or swipe, to its side; the player can take a second to answer.
    private func skip(_ direction: CGFloat, _ command: String?) {
        if let command { send(command) }
        skipDirection = direction
        entryDelay = 0
        coverGone = true
        titleGone = true
        pull = 0   // in the same breath: it leaves from where the fingers are
        leftAt = Date()
        titleTask?.cancel()
        titleTask = nil
        skipTask?.cancel()
        skipTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self else { return }
            comeBack()   // no answer: the last song, or the player ignored it
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { resetSkip() }   // from here on, songs change on their own
        }
    }

    private func resetSkip() {
        skipDirection = 1
        entryDelay = Self.leaving
    }

    private func comeBack() {
        showTitle()
        showCover()
    }

    private func showTitle() {
        titleTask?.cancel()
        titleTask = nil
        guard titleGone else { return }
        titleID += 1
        titleGone = false
    }

    private func showCover() {
        guard coverGone else { return }
        coverID += 1
        coverGone = false
    }

    func seek(to seconds: Double) {
        send("seek \(seconds)")
        guard var np = nowPlaying else { return }
        np.elapsed = seconds
        np.timestamp = .now
        nowPlaying = np
    }

    func selectOutput(_ id: AudioDeviceID) {
        AudioDevices.setDefaultOutput(id)
        currentOutput = AudioDevices.defaultOutput()   // the device may have refused or be gone
    }

    func openSourceApp() {
        guard let id = nowPlaying?.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func elapsed(at date: Date) -> Double {
        nowPlaying.map { Self.elapsed($0, at: date) } ?? 0
    }

    static func elapsed(_ np: NowPlaying, at date: Date) -> Double {
        let value = np.elapsed + date.timeIntervalSince(np.timestamp) * np.rate
        let limit = np.duration.flatMap { $0 > 0 ? $0 : nil } ?? .infinity
        return min(max(value, 0), limit)
    }

    // MARK: Parsing

    static func parse(line: Data) -> Update? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        let playing = json["playing"] as? Bool ?? false
        if json["empty"] as? Bool == true { return Update(nowPlaying: nil, isPlaying: false, artwork: nil) }
        let np = NowPlaying(
            title: json["title"] as? String ?? "",
            artist: json["artist"] as? String ?? "",
            duration: json["duration"] as? Double,
            elapsed: json["elapsed"] as? Double ?? 0,
            timestamp: (json["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? .now,
            rate: playing ? json["rate"] as? Double ?? 1 : 0,   // some players leave the rate at 1 when paused
            bundleID: json["bundleID"] as? String,
            artworkID: json["artworkID"] as? String,
            album: json["album"] as? String)
        let art = (json["artwork"] as? String).flatMap { Data(base64Encoded: $0) }
        return Update(nowPlaying: np, isPlaying: playing, artwork: art)
    }

    // MARK: Helper process

    /// A downloaded Isola keeps macOS's "from the internet" mark, and perl hangs loading a library from inside a
    /// marked app (tested: the load never returns). A copy Isola writes itself carries no mark, so perl gets that.
    nonisolated static func unmarkedCopy(of lib: URL,
                                         in dir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Isola")) -> URL {
        let copy = dir.appending(path: lib.lastPathComponent)
        guard let data = try? Data(contentsOf: lib) else { return lib }
        if (try? Data(contentsOf: copy)) != data {   // first launch, an update, or someone changed the copy
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? data.write(to: copy, options: .atomic)) != nil else { return lib }
        }
        return copy
    }

    private func launchHelper() {
        guard process == nil, !stopped, preferences.isEnabled(.media) else { return }
        guard let lib = Bundle.main.url(forResource: "libIsolaMediaRemote", withExtension: "dylib").map({ Self.unmarkedCopy(of: $0) }),
              let script = Bundle.main.url(forResource: "mediaremote", withExtension: "pl") else {
            Self.log.notice("media helper not in bundle; staying idle")
            return
        }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/perl")
        p.arguments = [script.path, lib.path]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice

        let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield(data)
            }
        }
        do {
            try p.run()
        } catch {
            Self.log.error("media helper failed to start: \(error.localizedDescription)")
            output.fileHandleForReading.readabilityHandler = nil
            scheduleRestart()
            return
        }
        process = p
        launchedAt = Date()
        stdin = input.fileHandleForWriting
        readTask = Task { [weak self] in
            var buffer = LineBuffer()
            for await chunk in stream {
                for line in buffer.append(chunk) { self?.handle(line: line) }
            }
            self?.helperExited(p)
        }
    }

    private func helperExited(_ p: Process) {
        guard process === p else { return }
        process = nil
        stdin = nil
        apply(Update(nowPlaying: nil, isPlaying: false, artwork: nil))
        scheduleRestart()
    }

    private func scheduleRestart() {
        guard !stopped else { return }
        // A helper that lived 10 s+ was healthy: start the backoff over. One that dies right after its
        // first line keeps backing off instead of respawning perl every second.
        if let launchedAt, Date().timeIntervalSince(launchedAt) > 10 { failures = 0 }
        launchedAt = nil
        let delay = min(30, pow(2, Double(failures)))
        failures += 1
        Self.log.notice("media helper restarting in \(delay, format: .fixed(precision: 0))s")
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.launchHelper()
        }
    }

    private func stopHelper() {
        stopped = true
        restartTask?.cancel()
        readTask?.cancel()
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        stdin = nil
        visualizer.stop()
    }

    private func send(_ command: String) {
        try? stdin?.write(contentsOf: Data((command + "\n").utf8))
    }

    private func handle(line: Data) {
        guard let update = Self.parse(line: line) else { return }
        apply(update)
    }

    // MARK: State

    func apply(_ update: Update) {
        let left = Self.leaving - Date().timeIntervalSince(leftAt)
        guard left > 0 else { return applyNow(update) }
        early.append(update)   // let the old song out first, or the new one cuts it off
        guard early.count == 1 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard let self else { return }
            let updates = early
            early = []
            updates.forEach(applyNow)
        }
    }

    private func applyNow(_ update: Update) {
        let old = nowPlaying, oldBundleID = old?.bundleID
        nowPlaying = update.nowPlaying
        isPlaying = update.isPlaying && update.nowPlaying != nil

        if let np = update.nowPlaying {
            updateCover(update, old: old)
            if np.bundleID != oldBundleID || appIcon == nil && np.bundleID != nil { resolveApp(np.bundleID) }
        } else {
            coverTask?.cancel()
            coverTask = nil
            coverPending = false
            skipTask?.cancel()
            resetSkip()
            comeBack()
            setArtwork(nil)
            resolveApp(nil)
        }
        syncActivity()
    }

    /// Players send a song's title and picture in any order: together, the picture first, or the title with the old
    /// picture or none for a while, and some send a small picture and then a sharp one. Whatever comes, the cover flows
    /// once per song, and only to a new picture; after a skip it is off screen already and waits there for it.
    private func updateCover(_ update: Update, old: NowPlaying?) {
        let song = trackID
        moveCover(update, old: old)
        guard trackID != song || titleTask != nil, titleGone else { return }
        // Title and cover arrive together, unless the cover takes longer than anyone wants to wait for a title.
        if !coverGone { return showTitle() }
        guard titleTask == nil else { return }
        titleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.35))
            if !Task.isCancelled { self?.showTitle() }
        }
    }

    private func moveCover(_ update: Update, old: NowPlaying?) {
        guard let np = update.nowPlaying else { return }
        let now = Date()
        let newSong = old.map { $0.title != np.title || $0.artist != np.artist } ?? false
        if newSong {
            trackID += 1
            if !titleGone { titleID += 1 }
            songChangedAt = now
            coverPending = now.timeIntervalSince(coverCameFirstAt) > 1.5
            coverTask?.cancel()
            coverTask = nil
        } else if coverGone, let old, np.elapsed < 3, Self.elapsed(old, at: now) > np.elapsed + 1 {
            comeBack()   // "previous" started the same song again
        }
        if let data = update.artwork {
            coverTask?.cancel()
            coverTask = nil
            guard data != artworkData else { return showCover() }
            if artwork == nil, !coverPending {
                songChangedAt = now   // playback began: nothing to flow away from
            } else {
                let early = !coverPending && (coverGone || now.timeIntervalSince(songChangedAt) > 3)
                if early { coverCameFirstAt = now }
                if coverPending || early, !coverGone { coverID += 1 }
            }
            coverPending = false
            setArtwork(data)
            showCover()
        } else if np.artworkID == nil, artwork != nil || coverGone, coverTask == nil {
            // Keep the old cover for a moment rather than flash a music note.
            later(1) {
                if !$0.coverGone { $0.coverID += 1 }
                $0.setArtwork(nil)
                $0.showCover()
            }
        } else if newSong, coverGone {
            // Same album, same picture: none will come. Otherwise it is on its way; don't wait for it forever.
            if let album = np.album, !album.isEmpty, album == old?.album { showCover() } else { later(1.2) { $0.showCover() } }
        }
    }

    private func later(_ seconds: Double, _ action: @escaping (MediaService) -> Void) {
        coverTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            coverTask = nil
            action(self)
        }
    }

    private func setArtwork(_ data: Data?) {
        guard data != nil || artwork != nil else { return }
        artworkData = data
        artwork = data.flatMap(NSImage.init(data:))
        accentColor = data.flatMap(ArtworkColor.accent(from:))
        artworkSerial += 1
    }

    private func resolveApp(_ bundleID: String?) {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            appIcon = nil
            return
        }
        appIcon = NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Posts the island activity while playing; removes it 8 s after pause/stop (or at once when disabled).
    private func syncActivity() {
        let enabled = preferences.isEnabled(.media)
        let posted = model.activities.contains { $0.id == Self.activityID }
        if enabled, nowPlaying != nil, isPlaying {
            dismissTask?.cancel()
            dismissTask = nil
            if !posted {
                model.post(IslandActivity(id: Self.activityID, priority: 10, duration: nil, kind: .nowPlaying))
            }
            syncVisualizer()
            return
        }
        syncVisualizer()
        guard posted else { return }
        if !enabled {
            dismissTask?.cancel()
            dismissTask = nil
            model.dismiss(id: Self.activityID)
        } else if dismissTask == nil {
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self else { return }
                self.dismissTask = nil
                self.model.dismiss(id: Self.activityID)
            }
        }
    }

    /// The bars are on screen: the closed island shows Now Playing.
    private var barsVisible: Bool { model.isShown && model.state == .peek && model.current?.id == Self.activityID }

    /// The tap (and macOS's recording indicator) is on only while its bars can be seen. A popup covering them
    /// for a moment doesn't stop it.
    private func syncVisualizer() {
        let playing = isPlaying && preferences.isEnabled(.media)
        if playing, barsVisible, !screensAsleep {
            hideTask?.cancel()
            hideTask = nil
            visualizer.start()
        } else if !playing {
            // Paused: listen a moment longer so the bars fall with the fading sound instead of snapping flat.
            visualizer.resetFailure()
            stopVisualizer(after: .milliseconds(800))
        } else {
            stopVisualizer(after: .seconds(2))
        }
    }

    private func stopVisualizer(after delay: Duration) {
        guard visualizer.isRunning, hideTask == nil else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.hideTask = nil
            self?.visualizer.stop()
        }
    }

    private func trackBars() {
        withObservationTracking { _ = barsVisible } onChange: { [weak self] in
            Task { @MainActor in
                self?.syncVisualizer()
                self?.trackBars()
            }
        }
    }

    private func trackPreferences() {
        let old = (preferences.isEnabled(.media), preferences.realAudioVisualizer)
        withObservationTracking {
            _ = preferences.isEnabled(.media)
            _ = preferences.realAudioVisualizer
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                defer { self.trackPreferences() }
                // Every feature's switch lands here; only these two matter.
                guard old != (self.preferences.isEnabled(.media), self.preferences.realAudioVisualizer) else { return }
                if self.preferences.isEnabled(.media) {
                    self.launchHelper()
                } else {
                    self.restartTask?.cancel()
                    self.readTask?.cancel()
                    if let p = self.process, p.isRunning { p.terminate() }
                    self.process = nil
                    self.stdin = nil
                    self.apply(Update(nowPlaying: nil, isPlaying: false, artwork: nil))
                }
                self.visualizer.stop() // re-reads realAudioVisualizer when syncActivity starts it again
                self.visualizer.resetFailure()
                self.syncActivity()
            }
        }
    }

    private func refreshDevices() {
        outputDevices = AudioDevices.outputDevices()
        currentOutput = AudioDevices.defaultOutput()
    }
}

/// Splits the helper's output into lines. Only new bytes are searched: an artwork line can be megabytes.
nonisolated struct LineBuffer {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        guard chunk.contains(0x0A) else { pending.append(chunk); return [] }
        var lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        lines[0] = pending + lines[0]
        pending = lines.removeLast()
        return lines
    }
}

enum ArtworkColor {
    /// Average colour of the artwork, lifted so it stays readable on black.
    private nonisolated static let context = CIContext()

    nonisolated static func accent(from data: Data) -> Color? {
        guard let image = CIImage(data: data) else { return nil }
        let filter = CIFilter.areaAverage()
        filter.inputImage = image
        filter.extent = image.extent
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: output.extent,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                            blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        // Greys stay grey; anything with colour gets a minimum saturation.
        return Color(hue: hue, saturation: saturation < 0.08 ? saturation : max(saturation, 0.45),
                     brightness: max(brightness, 0.8))
    }
}
