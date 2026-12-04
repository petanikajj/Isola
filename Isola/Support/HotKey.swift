import Carbon.HIToolbox

/// Global hot key (Carbon RegisterEventHotKey; needs no permission). Keep the object alive to keep the key.
final class HotKey {
    static let keyD = UInt32(kVK_ANSI_D)
    static let keyA = UInt32(kVK_ANSI_A)
    static let controlOption = UInt32(controlKey | optionKey)

    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false

    private var ref: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        Self.installHandler()
        id = Self.nextID
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x49534F4C), id: id) // 'ISOL'
        guard RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return nil }
        Self.nextID += 1
        self.ref = ref
        Self.handlers[id] = handler
    }

    isolated deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.handlers[id] = nil
    }

    /// One shared handler for every key, dispatching by id. Carbon delivers on the main thread.
    private static func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            guard let event, GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(0x686B6964), nil, // typeEventHotKey ('hkid') isn't imported
                                               MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID) == noErr
            else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { HotKey.handlers[hotKeyID.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
