import AppKit
import CoreAudio
import OSLog
import Synchronization

/// Per-app volume. An app at 100% is left alone. Below that, its sound is tapped (macOS mutes it at the
/// source) and Isola plays the tapped sound to the current output at the chosen level. Levels last
/// while the app runs.
@Observable final class AppVolumes {
    private static let log = Logger(subsystem: "app.isola", category: "app-volume")

    struct App: Identifiable, Equatable {
        let id: pid_t
        let name: String
        let icon: NSImage?
        /// Making sound right now.
        let playing: Bool
    }

    /// Apps making sound, plus any whose level was changed.
    private(set) var apps: [App] = []
    /// Missing means 100%.
    private(set) var levels: [pid_t: Float] = [:]
    /// The tap only gave silence: System Audio Recording is off for Isola.
    private(set) var needsPermission = false

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var routes: [pid_t: Route] = [:]
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var mutedLevels: [pid_t: Float] = [:]
    @ObservationIgnored private var permissionProven = false

    init(preferences: Preferences) { self.preferences = preferences }

    func level(of app: pid_t) -> Float { levels[app] ?? 1 }
    func isMuted(_ app: pid_t) -> Bool { level(of: app) == 0 }

    func setLevel(_ value: Float, for app: pid_t) {
        let value = min(1, max(0, value))
        levels[app] = value < 1 ? value : nil
        if value > 0 { mutedLevels[app] = nil }
        apply(app)
    }

    func toggleMute(_ app: pid_t) {
        if isMuted(app) {
            setLevel(mutedLevels.removeValue(forKey: app) ?? 1, for: app)
        } else {
            mutedLevels[app] = level(of: app)
            setLevel(0, for: app)
        }
    }

    /// The panel shows the list: keep it fresh while it's open.
    func watch(_ on: Bool) {
        watchers = max(0, watchers + (on ? 1 : -1))
        if on { needsPermission = false }
        refresh()
        updatePolling()
    }

    func stopAll() {
        for app in Array(routes.keys) { removeRoute(app) }
        levels = [:]
        updatePolling()
    }

    // MARK: Apps

    private func refresh() {
        // Turned off in Settings: every app goes back to full volume.
        guard preferences.isEnabled(.appVolume) else { if !routes.isEmpty || !levels.isEmpty { stopAll() }; return }
        let found = AudioProcesses.current()
        let own = ProcessInfo.processInfo.processIdentifier
        // Apps that quit lose their level.
        let running = Set(found.map(\.app))
        for app in levels.keys where NSRunningApplication(processIdentifier: app) == nil && !running.contains(app) {
            levels[app] = nil
            removeRoute(app)
        }
        let playing = Set(found.filter(\.playing).map(\.app))
        let shown = playing.union(levels.keys).subtracting([own])
        apps = shown.compactMap { pid -> App? in
            guard let running = NSRunningApplication(processIdentifier: pid) else { return nil }
            return App(id: pid, name: running.localizedName ?? running.bundleIdentifier ?? "App \(pid)",
                       icon: running.icon, playing: playing.contains(pid))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // A route follows the app's sound processes (a browser adds one per tab) and the current output.
        for app in levels.keys { apply(app, processes: found) }
    }

    private func updatePolling() {
        let needed = watchers > 0 || !routes.isEmpty
        if needed, pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.refresh()
                    self.checkSignal()
                }
            }
        } else if !needed {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    // MARK: Routes

    private func apply(_ app: pid_t, processes found: [AudioProcesses.Entry]? = nil) {
        defer { updatePolling() }
        guard let level = levels[app] else { removeRoute(app); return }
        // A slider drag only changes the gain; the 1 s refresh follows the app's processes and the output.
        if found == nil, let route = routes[app] { route.gain.set(level); return }
        let entries = (found ?? AudioProcesses.current()).filter { $0.app == app }
        let processes = Set(entries.map(\.object))
        let device = AudioDevices.defaultOutput()
        // A rebuild drops out and lets the app through at full volume for a moment, so it happens only when the
        // output changed or a process that is actually playing isn't tapped. A browser starts and ends processes
        // as tabs come and go; the quiet ones don't matter.
        if let route = routes[app], route.device == device,
           !entries.contains(where: { $0.playing && !route.processes.contains($0.object) }) {
            route.gain.set(level)
            return
        }
        if routes[app] != nil { Self.log.notice("app volume: rebuilding the route for pid \(app)") }
        removeRoute(app)
        guard !processes.isEmpty, let device else { return }   // not making sound yet: tapped once it starts
        if let route = Route(processes: processes, device: device, gain: level) {
            routes[app] = route
        } else {
            Self.log.error("app volume: could not route pid \(app)")
        }
    }

    private func removeRoute(_ app: pid_t) {
        routes.removeValue(forKey: app)?.tearDown()
    }

    /// Without the permission a tap hands over silence while the app stays muted: give the sound back.
    /// Any sound from any tap proves the permission; after that, silence is just a paused app that keeps its
    /// output open (browsers do for a while).
    private func checkSignal() {
        if routes.values.contains(where: \.heardSignal) { permissionProven = true }
        guard !permissionProven else { return }
        for (app, route) in routes where !route.heardSignal && route.age > 6 && route.processesPlaying {
            Self.log.notice("app volume: only silence from the tap; System Audio Recording is probably off")
            levels[app] = nil
            removeRoute(app)
            needsPermission = true
        }
    }
}

// MARK: - Core Audio

/// Core Audio's process objects: one per process that has used audio, with the app it belongs to.
enum AudioProcesses {
    struct Entry {
        let object: AudioObjectID
        /// The app responsible for the process (a browser's audio helper belongs to the browser).
        let app: pid_t
        let playing: Bool
    }

    static func current() -> [Entry] {
        objects().compactMap { object in
            guard let pid: pid_t = read(object, kAudioProcessPropertyPID) else { return nil }
            let running: UInt32 = read(object, kAudioProcessPropertyIsRunningOutput) ?? 0
            return Entry(object: object, app: responsibleApp(for: pid), playing: running != 0)
        }
    }

    static func isPlaying(_ object: AudioObjectID) -> Bool {
        (read(object, kAudioProcessPropertyIsRunningOutput) as UInt32?).map { $0 != 0 } ?? false
    }

    private static func objects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &list) == noErr else { return [] }
        return list
    }

    private static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let value = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { value.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, value) == noErr else { return nil }
        return value.pointee
    }

    /// macOS's own "responsible process" lookup (what Activity Monitor groups by). Private, so looked up at run time;
    /// without it each helper counts as its own app.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    static func responsibleApp(for pid: pid_t) -> pid_t {
        guard let responsible else { return pid }
        let owner = responsible(pid)
        return owner > 0 ? owner : pid
    }
}

/// One app's sound, tapped and played back at `gain` through a private aggregate of the output device.
private final class Route {
    let processes: Set<AudioObjectID>
    let device: AudioDeviceID
    let gain: Gain
    private let started = Date.now
    private let description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let renderer: Renderer

    var heardSignal: Bool { renderer.heardSignal.load(ordering: .relaxed) }
    var age: TimeInterval { Date.now.timeIntervalSince(started) }
    var processesPlaying: Bool { processes.contains(where: AudioProcesses.isPlaying) }

    init?(processes: Set<AudioObjectID>, device: AudioDeviceID, gain: Float) {
        self.processes = processes
        self.device = device
        self.gain = Gain(gain)
        renderer = Renderer(gain: self.gain)
        description = CATapDescription(stereoMixdownOfProcesses: Array(processes))
        guard build() else { tearDown(); return nil }
    }

    private func build() -> Bool {
        guard let output = AudioDevices.outputDevices().first(where: { $0.id == device }) else { return false }
        description.name = "Isola app volume"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        guard check(AudioHardwareCreateProcessTap(description, &tapID), "create tap") else { return false }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Isola app volume",
            kAudioAggregateDeviceUIDKey: AudioDevices.ownUIDPrefix + "volume." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        return check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create aggregate")
            // No queue: the block runs on Core Audio's realtime IO thread, so playback keeps up under load.
            && check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil, Self.ioBlock(renderer)), "create IOProc")
            && procID.map { check(AudioDeviceStart(aggregateID, $0), "start") } == true
    }

    /// nonisolated: the block runs on the realtime IO thread, not the main actor.
    private nonisolated static func ioBlock(_ renderer: Renderer) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in renderer.render(input, into: output) }
    }

    func tearDown() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }   // the app is heard directly again
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func check(_ status: OSStatus, _ what: String) -> Bool {
        if status != noErr { Logger(subsystem: "app.isola", category: "app-volume").error("app volume: \(what) failed (\(status))") }
        return status == noErr
    }
}

/// The level, shared with the audio thread without locks.
nonisolated final class Gain: Sendable {
    private let bits: Atomic<UInt32>
    init(_ value: Float) { bits = Atomic(value.bitPattern) }
    func set(_ value: Float) { bits.store(value.bitPattern, ordering: .relaxed) }
    var value: Float { Float(bitPattern: bits.load(ordering: .relaxed)) }
}

/// Copies the tapped sound to the output at the gain, ramping changes over one buffer so a slider move doesn't click.
/// Runs on the audio IO queue only.
nonisolated final class Renderer: @unchecked Sendable {
    let gain: Gain
    let heardSignal = Atomic<Bool>(false)
    private var current: Float

    init(gain: Gain) {
        self.gain = gain
        current = gain.value
    }

    func render(_ input: UnsafePointer<AudioBufferList>, into output: UnsafeMutablePointer<AudioBufferList>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        let target = gain.value
        // The tap is stereo: find left and right, whether interleaved in one buffer or one buffer each.
        var left: (UnsafeMutablePointer<Float>, Int)?, right: (UnsafeMutablePointer<Float>, Int)?
        var inFrames = 0
        for buffer in ins {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = max(1, Int(buffer.mNumberChannels))
            if left == nil { inFrames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / n }
            for c in 0..<n {
                if left == nil { left = (data + c, n) } else if right == nil { right = (data + c, n) }
            }
        }
        var outIndex = 0
        var loud = false
        for buffer in outs {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / n
            for c in 0..<n {
                // Left and right go to the first two outputs (a mono output gets the left); any others stay silent.
                let source = outIndex == 0 ? left : outIndex == 1 ? (right ?? left) : nil
                outIndex += 1
                for f in 0..<frames {
                    guard let (samples, stride) = source, f < inFrames else { data[f * n + c] = 0; continue }
                    let sample = samples[f * stride]
                    if !loud, abs(sample) > 0.0001 { loud = true }
                    data[f * n + c] = sample * (current + (target - current) * Float(f + 1) / Float(frames))
                }
            }
        }
        current = target
        if loud { heardSignal.store(true, ordering: .relaxed) }
    }
}
