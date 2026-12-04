import AppKit
import ObjectiveC

/// Built-in display brightness through the private DisplayServices framework. Everything is nil-safe.
enum Brightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getFn: Get? = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Get.self) }
    private static let setFn: Set? = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Set.self) }

    private static var displayID: CGDirectDisplayID {
        let number = NotchGeometry.current()?.0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
    }

    static func get() -> Float? {
        var value: Float = 0
        guard let getFn, getFn(displayID, &value) == 0 else { return nil }
        return value
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let setFn else { return false }
        return setFn(displayID, min(max(value, 0), 1)) == 0
    }
}

/// Keyboard backlight via CoreBrightness' private KeyboardBrightnessClient.
enum KeyboardBacklight {
    private typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Set = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private static let keyboardID: UInt64 = 1
    private static let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private static let setSel = NSSelectorFromString("setBrightness:forKeyboard:")

    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let object = cls.init()
        return object.responds(to: getSel) && object.responds(to: setSel) ? object : nil
    }()

    static func get() -> Float? {
        guard let client else { return nil }
        let fn = unsafeBitCast(client.method(for: getSel), to: Get.self)
        return fn(client, getSel, keyboardID)
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let client else { return false }
        let fn = unsafeBitCast(client.method(for: setSel), to: Set.self)
        return fn(client, setSel, min(max(value, 0), 1), keyboardID)
    }
}
