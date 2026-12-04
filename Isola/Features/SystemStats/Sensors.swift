import Foundation
import IOKit

nonisolated struct Temps: Equatable, Sendable {
    var cpu: Double
    var gpu: Double?
    /// The chip has GPU sensors. They read nonsense while the GPU is powered down, so `gpu` can still be nil.
    var hasGPU = false
}

/// Die temperatures and fan speeds. Both use private/undocumented interfaces (IOHIDEventSystemClient and
/// the AppleSMC user client), so everything is resolved at runtime and every failure just yields nil / [].
/// Not thread-safe by itself, so the public readers take a lock (samples can briefly overlap after a cancel).
nonisolated final class Sensors: @unchecked Sendable {
    static let shared = Sensors()

    private typealias Create = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatching = @convention(c) (UnsafeRawPointer, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias FloatValue = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private struct HID {
        let client: UnsafeMutableRawPointer
        let copyServices: CopyServices
        let copyProperty: CopyProperty
        let copyEvent: CopyEvent
        let floatValue: FloatValue
    }

    private let hid: HID?
    private var smc: io_connect_t = 0
    /// SMC "Tg**" keys: the GPU sensors on chips whose HID sensors carry no GPU name (M4). Found once.
    private var gpuKeys: [String]?
    /// Bridges the moments the GPU is powered down, so the reading doesn't blink on and off.
    private var lastGPU: (celsius: Double, time: Date)?
    private let lock = NSLock()

    private init() {
        hid = Self.makeHID()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        if service != 0 {
            if IOServiceOpen(service, mach_task_self_, 0, &smc) != KERN_SUCCESS { smc = 0 }
            IOObjectRelease(service)
        }
    }

    private static func makeHID() -> HID? {
        guard let lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let create = dlsym(lib, "IOHIDEventSystemClientCreate"),
              let setMatching = dlsym(lib, "IOHIDEventSystemClientSetMatching"),
              let services = dlsym(lib, "IOHIDEventSystemClientCopyServices"),
              let property = dlsym(lib, "IOHIDServiceClientCopyProperty"),
              let event = dlsym(lib, "IOHIDServiceClientCopyEvent"),
              let value = dlsym(lib, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault) else { return nil }
        // Apple vendor usage page 0xff00, usage 5 = temperature sensors.
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = unsafeBitCast(setMatching, to: SetMatching.self)(client, matching)
        return HID(client: client, copyServices: unsafeBitCast(services, to: CopyServices.self),
                   copyProperty: unsafeBitCast(property, to: CopyProperty.self),
                   copyEvent: unsafeBitCast(event, to: CopyEvent.self),
                   floatValue: unsafeBitCast(value, to: FloatValue.self))
    }

    // MARK: Temperature

    func temperatures() -> Temps? {
        lock.lock(); defer { lock.unlock() }
        guard let hid, let list = hid.copyServices(hid.client)?.takeRetainedValue() else { return nil }
        var readings: [(name: String, celsius: Double)] = []
        for i in 0..<CFArrayGetCount(list) {
            guard let service = CFArrayGetValueAtIndex(list, i),
                  let name = hid.copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = hid.copyEvent(service, 15, 0, 0) else { continue }   // 15 = kIOHIDEventTypeTemperature
            readings.append((name, hid.floatValue(event, 15 << 16)))
            Unmanaged<AnyObject>.fromOpaque(event).release()
        }
        guard var temps = Self.pick(readings) else { return nil }
        if !temps.hasGPU {
            temps.gpu = smcGPU()
            temps.hasGPU = !(gpuKeys ?? []).isEmpty
        }
        if let gpu = temps.gpu {
            lastGPU = (gpu, Date())
        } else if let lastGPU, Date().timeIntervalSince(lastGPU.time) < 30 {
            temps.gpu = lastGPU.celsius
        }
        return temps
    }

    /// Hottest SMC GPU sensor, for Macs whose HID list has none.
    private func smcGPU() -> Double? {
        guard smc != 0 else { return nil }
        if gpuKeys == nil { gpuKeys = smcKeys().filter { $0.hasPrefix("Tg") } }
        return gpuKeys?.compactMap(smcFloat).map(Double.init).filter { (10...130).contains($0) }.max()
    }

    /// Hottest CPU die sensor ("PMU tdie*", "pACC"/"eACC" cluster sensors) and GPU sensor.
    /// Values outside 10...130 are sensor glitches (-/0 while a block is off).
    static func pick(_ readings: [(name: String, celsius: Double)]) -> Temps? {
        let valid = readings.filter { (10...130).contains($0.celsius) }
        let cpu = valid.filter { $0.name.contains("tdie") || $0.name.contains("ACC") || $0.name.contains("CPU") }
            .map(\.celsius).max()
        guard let cpu else { return nil }
        return Temps(cpu: cpu, gpu: valid.filter { $0.name.contains("GPU") }.map(\.celsius).max(),
                     hasGPU: readings.contains { $0.name.contains("GPU") })
    }

    // MARK: Fans (AppleSMC)

    func fanSpeeds() -> [Int] {
        lock.lock(); defer { lock.unlock() }
        guard smc != 0, let count = smcRead("FNum")?.first else { return [] }
        return (0..<Int(count)).compactMap { i in
            guard let rpm = smcFloat("F\(i)Ac") else { return nil }
            return rpm >= 0 ? Int(rpm) : nil
        }
    }

    /// "flt " on Apple silicon: little-endian Float32.
    private func smcFloat(_ key: String) -> Float? {
        guard let bytes = smcRead(key), bytes.count == 4 else { return nil }
        let value = Float(bitPattern: bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) })
        return value.isFinite ? value : nil
    }

    /// Every SMC key name ("#KEY" holds the count; command 8 reads the key at an index, passed as data32 at 44).
    private func smcKeys() -> [String] {
        guard let raw = smcRead("#KEY"), raw.count == 4 else { return [] }
        let count = raw.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (0..<min(count, 10_000)).compactMap { index in
            var input = [UInt8](repeating: 0, count: 80)
            input.withUnsafeMutableBytes { $0.storeBytes(of: index, toByteOffset: 44, as: UInt32.self) }
            input[42] = 8
            var output = [UInt8](repeating: 0, count: 80)
            var size = 80
            let status = input.withUnsafeBytes { IOConnectCallStructMethod(smc, 2, $0.baseAddress, 80, &output, &size) }
            guard status == KERN_SUCCESS, output[40] == 0 else { return nil }
            let key = output.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return String(bytes: (0..<4).map { UInt8(key >> (24 - 8 * $0) & 0xff) }, encoding: .ascii)
        }
    }

    /// SMCKeyData is an 80-byte struct; offsets: key 0, keyInfo.dataSize 28, result 40, data8 (command) 42, bytes 48.
    private func smcRead(_ key: String) -> [UInt8]? {
        func call(_ input: [UInt8]) -> [UInt8]? {
            var output = [UInt8](repeating: 0, count: 80)
            var size = 80
            let status = input.withUnsafeBytes { IOConnectCallStructMethod(smc, 2, $0.baseAddress, 80, &output, &size) }
            return status == KERN_SUCCESS && output[40] == 0 ? output : nil
        }
        var input = [UInt8](repeating: 0, count: 80)
        input.withUnsafeMutableBytes { $0.storeBytes(of: key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, as: UInt32.self) }
        input[42] = 9                                                    // get key info
        guard let info = call(input) else { return nil }
        let length = info.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
        guard (1...32).contains(length) else { return nil }
        input.withUnsafeMutableBytes { $0.storeBytes(of: length, toByteOffset: 28, as: UInt32.self) }
        input[42] = 5                                                    // read key
        guard let out = call(input) else { return nil }
        return Array(out[48..<48 + Int(length)])
    }
}
