import AppKit
import CoreGraphics

/// NX_KEYTYPE_* codes carried by NX_SYSDEFINED events.
enum MediaKey: Int {
    case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    case illuminationUp = 21, illuminationDown = 22
}

/// data1 layout of an NX_SUBTYPE_AUX_CONTROL_BUTTONS event: keyCode<<16 | keyState<<8 | repeat flag.
func decodeMediaKeyData(_ data1: Int) -> (keyCode: Int, isDown: Bool) {
    ((data1 & 0xFFFF0000) >> 16, ((data1 & 0xFF00) >> 8) == 0xA)
}

/// Session event tap for media keys. Needs Accessibility; the owner decides when to install.
final class MediaKeyTap {
    /// Return true to swallow the key (macOS then never sees it, so no system HUD).
    var onKey: ((MediaKey, CGEventFlags) -> Bool)?

    private(set) var isInstalled = false
    /// Installed and not disabled by the system (e.g. after Accessibility was revoked).
    var isActive: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var swallowedKeyCodes: Set<Int> = []

    private static let sysDefined = CGEventType(rawValue: 14)!   // NX_SYSDEFINED

    @discardableResult
    func install() -> Bool {
        guard !isInstalled else { return true }
        // Media keys only. Caps Lock comes from an NSEvent monitor instead: a blocking tap on flagsChanged
        // would make every modifier press system-wide wait on our main thread.
        let mask: CGEventMask = 1 << Self.sysDefined.rawValue
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: mediaKeyTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        isInstalled = true
        return true
    }

    func uninstall() {
        guard isInstalled, let port, let source else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(port)
        self.port = nil
        self.source = nil
        isInstalled = false
    }

    deinit {
        // Not isolated; the tap callback only runs on the main run loop, which is where we are being released.
        MainActor.assumeIsolated { uninstall() }
    }

    /// Returns true when the event should be swallowed.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        case Self.sysDefined:
            guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return false }
            let (code, isDown) = decodeMediaKeyData(ns.data1)
            guard let key = MediaKey(rawValue: code) else { return false }
            if isDown {
                let consumed = onKey?(key, event.flags) ?? false
                if consumed { swallowedKeyCodes.insert(code) }
                return consumed
            }
            // Swallow the matching key-up too so macOS never sees half a keypress.
            return swallowedKeyCodes.remove(code) != nil
        default:
            return false
        }
    }
}

private nonisolated func mediaKeyTapCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                                             _ info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(info).takeUnretainedValue()
    // The run-loop source lives on the main run loop, so this is the main thread.
    nonisolated(unsafe) let unsafeEvent = event
    let swallow = MainActor.assumeIsolated { tap.handle(type, unsafeEvent) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
