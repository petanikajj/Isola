import Foundation
import IOKit.ps

struct BatterySnapshot: Equatable {
    var percent: Int
    var onAC: Bool
    var charging: Bool
    var charged: Bool
}

enum BatteryEvent: Equatable { case pluggedIn, unplugged, fullyCharged, low, critical }

final class BatteryMonitor {
    private let model: IslandModel
    private let preferences: Preferences
    private var last: BatterySnapshot?
    nonisolated(unsafe) private var source: CFRunLoopSource?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    deinit {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    func start() {
        guard source == nil, let first = Self.read() else { return }   // no battery -> nothing to do
        last = first
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        source = src
    }

    private func refresh() {
        guard let new = Self.read() else { return }
        let events = Self.events(from: last, to: new)
        last = new
        guard preferences.isEnabled(.systemHUD), preferences.enabledHUDs.contains(.battery) else { return }
        for event in events { post(event, new) }
    }

    private func post(_ event: BatteryEvent, _ s: BatterySnapshot) {
        let label: String
        var tint = ActivityTint.white
        switch event {
        case .pluggedIn: label = s.charging ? "Charging" : "Plugged in"; tint = .green
        case .unplugged: label = "On battery"
        case .fullyCharged: label = "Fully charged"; tint = .green
        case .low, .critical: label = "Low battery"; tint = .red
        }
        model.post(IslandActivity(
            id: "hud.battery", priority: Self.priority(of: event), duration: 3,
            kind: .hud(symbol: Self.symbol(for: s), value: Double(s.percent) / 100, label: label),
            tint: tint))
    }

    /// A warning interrupts the headphones' connect animation (36); plugging in or out doesn't.
    static func priority(of event: BatteryEvent) -> Int {
        switch event {
        case .low, .critical: 37
        case .pluggedIn, .unplugged, .fullyCharged: 30
        }
    }

    static func symbol(for s: BatterySnapshot) -> String {
        if s.onAC { return s.charging || s.charged ? "battery.100.bolt" : "powerplug.fill" }
        switch s.percent {
        case 88...: return "battery.100"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default: return "battery.0"
        }
    }

    /// Thresholds fire once per downward crossing while on battery; the first snapshot is silent.
    static func events(from old: BatterySnapshot?, to new: BatterySnapshot) -> [BatteryEvent] {
        guard let old else { return [] }
        var out: [BatteryEvent] = []
        if !old.onAC && new.onAC { out.append(.pluggedIn) }
        if old.onAC && !new.onAC { out.append(.unplugged) }
        if new.charged && !old.charged { out.append(.fullyCharged) }
        if !new.onAC {
            if old.percent > 10 && new.percent <= 10 { out.append(.critical) }
            else if old.percent > 20 && new.percent <= 20 { out.append(.low) }
        }
        return out
    }

    static func read() -> BatterySnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int else { continue }
            let maxCapacity = d[kIOPSMaxCapacityKey] as? Int ?? 100
            return BatterySnapshot(
                percent: maxCapacity > 0 ? current * 100 / maxCapacity : current,
                onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                charged: d[kIOPSIsChargedKey] as? Bool ?? false)
        }
        return nil
    }
}
