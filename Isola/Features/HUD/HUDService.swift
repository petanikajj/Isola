import AppKit

/// Pure maths for the HUD keys, kept separate so it can be tested.
enum HUDLevel {
    /// macOS steps in 1/16; Option+Shift gives quarter steps (1/64).
    static func stepSize(fine: Bool) -> Float { fine ? 1.0 / 64 : 1.0 / 16 }

    static func isFine(_ flags: CGEventFlags) -> Bool { flags.contains(.maskAlternate) && flags.contains(.maskShift) }

    /// ⌥ or ⌃ with a key opens its settings pane or drives another display: macOS's business. ⌥⇧ is the fine step.
    static func belongsToSystem(_ flags: CGEventFlags) -> Bool {
        flags.contains(.maskControl) || flags.contains(.maskAlternate) && !flags.contains(.maskShift)
    }

    /// Moves to the next grid line above/below `value` (so 0.53 goes to 0.5625, not 0.5925), clamped to 0...1.
    static func step(_ value: Float, up: Bool, fine: Bool) -> Float {
        let size = stepSize(fine: fine)
        let slots = value / size
        let target = up ? (slots + 1e-4).rounded(.down) + 1 : (slots - 1e-4).rounded(.up) - 1
        return min(max(target * size, 0), 1)
    }

    /// Volume up unmutes; the mute key toggles; volume down leaves the mute state alone.
    static func volumeStep(value: Float, muted: Bool, key: MediaKey, fine: Bool) -> (value: Float, muted: Bool) {
        switch key {
        case .soundUp: (step(value, up: true, fine: fine), false)
        case .soundDown: (step(value, up: false, fine: fine), muted)
        default: (value, !muted)
        }
    }

    /// A new output brings its own level along: that isn't someone changing the volume, unless a key was just pressed.
    static func showsVolume(sinceOutputChange: TimeInterval, sinceKey: TimeInterval) -> Bool {
        sinceOutputChange > 3 || sinceKey < 1
    }

    static func volumeSymbol(value: Float, muted: Bool) -> String {
        if muted { return "speaker.slash.fill" }
        if value <= 0 { return "speaker.fill" }
        return value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

final class HUDService {
    private let model: IslandModel
    private let preferences: Preferences
    private let tap = MediaKeyTap()
    private var audioObserver: AudioObserver?
    private var lastOutput = AudioDevices.defaultOutput()
    private var outputChangedAt = Date.distantPast
    private var volumeKeyAt = Date.distantPast
    private var flagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var capsLockOn = NSEvent.modifierFlags.contains(.capsLock)

    private let battery: BatteryMonitor
    let bluetooth: BluetoothMonitor   // AppDelegate posts the --test-device events through it
    private let focus: FocusMonitor
    private let privacy: PrivacyMonitor

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
        battery = BatteryMonitor(model: model, preferences: preferences)
        bluetooth = BluetoothMonitor(model: model, preferences: preferences)
        focus = FocusMonitor(model: model, preferences: preferences)
        privacy = PrivacyMonitor(model: model, preferences: preferences)
    }

    func start() {
        tap.onKey = { [weak self] key, flags in self?.handle(key, flags) ?? false }

        // Global monitors don't fire while Isola itself is key, so a local one covers that case.
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            MainActor.assumeIsolated { self?.handleFlags(flags) }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            MainActor.assumeIsolated { self?.handleFlags(flags) }
            return event
        }

        audioObserver = AudioDevices.observe { [weak self] event in
            switch event {
            case .outputVolumeChanged: self?.volumeChangedElsewhere()
            case .defaultOutputChanged: self?.outputChanged()
            default: break
            }
        }

        battery.start()
        privacy.start()

        // Settings has the Grant button; we just wait for the permission to show up. Keep checking
        // afterwards: revoking and re-granting Accessibility kills the tap silently.
        Task { [weak self] in
            while let self {
                // Not before they're wanted: one asks for Bluetooth access, the other reads the Focus database.
                if self.isEnabled(.bluetooth) { self.bluetooth.start() }
                if self.isEnabled(.focus) { self.focus.start() }
                if AXIsProcessTrusted(), self.preferences.isEnabled(.systemHUD) {
                    if !self.tap.isActive { self.tap.uninstall(); self.tap.install() }
                } else if self.tap.isInstalled {
                    self.tap.uninstall()
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: Keys

    private func isEnabled(_ kind: HUDKind) -> Bool {
        preferences.isEnabled(.systemHUD) && preferences.enabledHUDs.contains(kind)
    }

    /// True when the key was handled here and must not reach macOS.
    private func handle(_ key: MediaKey, _ flags: CGEventFlags) -> Bool {
        if [.soundUp, .soundDown, .mute].contains(key) { volumeKeyAt = Date() }
        if HUDLevel.belongsToSystem(flags) { return false }
        // With the island hidden (fullscreen, no notch) there'd be no feedback at all: leave the key to macOS.
        guard preferences.replaceSystemHUD, model.isShown else {
            // macOS keeps its own overlay; still show ours for brightness/backlight once the value has
            // changed (volume is already covered by the Core Audio observer).
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                self?.showCurrentLevel(for: key)
            }
            return false
        }
        let fine = HUDLevel.isFine(flags)
        switch key {
        case .soundUp, .soundDown, .mute: return adjustVolume(key, fine: fine)
        case .brightnessUp, .brightnessDown: return adjustBrightness(up: key == .brightnessUp, fine: fine)
        case .illuminationUp, .illuminationDown: return adjustBacklight(up: key == .illuminationUp, fine: fine)
        }
    }

    private func adjustVolume(_ key: MediaKey, fine: Bool) -> Bool {
        // No settable volume (some HDMI outputs): leave it to macOS.
        guard isEnabled(.volume), let device = AudioDevices.defaultOutput(),
              let current = AudioDevices.volume(of: device) else { return false }
        let muted = AudioDevices.isMuted(device)
        let next = HUDLevel.volumeStep(value: current, muted: muted, key: key, fine: fine)
        // A device without a mute control: let macOS handle the mute key rather than fake a mute.
        if next.muted != muted, !AudioDevices.setMuted(next.muted, of: device), key == .mute { return false }
        if next.value != current { AudioDevices.setVolume(next.value, of: device) }
        postVolume(next.value, muted: next.muted)
        tick()
        return true
    }

    private func adjustBrightness(up: Bool, fine: Bool) -> Bool {
        guard isEnabled(.brightness), let current = Brightness.get() else { return false }
        let next = HUDLevel.step(current, up: up, fine: fine)
        Brightness.set(next)
        post("hud.brightness", priority: 50, symbol: next < 0.3 ? "sun.min.fill" : "sun.max.fill", value: next, label: "Brightness")
        tick()
        return true
    }

    private func adjustBacklight(up: Bool, fine: Bool) -> Bool {
        guard isEnabled(.keyboardBacklight), let current = KeyboardBacklight.get() else { return false }
        let next = HUDLevel.step(current, up: up, fine: fine)
        KeyboardBacklight.set(next)
        post("hud.backlight", priority: 50, symbol: next < 0.3 ? "light.min" : "light.max", value: next, label: "Keyboard")
        tick()
        return true
    }

    private func showCurrentLevel(for key: MediaKey) {
        switch key {
        case .brightnessUp, .brightnessDown:
            guard isEnabled(.brightness), let v = Brightness.get() else { return }
            post("hud.brightness", priority: 50, symbol: v < 0.3 ? "sun.min.fill" : "sun.max.fill", value: v, label: "Brightness")
        case .illuminationUp, .illuminationDown:
            guard isEnabled(.keyboardBacklight), let v = KeyboardBacklight.get() else { return }
            post("hud.backlight", priority: 50, symbol: v < 0.3 ? "light.min" : "light.max", value: v, label: "Keyboard")
        case .soundUp, .soundDown, .mute:
            break
        }
    }

    /// Also called by the --test-output hook. macOS repeats the notification for the same output, e.g. on wake.
    func outputChanged(force: Bool = false) {
        let output = AudioDevices.defaultOutput()
        guard output != lastOutput || force else { return }
        lastOutput = output
        outputChangedAt = Date()
        if let id = output, let address = AudioDevices.bluetoothAddress(of: id) {
            bluetooth.outputBecame(address)
        }
    }

    private func volumeChangedElsewhere() {
        let now = Date()
        guard HUDLevel.showsVolume(sinceOutputChange: now.timeIntervalSince(outputChangedAt),
                                   sinceKey: now.timeIntervalSince(volumeKeyAt)) else { return }
        guard isEnabled(.volume), let device = AudioDevices.defaultOutput(),
              let value = AudioDevices.volume(of: device) else { return }
        postVolume(value, muted: AudioDevices.isMuted(device))
    }

    private func postVolume(_ value: Float, muted: Bool) {
        post("hud.volume", priority: 50, symbol: HUDLevel.volumeSymbol(value: value, muted: muted),
             value: muted ? 0 : Double(value), label: muted ? "Volume muted" : "Volume")
    }

    private func post(_ id: String, priority: Int, symbol: String, value: Float, label: String) {
        post(id, priority: priority, symbol: symbol, value: Double(value), label: label)
    }

    private func post(_ id: String, priority: Int, symbol: String, value: Double, label: String) {
        model.post(IslandActivity(id: id, priority: priority, duration: 1.5,
                                  kind: .hud(symbol: symbol, value: value, label: label)))
    }

    private func tick() {
        Haptics.play(.levelSteps, preferences)
    }

    // MARK: Caps Lock

    private func handleFlags(_ flags: CGEventFlags) {
        let on = flags.contains(.maskAlphaShift)
        guard on != capsLockOn else { return }
        capsLockOn = on
        guard isEnabled(.capsLock) else { return }
        model.post(IslandActivity(id: "hud.capslock", priority: 40, duration: 1.5,
                                  kind: .message(symbol: on ? "capslock.fill" : "capslock",
                                                 title: on ? "Caps Lock On" : "Caps Lock Off", subtitle: nil),
                                  mark: .toggle(on)))
    }
}
