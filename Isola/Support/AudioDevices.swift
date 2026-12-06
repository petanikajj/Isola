import CoreAudio
import AudioToolbox

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: Transport

    enum Transport: Hashable { case builtIn, bluetooth, usb, airPlay, display, virtual, other }

    var symbol: String {
        switch transport {
        case .builtIn: "laptopcomputer"
        case .bluetooth: name.localizedCaseInsensitiveContains("AirPods") ? "airpodspro" : "headphones"
        case .airPlay: "airplayaudio"
        case .display: "tv"
        case .usb: "cable.connector"
        case .virtual, .other: "speaker.wave.2"
        }
    }
}

enum AudioEvent { case devicesChanged, defaultOutputChanged, defaultInputChanged, outputVolumeChanged }

private let systemObject = AudioObjectID(kAudioObjectSystemObject)

private func address(_ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

private func read<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, initial: T) -> T? {
    var addr = address(selector, scope: scope, element: element)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0.baseAddress!) }
    return status == noErr ? value : nil
}

@discardableResult
private func write<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                      element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, value: T) -> Bool {
    var addr = address(selector, scope: scope, element: element)
    var value = value
    return withUnsafeBytes(of: &value) { AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0.baseAddress!) } == noErr
}

private func readString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    // The property follows the CF "Get" rule for the caller: it hands back a +1 reference.
    guard let ref = read(id, selector, initial: nil as Unmanaged<CFString>?) ?? nil else { return nil }
    return ref.takeRetainedValue() as String
}

private func channelVolumes(_ id: AudioDeviceID) -> [Float] {
    [1, 2].compactMap { read(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: $0, initial: Float32(0)) }
}

enum AudioDevices {
    /// UID prefix of the device the visualizer listens through (AudioVisualizer); not an output anyone can pick.
    static let visualizerUID = ownUIDPrefix + "visualizer."
    /// Every device Isola makes for itself (visualizer, app volume) starts with this; they are never listed as outputs.
    static let ownUIDPrefix = "app.isola."

    static func outputDevices() -> [AudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id -> AudioDevice? in
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            let uid = readString(id, kAudioDevicePropertyDeviceUID) ?? ""
            guard !uid.hasPrefix(ownUIDPrefix) else { return nil }
            return AudioDevice(id: id, uid: uid, name: readString(id, kAudioObjectPropertyName) ?? "Unknown",
                               transport: transport(id))
        }
        .sorted { ($0.transport == .builtIn ? 0 : 1, $0.name) < ($1.transport == .builtIn ? 0 : 1, $1.name) }
    }

    private static func transport(_ id: AudioDeviceID) -> AudioDevice.Transport {
        switch read(id, kAudioDevicePropertyTransportType, initial: UInt32(0)) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB: .usb
        case kAudioDeviceTransportTypeAirPlay: .airPlay
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: .display
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: .virtual
        default: .other
        }
    }

    static func defaultOutput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) }
    static func defaultInput() -> AudioDeviceID? { defaultDevice(kAudioHardwarePropertyDefaultInputDevice) }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        guard let id = read(systemObject, selector, initial: AudioDeviceID(0)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The Bluetooth address behind an output, nil for anything that isn't Bluetooth.
    static func bluetoothAddress(of id: AudioDeviceID) -> String? {
        guard transport(id) == .bluetooth else { return nil }
        return readString(id, kAudioDevicePropertyDeviceUID).flatMap(bluetoothAddress(uid:))
    }

    /// Core Audio names Bluetooth outputs "AA-BB-CC-DD-EE-FF:output".
    static func bluetoothAddress(uid: String) -> String? {
        let head = uid.prefix(17)
        let parts = head.split(whereSeparator: { $0 == "-" || $0 == ":" })
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return parts.joined(separator: "-").lowercased()
    }

    static func setDefaultOutput(_ id: AudioDeviceID) {
        write(systemObject, kAudioHardwarePropertyDefaultOutputDevice, value: id)
        write(systemObject, kAudioHardwarePropertyDefaultSystemOutputDevice, value: id)
    }

    static func volume(of id: AudioDeviceID) -> Float? {
        if let v = read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, initial: Float32(0)) {
            return v
        }
        let channels = channelVolumes(id)
        return channels.isEmpty ? nil : channels.reduce(0, +) / Float(channels.count)
    }

    static func setVolume(_ value: Float, of id: AudioDeviceID) {
        let v = min(max(value, 0), 1)
        if write(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, value: v) { return }
        for channel: AudioObjectPropertyElement in [1, 2] {
            write(id, kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: channel, value: v)
        }
    }

    static func isMuted(_ id: AudioDeviceID) -> Bool {
        let muted = read(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, initial: UInt32(0))
            ?? read(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, element: 1, initial: UInt32(0))
        return (muted ?? 0) != 0
    }

    /// Returns false when the device has no settable mute (many Bluetooth/USB outputs).
    @discardableResult
    static func setMuted(_ muted: Bool, of id: AudioDeviceID) -> Bool {
        let v: UInt32 = muted ? 1 : 0
        if write(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, value: v) { return true }
        var ok = false
        for channel: AudioObjectPropertyElement in [1, 2] {
            ok = write(id, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, element: channel, value: v) || ok
        }
        return ok
    }

    static func isRunningSomewhere(_ id: AudioDeviceID) -> Bool {
        (read(id, kAudioDevicePropertyDeviceIsRunningSomewhere, initial: UInt32(0)) ?? 0) != 0
    }

    static func observe(_ handler: @escaping (AudioEvent) -> Void) -> AudioObserver {
        AudioObserver(handler)
    }
}

/// Keeps Core Audio property listeners alive; they are removed on deinit.
/// Function listeners, not blocks: Core Audio never fully frees a removed block listener, so rebinding
/// as the default output changes (AirPods connecting, say) grew its lists for as long as Isola ran.
final class AudioObserver {
    /// What one listener reports. Core Audio holds a pointer to it, so it lives until the listener is removed.
    fileprivate final class Listener {
        weak var observer: AudioObserver?
        let event: AudioEvent
        let rebind: Bool
        init(_ observer: AudioObserver, _ event: AudioEvent, _ rebind: Bool) {
            self.observer = observer
            self.event = event
            self.rebind = rebind
        }
        func fire() {
            guard let observer else { return }
            if rebind { observer.bindDefaultOutput() }
            observer.handler(event)
        }
    }
    private typealias Registration = (id: AudioObjectID, address: AudioObjectPropertyAddress, listener: Listener)

    private let handler: (AudioEvent) -> Void
    // Touched from deinit, which is nonisolated; only ever used from the main thread otherwise.
    nonisolated(unsafe) private var systemListeners: [Registration] = []
    nonisolated(unsafe) private var deviceListeners: [Registration] = []

    init(_ handler: @escaping (AudioEvent) -> Void) {
        self.handler = handler
        listen(systemObject, kAudioHardwarePropertyDevices, event: .devicesChanged)
        listen(systemObject, kAudioHardwarePropertyDefaultOutputDevice, event: .defaultOutputChanged, rebind: true)
        listen(systemObject, kAudioHardwarePropertyDefaultInputDevice, event: .defaultInputChanged)
        bindDefaultOutput()
    }

    deinit {
        for r in systemListeners + deviceListeners { Self.remove(r) }
    }

    nonisolated private static func remove(_ r: Registration) {
        var addr = r.address
        AudioObjectRemovePropertyListener(r.id, &addr, audioChanged, Unmanaged.passUnretained(r.listener).toOpaque())
    }

    private func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                        event: AudioEvent, rebind: Bool = false, device: Bool = false) {
        var addr = address(selector, scope: scope, element: element)
        let listener = Listener(self, event, rebind)
        guard AudioObjectAddPropertyListener(id, &addr, audioChanged, Unmanaged.passUnretained(listener).toOpaque()) == noErr else { return }
        let registration: Registration = (id, addr, listener)
        if device { deviceListeners.append(registration) } else { systemListeners.append(registration) }
    }

    /// Volume and mute live on the device, so follow the default output as it changes.
    fileprivate func bindDefaultOutput() {
        deviceListeners.forEach(Self.remove)
        deviceListeners = []
        guard let id = AudioDevices.defaultOutput() else { return }
        let output = kAudioObjectPropertyScopeOutput
        listen(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: output, event: .outputVolumeChanged, device: true)
        listen(id, kAudioDevicePropertyMute, scope: output, event: .outputVolumeChanged, device: true)
        for channel: AudioObjectPropertyElement in [1, 2] {
            listen(id, kAudioDevicePropertyVolumeScalar, scope: output, element: channel, event: .outputVolumeChanged, device: true)
        }
    }
}

/// Called by Core Audio on its own thread. Removing a listener waits for a call in progress,
/// and the strong reference taken here keeps the listener alive until the main thread runs it.
nonisolated private func audioChanged(_: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>,
                                      client: UnsafeMutableRawPointer?) -> OSStatus {
    guard let client else { return noErr }
    let listener = Unmanaged<AudioObserver.Listener>.fromOpaque(client).takeUnretainedValue()
    DispatchQueue.main.async { listener.fire() }
    return noErr
}
