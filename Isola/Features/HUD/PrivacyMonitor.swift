import AppKit
import CoreAudio
import CoreMediaIO

final class PrivacyMonitor {
    private struct State: Equatable { var mic: Bool; var camera: Bool; var app: String? }

    private let model: IslandModel
    private let preferences: Preferences
    private var last: State?
    private var resampledApp = false
    private var observer: AudioObserver?
    nonisolated(unsafe) private var input: AudioObjectID?
    nonisolated(unsafe) private var cameras: [CMIOObjectID] = []
    nonisolated(unsafe) private var watchesCameraList = false

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    deinit {
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let input {
            var a = Self.runningAddress
            AudioObjectRemovePropertyListener(input, &a, micChanged, me)
        }
        for id in cameras {
            var a = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListener(id, &a, cameraChanged, me)
        }
        if watchesCameraList {
            var a = Self.cameraListAddress
            CMIOObjectRemovePropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &a, cameraChanged, me)
        }
    }

    func start() {
        observer = AudioDevices.observe { [weak self] event in
            switch event {
            case .defaultInputChanged: self?.bindInput(); self?.update()
            case .devicesChanged: self?.update()
            default: break
            }
        }
        bindInput()
        bindCameras()
        update()
        trackPreferences()
    }

    /// The indicator is sticky, so Settings toggles must apply right away, not at the next device change.
    private func trackPreferences() {
        withObservationTracking {
            _ = preferences.enabledFeatures
            _ = preferences.enabledHUDs
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.trackPreferences()
            }
        }
    }

    // MARK: Listeners

    nonisolated(unsafe) private static var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    nonisolated(unsafe) private static var cameraRunningAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    nonisolated(unsafe) private static var cameraListAddress = CMIOObjectPropertyAddress(
        mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
        mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
        mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))

    /// Function listeners, for the same reason as the cameras below.
    private func bindInput() {
        let me = Unmanaged.passUnretained(self).toOpaque()   // the monitor lives as long as the app
        var a = Self.runningAddress
        if let input {
            AudioObjectRemovePropertyListener(input, &a, micChanged, me)
            self.input = nil
        }
        guard let id = AudioDevices.defaultInput(),
              AudioObjectAddPropertyListener(id, &a, micChanged, me) == noErr else { return }
        input = id
    }

    /// Function listeners, not blocks: Core Media IO never fully frees a removed block listener, so rebinding
    /// each time a camera comes or goes (an iPhone's Continuity Camera does, often) grew its lists until Isola hung.
    fileprivate func bindCameras() {
        let me = Unmanaged.passUnretained(self).toOpaque()   // the monitor lives as long as the app
        if !watchesCameraList {
            var a = Self.cameraListAddress
            watchesCameraList = CMIOObjectAddPropertyListener(CMIOObjectID(kCMIOObjectSystemObject), &a, cameraChanged, me) == noErr
        }
        for id in cameras {
            var a = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListener(id, &a, cameraChanged, me)
        }
        cameras = Self.cameraDevices().filter { id in
            var a = Self.cameraRunningAddress
            return CMIOObjectAddPropertyListener(id, &a, cameraChanged, me) == noErr
        }
    }

    // MARK: State

    fileprivate func update() {
        guard preferences.isEnabled(.systemHUD), preferences.enabledHUDs.contains(.privacy) else {
            last = nil
            model.dismiss(id: "hud.privacy")
            return
        }
        let mic = AudioDevices.defaultInput().map(AudioDevices.isRunningSomewhere) ?? false
        let camera = Self.cameraDevices().contains(where: Self.isCameraRunning)
        let state = State(mic: mic, camera: camera, app: mic ? Self.micApps().first : nil)
        // The process list can lag the device flag by a moment: look for the app name once more.
        if mic, state.app == nil, !resampledApp {
            resampledApp = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.update()
            }
        }
        if !mic { resampledApp = false }
        guard state != last else { return }
        // Only the app's name arrived: fill it in, don't announce the same thing twice.
        let known = last.map { $0.mic == mic && $0.camera == camera } ?? false
        last = state
        guard mic || camera else { model.dismiss(id: "hud.privacy"); return }
        let activity = IslandActivity(
            id: "hud.privacy", priority: 5, duration: nil,
            kind: .message(symbol: camera ? "video.fill" : "mic.fill",
                           title: camera ? (mic ? "Mic & Camera" : "Camera") : "Microphone",
                           subtitle: state.app),
            tint: camera ? .green : .orange,
            mark: AppLookup.path(named: state.app).map { .app($0) } ?? .symbol(mic && camera ? "mic.fill" : "circle.fill"))
        if known { model.update(activity) } else { model.post(activity) }
    }

    // MARK: Core Media IO / Core Audio reads

    private static func cameraDevices() -> [CMIODeviceID] {
        var a = cameraListAddress
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }

    private static func isCameraRunning(_ id: CMIODeviceID) -> Bool {
        var a = cameraRunningAddress
        var value: UInt32 = 0
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return CMIOObjectGetPropertyData(id, &a, 0, nil, size, &used, &value) == 0 && value != 0
    }

    private static func audioUInt32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    /// Best effort (macOS 14.4+ process objects): names of other apps currently capturing input.
    private static func micApps() -> [String] {
        var a = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &processes) == noErr else { return [] }

        var names: [String] = []
        for process in processes where audioUInt32(process, kAudioProcessPropertyIsRunningInput) == 1 {
            guard let raw = audioUInt32(process, kAudioProcessPropertyPID) else { continue }
            let pid = pid_t(bitPattern: raw)
            guard pid != ProcessInfo.processInfo.processIdentifier else { continue }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundleName(of: process)
            if let name, !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// Helper processes (e.g. "com.google.Chrome.helper") resolve to the parent app by trimming trailing components.
    private static func bundleName(of process: AudioObjectID) -> String? {
        var a = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &a, 0, nil, &size, &cf) == noErr,
              let bundleID = cf?.takeRetainedValue() as String? else { return nil }
        var parts = bundleID.split(separator: ".")
        while parts.count > 2 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: parts.joined(separator: ".")).first {
                return app.localizedName
            }
            parts.removeLast()
        }
        return nil
    }
}

/// Called by Core Media IO on its own thread: the camera list changed, or a camera started or stopped.
nonisolated private func cameraChanged(_: CMIOObjectID, count: UInt32, addresses: UnsafePointer<CMIOObjectPropertyAddress>?,
                                       client: UnsafeMutableRawPointer?) -> OSStatus {
    let listChanged = (0..<Int(count)).contains { addresses?[$0].mSelector == CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices) }
    let monitor = Int(bitPattern: client)
    DispatchQueue.main.async {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: monitor) else { return }
        let me = Unmanaged<PrivacyMonitor>.fromOpaque(pointer).takeUnretainedValue()
        if listChanged { me.bindCameras() }
        me.update()
    }
    return noErr
}

/// Called by Core Audio on its own thread: the microphone started or stopped.
nonisolated private func micChanged(_: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>,
                                    client: UnsafeMutableRawPointer?) -> OSStatus {
    let monitor = Int(bitPattern: client)
    DispatchQueue.main.async {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: monitor) else { return }
        Unmanaged<PrivacyMonitor>.fromOpaque(pointer).takeUnretainedValue().update()
    }
    return noErr
}
