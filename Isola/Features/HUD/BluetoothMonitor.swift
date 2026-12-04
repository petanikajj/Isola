import Foundation
import IOBluetooth

/// Battery levels in percent; nil = unknown. AirPods report left/right/case, most other devices one value.
struct DeviceBattery: Equatable {
    var left: Int?, right: Int?, box: Int?, single: Int?

    /// The private keys report 0 for "unknown"; anything outside 1...100 is dropped.
    init(left: Int? = nil, right: Int? = nil, case box: Int? = nil, single: Int? = nil) {
        func valid(_ v: Int?) -> Int? { v.flatMap { (1...100).contains($0) ? $0 : nil } }
        self.left = valid(left); self.right = valid(right); self.box = valid(box); self.single = valid(single)
    }

    /// One number for the pair: the lower bud, which runs out first. Never the case.
    var headphones: Int? { [left, right].compactMap { $0 }.min() ?? single }
}

struct DeviceEvent: Equatable {
    var name: String
    var connected: Bool
    var battery = DeviceBattery()
    var symbol: String
    /// Shown as the connect animation (battery and model beside the notch) instead of the peek wings (decided when posting).
    var card = false
    /// The AirPods/Beats model (exact or guessed from the name); nil for anything else.
    var model: HeadphoneModel?
    /// The model came from the product ID; a name guess ("Beats Studio3" → Studio Pro) doesn't know the generation.
    var exactModel: Bool

    init(name: String, connected: Bool, battery: DeviceBattery = DeviceBattery(), symbol: String? = nil,
         card: Bool = false, model: HeadphoneModel? = nil, exactModel: Bool = false) {   // fail safe: a guess never names a generation
        self.name = name; self.connected = connected; self.battery = battery
        self.symbol = symbol ?? model?.symbol ?? "headphones"
        self.card = card; self.model = model; self.exactModel = exactModel
    }

    /// AirPods and Beats only; a generic audio device (speaker, car kit) keeps the peek.
    var isAirPodsOrBeats: Bool { model != nil }
}

final class BluetoothMonitor: NSObject {
    private let model: IslandModel
    private let preferences: Preferences
    /// Connected before launch: registering reports them at once, which isn't a connection worth showing.
    private var launchConnected: Set<String> = []
    private var lastAnnounced: [String: Date] = [:]
    private var disconnectTokens: [String: IOBluetoothUserNotification] = [:]
    nonisolated(unsafe) private var connectToken: IOBluetoothUserNotification?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    deinit { connectToken?.unregister() }

    func start() {
        guard connectToken == nil else { return }
        for device in (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? [] where device.isConnected() {
            launchConnected.insert(device.addressString ?? "")
            watchDisconnect(device)
        }
        connectToken = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
        // Only for that first burst: AirPods' disconnect often never arrives, which would mute them for good.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.launchConnected = []
        }
    }

    private func watchDisconnect(_ device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        disconnectTokens[address]?.unregister()
        disconnectTokens[address] = device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
    }

    // IOBluetooth delivers these callbacks off the main thread.
    @objc nonisolated private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        Task { @MainActor in handleConnected(device) }
    }

    @objc nonisolated private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        nonisolated(unsafe) let device = device
        Task { @MainActor in handleDisconnected(device) }
    }

    private func handleConnected(_ device: IOBluetoothDevice) {
        watchDisconnect(device)
        guard !launchConnected.contains(device.addressString ?? "") else { return }
        announceLater(device)
    }

    private func announceLater(_ device: IOBluetoothDevice) {
        Task {
            try? await Task.sleep(for: .seconds(1.5))   // battery values arrive late
            guard device.isConnected() else { return }   // gone again meanwhile: the Disconnected peek stands
            announce(device)
        }
    }

    /// The sound moved to a Bluetooth device. AirPods stay linked in the background, so for them this, not the
    /// Bluetooth link, is what "connecting" looks like.
    func outputBecame(_ address: String) {
        guard let device = IOBluetoothDevice(addressString: address) else { return }
        watchDisconnect(device)
        if event(device, connected: true).battery.headphones != nil { announce(device) } else { announceLater(device) }
    }

    private func announce(_ device: IOBluetoothDevice) {
        let key = (device.addressString ?? "").lowercased(), now = Date()
        guard Self.shouldAnnounce(now: now, last: lastAnnounced[key]) else { return }
        lastAnnounced[key] = now
        post(event(device, connected: true))
    }

    /// Link and sound arrive seconds apart, and the sound can hop back and forth: one animation for all of it.
    static func shouldAnnounce(now: Date, last: Date?) -> Bool {
        last.map { now.timeIntervalSince($0) > 8 } ?? true
    }

    private func handleDisconnected(_ device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        launchConnected.remove(address)
        lastAnnounced[address.lowercased()] = nil
        disconnectTokens.removeValue(forKey: address)?.unregister()
        post(event(device, connected: false))
    }

    private func event(_ device: IOBluetoothDevice, connected: Bool) -> DeviceEvent {
        // The private getDisplayName is the name the user gave it ("peta⚡️"); `name` is what the device reports ("AirPods Pro").
        let custom = device.responds(to: Selector(("getDisplayName"))) ? device.value(forKey: "displayName") as? String : nil
        let name = custom ?? device.name ?? "Bluetooth Device"
        let battery = connected ? DeviceBattery(
            left: number(device, "batteryPercentLeft"), right: number(device, "batteryPercentRight"),
            case: number(device, "batteryPercentCase"), single: number(device, "batteryPercentSingle")) : DeviceBattery()
        let vendor = number(device, "vendorID"), product = number(device, "productID")
        let model = HeadphoneModel.detect(vendor: vendor, product: product,
                                           name: [custom, device.name].compactMap { $0 }.joined(separator: " "))
        return DeviceEvent(name: name, connected: connected, battery: battery,
                           symbol: model?.symbol ?? Self.symbol(name: name, major: UInt32(device.deviceClassMajor),
                                                                minor: UInt32(device.deviceClassMinor)),
                           model: model, exactModel: HeadphoneModel.exact(vendor: vendor, product: product) != nil)
    }

    /// Also called by the --test-device hook.
    func post(_ event: DeviceEvent) {
        guard preferences.isEnabled(.systemHUD), preferences.enabledHUDs.contains(.bluetooth) else { return }
        var event = event
        event.card = Self.showsCard(event, enabled: preferences.airPods3D)
        // An id per device: a mouse going to sleep must not take the headphones' animation away.
        model.post(IslandActivity(id: "hud.bluetooth.\(event.name)", priority: Self.priority(of: event), duration: 4, kind: .device(event),
                                  tint: event.connected ? .green : .white))
    }

    /// The connect animation plays out over battery, Claude, Focus, notification and score popups (30–35), but not over
    /// a low battery warning (37) or a key the user just pressed (Caps Lock 40, volume and brightness 50).
    static func priority(of event: DeviceEvent) -> Int { event.card ? 36 : 30 }

    /// The connect animation is only for AirPods or Beats connecting; everything else (and every disconnect) gets the peek.
    static func showsCard(_ event: DeviceEvent, enabled: Bool) -> Bool {
        enabled && event.connected && event.isAirPodsOrBeats
    }

    /// Private KVC keys (batteryPercent*, vendorID, productID); 0 or missing means unknown.
    private func number(_ device: IOBluetoothDevice, _ key: String) -> Int? {
        guard device.responds(to: Selector(key)) else { return nil }
        return (device.value(forKey: key) as? NSNumber)?.intValue
    }

    /// major: Bluetooth class-of-device major (4 audio, 5 peripheral); for peripherals minor bit 0x10 = keyboard, 0x20 = pointing.
    static func symbol(name: String, major: UInt32, minor: UInt32) -> String {
        let n = name.lowercased()
        if n.contains("trackpad") { return "rectangle.and.hand.point.up.left.fill" }
        if n.contains("mouse") { return "computermouse.fill" }
        if n.contains("keyboard") { return "keyboard.fill" }
        if major == 4 { return "headphones" }
        if major == 5 {
            if minor & 0x10 != 0 { return "keyboard.fill" }
            if minor & 0x20 != 0 { return "computermouse.fill" }
        }
        return "dot.radiowaves.left.and.right"
    }
}
