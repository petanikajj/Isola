import AppKit
import Darwin
import IOKit
import Observation

// MARK: Raw readings (taken off the main actor)

nonisolated struct CPUTicks: Equatable, Sendable {
    var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
}

nonisolated struct MemoryInfo: Equatable, Sendable {
    var used: UInt64, app: UInt64, compressed: UInt64, total: UInt64
    var fraction: Double { total == 0 ? 0 : Double(used) / Double(total) }
}

nonisolated struct IfBytes: Equatable, Sendable { var rx: UInt32, tx: UInt32 }   // if_data counters are 32-bit

nonisolated struct DiskInfo: Equatable, Sendable {
    var free: Int64, total: Int64
    var used: Int64 { max(total - free, 0) }
}

nonisolated enum MemoryPressure: Equatable, Sendable {
    case normal, warn, critical

    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical.
    init(level: Int32) {
        switch level {
        case 2: self = .warn
        case 4: self = .critical
        default: self = .normal
        }
    }
}

nonisolated struct ProcessLoad: Equatable, Sendable, Identifiable {
    var name: String
    var percent: Double
    var id: String { name }
}

nonisolated struct Needs: Equatable, Sendable {
    /// What to read (shown items plus whatever the enabled alerts need).
    var kinds: Set<MenuBarItemKind> = []
    /// A stats item is on screen: sample every 3 s. Otherwise alerts alone sample every 15 s.
    var shown = false
    var hog = false
    var memoryAlert = false
    var temperatureAlert = false
    var isEmpty: Bool { kinds.isEmpty && !hog }
    var interval: TimeInterval { shown ? 3 : 15 }
}

/// Fields are nil when nothing needed them this sample.
nonisolated struct Raw: Sendable {
    var cpu: [CPUTicks]?
    var memory: MemoryInfo?
    var pressure: MemoryPressure?
    var gpu: Double?
    var net: [String: IfBytes]?
    var vpn: Bool
    var temps: Temps?
    var fans: [Int]
    var disk: DiskInfo?
}

// MARK: Pure logic

nonisolated enum StatsMath {
    /// Hysteresis for the CPU menu bar label (see SystemStats.cpuLabelValue).
    nonisolated static func labelShouldMove(shown: Double, new: Double) -> Bool { abs(new - shown) >= 3 }

    /// CPU °C the "Your Mac is hot" alert fires at (sustained); the Usage tab tints red from here too.
    nonisolated static let hotCelsius = 95.0

    /// Total and per-core busy % from two tick snapshots. Tick counters wrap, hence &-.
    static func cpuLoad(prev: [CPUTicks], now: [CPUTicks]) -> (total: Double, cores: [Double]) {
        guard prev.count == now.count, !now.isEmpty else { return (0, []) }
        var busySum: UInt64 = 0, allSum: UInt64 = 0
        let cores = zip(prev, now).map { p, n -> Double in
            let busy = UInt64(n.user &- p.user) + UInt64(n.system &- p.system) + UInt64(n.nice &- p.nice)
            let all = busy + UInt64(n.idle &- p.idle)
            busySum += busy; allSum += all
            return all == 0 ? 0 : Double(busy) / Double(all) * 100
        }
        return (allSum == 0 ? 0 : Double(busySum) / Double(allSum) * 100, cores)
    }

    /// Bytes/s down and up, summed over interfaces present in both snapshots.
    static func netRate(prev: [String: IfBytes], now: [String: IfBytes], seconds: Double) -> (down: Double, up: Double) {
        guard seconds > 0 else { return (0, 0) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        for (name, n) in now {
            guard let p = prev[name] else { continue }
            rx += UInt64(n.rx &- p.rx); tx += UInt64(n.tx &- p.tx)
        }
        return (Double(rx) / seconds, Double(tx) / seconds)
    }

    /// CPU % per pid (100 = one full core) from cumulative CPU nanoseconds. New pids have no baseline yet.
    static func pidPercents(prev: [pid_t: UInt64], now: [pid_t: UInt64], seconds: Double) -> [pid_t: Double] {
        guard seconds > 0 else { return [:] }
        var out: [pid_t: Double] = [:]
        for (pid, ns) in now {
            guard let before = prev[pid], ns >= before else { continue }
            out[pid] = Double(ns - before) / (seconds * 1e9) * 100
        }
        return out
    }

    /// Sums per-pid % into per-app %, ignoring idle pids so names are only resolved for busy ones.
    static func aggregate(_ percents: [pid_t: Double], minimum: Double = 0.5, name: (pid_t) -> String) -> [String: Double] {
        var out: [String: Double] = [:]
        for (pid, p) in percents where p >= minimum { out[name(pid), default: 0] += p }
        return out
    }
}

/// Apps above `threshold` % continuously for `sustain` seconds.
nonisolated struct HogTracker {
    private var since: [String: Date] = [:]

    mutating func update(_ percent: [String: Double], now: Date, threshold: Double = 80,
                         sustain: TimeInterval = 60) -> [ProcessLoad] {
        since = since.filter { percent[$0.key, default: 0] > threshold }
        var hogs: [ProcessLoad] = []
        for (name, p) in percent where p > threshold {
            let start = since[name] ?? now
            since[name] = start
            if now.timeIntervalSince(start) >= sustain { hogs.append(ProcessLoad(name: name, percent: p)) }
        }
        return hogs.sorted { $0.percent > $1.percent }
    }
}

nonisolated struct Cooldown {
    private var last: [String: Date] = [:]

    mutating func allow(_ key: String, now: Date, interval: TimeInterval) -> Bool {
        if let l = last[key], now.timeIntervalSince(l) < interval { return false }
        last[key] = now
        return true
    }
}

/// True once a condition has held continuously for `seconds`.
nonisolated struct Sustained {
    private var since: Date?

    mutating func update(_ on: Bool, now: Date, seconds: TimeInterval) -> Bool {
        guard on else { since = nil; return false }
        let start = since ?? now
        since = start
        return now.timeIntervalSince(start) >= seconds
    }
}

nonisolated enum StatsFormat {
    private static func scaled(_ bps: Double, units: [String], space: String) -> String {
        var v = max(bps, 0), i = 0
        while v >= 999.5 && i < units.count - 1 { v /= 1000; i += 1 }   // 999.5 would round to "1000"
        let number = (i == 0 || v >= 9.95) ? String(Int(v.rounded())) : String(format: "%.1f", v)
        return number + space + units[i]
    }

    /// "1.2 MB/s"
    static func rate(_ bps: Double) -> String { scaled(bps, units: ["B/s", "KB/s", "MB/s", "GB/s"], space: " ") }
    /// "1.2M"
    static func compactRate(_ bps: Double) -> String { scaled(bps, units: ["B", "K", "M", "G"], space: "") }
    static func networkLabel(down: Double, up: Double) -> String { "↓\(compactRate(down)) ↑\(compactRate(up))" }
    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }
    static func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
    /// RAM in binary units, so 16 GB reads as Activity Monitor and About This Mac show it.
    static func memory(_ n: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .memory) }

    static func temperature(_ celsius: Double, unit: TemperatureUnit) -> String {
        var value = celsius
        if case .fahrenheit = unit { value = celsius * 9 / 5 + 32 }
        return "\(Int(value.rounded()))°"
    }
}

// MARK: Service

@Observable final class SystemStats {
    nonisolated static let historyLength = 60
    private static let statsKinds: [MenuBarItemKind] = [.cpu, .memory, .gpu, .network, .temperature, .disk]

    private(set) var cpuUsage = 0.0
    /// What the menu bar shows. Only moves when the load changes by 3+ points: redrawing a status
    /// item is the single biggest idle cost (~1% CPU at one redraw per sample), and 23% vs 24% is noise.
    private(set) var cpuLabelValue = 0.0
    private(set) var cpuCores: [Double] = []
    private(set) var cpuHistory: [Double] = []
    private(set) var memory: MemoryInfo?
    private(set) var pressure = MemoryPressure.normal
    private(set) var gpu: Double?
    private(set) var gpuHistory: [Double] = []
    private(set) var netDown = 0.0
    private(set) var netUp = 0.0
    private(set) var netHistory: [Double] = []     // down + up, B/s
    private(set) var vpn = false
    private(set) var temps: Temps?
    private(set) var fans: [Int] = []
    private(set) var disk: DiskInfo?
    private(set) var topProcesses: [ProcessLoad] = []

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var started = false
    @ObservationIgnored private var needs = Needs()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var taskInterval: TimeInterval = 0
    @ObservationIgnored private var prev: (raw: Raw, time: Date)?
    @ObservationIgnored private var procPrev: (ns: [pid_t: UInt64], time: Date)?
    @ObservationIgnored private var watchingProcesses = false
    /// Open Usage tabs in the menu bar panel. Observed: currentNeeds reads it, so a change re-runs reconcile.
    /// A count, not a flag: a replaced panel's onDisappear can land after the new one's onAppear.
    private var usageWatchers = 0
    @ObservationIgnored private var lastScan: Date?
    /// Temperature (IOHID) and free disk space (CacheDelete) are the two expensive reads (~1% CPU at
    /// one per 3 s tick). They only need that rate while their own item is on screen; alerts are fine
    /// with 15 s (temperature) and 60 s (disk).
    @ObservationIgnored private var lastTempRead: Date?
    @ObservationIgnored private var lastDiskRead: Date?
    @ObservationIgnored private var hogs = HogTracker()
    @ObservationIgnored private var cooldown = Cooldown()
    @ObservationIgnored private var memoryWarn = Sustained()
    @ObservationIgnored private var hot = Sustained()

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    func start() {
        guard !started else { return }
        started = true
        reconcile()
    }

    /// The CPU popover asks for a process scan every sample while it is open (driven by NSPopover show/close).
    func beginWatchingProcesses() {
        watchingProcesses = true
        if task != nil { restartLoop() }   // the first two scans come 1 s apart, so the list fills at once
    }

    func endWatchingProcesses() {
        watchingProcesses = false
        topProcesses = []   // the next time must not open on this list
    }

    /// The panel's Usage tab samples CPU, memory, GPU and temperature at the 3 s rate while it is on screen
    /// (disk space every 30 s).
    func beginWatchingUsage() { usageWatchers += 1 }
    func endWatchingUsage() { usageWatchers = max(usageWatchers - 1, 0) }

    var temperatureUnit: TemperatureUnit { preferences.temperatureUnit }

    // MARK: Labels

    func label(for kind: MenuBarItemKind) -> MenuBarLabel? {
        switch kind {
        case .cpu: MenuBarLabel(symbol: kind.symbol, text: StatsFormat.percent(cpuLabelValue))
        case .memory:
            memory.map {
                MenuBarLabel(symbol: kind.symbol, text: StatsFormat.percent($0.fraction * 100),
                             tint: pressure == .critical ? .systemRed : pressure == .warn ? .systemOrange : nil)
            }
        case .gpu: gpu.map { MenuBarLabel(symbol: kind.symbol, text: StatsFormat.percent($0)) }
        case .network: MenuBarLabel(symbol: kind.symbol, text: StatsFormat.networkLabel(down: netDown, up: netUp))
        case .temperature:
            temps.map { MenuBarLabel(symbol: kind.symbol, text: StatsFormat.temperature($0.cpu, unit: preferences.temperatureUnit)) }
        case .disk: disk.map { MenuBarLabel(symbol: kind.symbol, text: StatsFormat.bytes($0.free)) }
        case .weather, .sports, .stocks: nil
        }
    }

    // MARK: Sampling lifecycle

    /// Re-armed whenever a preference it read changes; starts or stops the loop accordingly.
    private func reconcile() {
        let oldKinds = needs.kinds
        withObservationTracking {
            needs = currentNeeds()
        } onChange: { [weak self] in
            Task { @MainActor in self?.reconcile() }
        }
        // Anything no longer fed must restart its sustain window when it comes back.
        if !needs.hog { hogs = HogTracker(); procPrev = nil; lastScan = nil }
        if !needs.memoryAlert { memoryWarn = Sustained() }
        if !needs.temperatureAlert { hot = Sustained() }
        forget(oldKinds.subtracting(needs.kinds))
        let faster = needs.interval < taskInterval
        // More to read shouldn't wait for the old sleep; less must not let a sample in flight bring back what was dropped.
        let changed = needs.kinds != oldKinds
        taskInterval = needs.interval
        if needs.isEmpty {
            task?.cancel()
            task = nil
            prev = nil
            lastTempRead = nil
            lastDiskRead = nil
        } else if task == nil || faster || changed {
            restartLoop()
        }
    }

    private func restartLoop() {
        task?.cancel()
        task = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                guard let self else { return }
                await sample()
                // The first delta needs a baseline: take the second reading after 1 s instead of a full interval.
                try? await Task.sleep(for: .seconds(first ? 1 : self.needs.interval))
                first = false
            }
        }
    }

    /// Drops readings nothing updates any more, so they can't show up as current later.
    private func forget(_ kinds: Set<MenuBarItemKind>) {
        for kind in kinds {
            switch kind {
            case .cpu: cpuUsage = 0; cpuLabelValue = 0; cpuCores = []; cpuHistory = []
            case .memory: memory = nil; pressure = .normal
            case .gpu: gpu = nil; gpuHistory = []
            case .network: netDown = 0; netUp = 0; netHistory = []
            case .temperature: temps = nil; fans = []; lastTempRead = nil
            case .disk: disk = nil; lastDiskRead = nil
            case .weather, .sports, .stocks: break
            }
        }
    }

    func currentNeeds() -> Needs {
        var needs = Needs(kinds: Set(Self.statsKinds.filter(preferences.showsMenuBarItem)))
        needs.shown = !needs.kinds.isEmpty   // a popover can only be open from a shown item
        if usageWatchers > 0 {
            needs.kinds.formUnion([.cpu, .memory, .gpu, .temperature, .disk])
            needs.shown = true
        }
        if preferences.isEnabled(.menuBarStats) {
            needs.memoryAlert = preferences.alertEnabled(.memoryPressure)
            needs.temperatureAlert = preferences.alertEnabled(.highTemperature)
            if needs.memoryAlert { needs.kinds.insert(.memory) }
            if preferences.alertEnabled(.lowDisk) { needs.kinds.insert(.disk) }
            if needs.temperatureAlert { needs.kinds.insert(.temperature) }
            needs.hog = preferences.alertEnabled(.cpuHog)
        }
        return needs
    }

    private func sample() async {
        var wanted = needs
        let now = Date()
        let shown = Set(Self.statsKinds.filter(preferences.showsMenuBarItem))
        if !shown.contains(.temperature), usageWatchers == 0, let t = lastTempRead, now.timeIntervalSince(t) < 15 {
            wanted.kinds.remove(.temperature)
        }
        if let d = lastDiskRead, now.timeIntervalSince(d) < (shown.contains(.disk) || usageWatchers > 0 ? 30 : 60) {
            wanted.kinds.remove(.disk)
        }
        let raw = await Task.detached { Self.read(wanted) }.value
        guard !Task.isCancelled else { return }   // a cancelled sample must not overwrite `prev` or count as read
        if wanted.kinds.contains(.temperature) { lastTempRead = now }
        if wanted.kinds.contains(.disk) { lastDiskRead = now }
        ingest(raw, wanted: wanted.kinds, at: now)

        // Process scan: every 15 s for the hog alert, every sample while the CPU popover is open.
        let due = lastScan.map { now.timeIntervalSince($0) >= 14 } ?? true
        guard wanted.hog && due || watchingProcesses else {
            if !wanted.hog && !watchingProcesses { procPrev = nil }
            return
        }
        let old = procPrev
        let scan = await Task.detached { Self.scanProcesses(previous: old) }.value
        guard !Task.isCancelled else { return }
        lastScan = scan.time
        ingestProcesses(scan, checkHogs: wanted.hog)
    }

    private func ingest(_ raw: Raw, wanted: Set<MenuBarItemKind>, at now: Date) {
        if let prev, let cpu = raw.cpu, let before = prev.raw.cpu {
            let load = StatsMath.cpuLoad(prev: before, now: cpu)
            cpuUsage = load.total
            if StatsMath.labelShouldMove(shown: cpuLabelValue, new: load.total) { cpuLabelValue = load.total }
            cpuCores = load.cores
            append(&cpuHistory, load.total)
        }
        if let prev, let net = raw.net, let before = prev.raw.net {
            let rate = StatsMath.netRate(prev: before, now: net, seconds: now.timeIntervalSince(prev.time))
            netDown = rate.down
            netUp = rate.up
            append(&netHistory, rate.down + rate.up)
        }
        if let m = raw.memory { memory = m }
        if let p = raw.pressure { pressure = p }
        gpu = raw.gpu
        if let g = raw.gpu { append(&gpuHistory, g) }
        if raw.net != nil { vpn = raw.vpn }
        // Skipped reads keep the last value (nil from a skipped read is not "unavailable").
        if wanted.contains(.temperature) { temps = raw.temps; fans = raw.fans }
        if wanted.contains(.disk) { disk = raw.disk }
        prev = (raw, now)
        checkAlerts(now)
    }

    private func append(_ history: inout [Double], _ value: Double) {
        history.append(value)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
    }

    func ingestProcesses(_ scan: ProcessScan, checkHogs: Bool) {
        procPrev = (scan.ns, scan.time)
        guard let apps = scan.apps else { return }
        if watchingProcesses { topProcesses = apps.sorted { $0.value > $1.value }.prefix(5).map { ProcessLoad(name: $0.key, percent: $0.value) } }
        guard checkHogs else { return }
        let now = scan.time
        let found = hogs.update(apps, now: now)
        guard preferences.isEnabled(.menuBarStats), preferences.alertEnabled(.cpuHog) else { return }
        // One popup, for the busiest: a second would replace it.
        if let hog = found.first(where: { cooldown.allow("hog.\($0.name)", now: now, interval: 600) }) {
            post("alert.cpu", symbol: "cpu", title: "\(hog.name) is using \(Int(hog.percent.rounded()))% CPU",
                 subtitle: "for over a minute", tint: .orange, mark: AppLookup.path(named: hog.name).map { .app($0) } ?? .alert)
        }
    }

    // MARK: Alerts

    private func checkAlerts(_ now: Date) {
        guard preferences.isEnabled(.menuBarStats) else { return }
        // Only advance the sustain timers while their alert is on (stale readings must not count).
        let memoryHigh = preferences.alertEnabled(.memoryPressure)
            && (pressure == .critical || memoryWarn.update(pressure == .warn, now: now, seconds: 30))
        let tooHot = preferences.alertEnabled(.highTemperature) && hot.update((temps?.cpu ?? 0) > StatsMath.hotCelsius, now: now, seconds: 30)

        if preferences.alertEnabled(.memoryPressure), memoryHigh, let memory, cooldown.allow("memory", now: now, interval: 600) {
            post("alert.memory", symbol: "memorychip", title: "Memory pressure is high",
                 subtitle: "\(StatsFormat.memory(memory.used)) of \(StatsFormat.memory(memory.total))", tint: .red)
        }
        if preferences.alertEnabled(.lowDisk), let disk, disk.free < 10_000_000_000,
           cooldown.allow("disk", now: now, interval: 3600) {
            post("alert.disk", symbol: "internaldrive", title: "Low disk space",
                 subtitle: "\(disk.free / 1_000_000_000) GB left", tint: .red)
        }
        if preferences.alertEnabled(.highTemperature), tooHot, let temps, cooldown.allow("temp", now: now, interval: 600) {
            post("alert.temp", symbol: "thermometer.high", title: "Your Mac is hot",
                 subtitle: "CPU \(StatsFormat.temperature(temps.cpu, unit: preferences.temperatureUnit))", tint: .red)
        }
    }

    private func post(_ id: String, symbol: String, title: String, subtitle: String, tint: ActivityTint,
                      mark: PopupMark = .alert) {
        model.post(IslandActivity(id: id, priority: 30, duration: 5,
                                  kind: .message(symbol: symbol, title: title, subtitle: subtitle), tint: tint, mark: mark))
    }

    // MARK: Readers (nonisolated, run on a background task)

    nonisolated private static func read(_ needs: Needs) -> Raw {
        let wants = needs.kinds
        let net = wants.contains(.network) ? readNetwork() : nil
        return Raw(cpu: wants.contains(.cpu) ? readCPU() : nil,
                   memory: wants.contains(.memory) ? readMemory() : nil,
                   pressure: wants.contains(.memory) ? readPressure() : nil,
                   gpu: wants.contains(.gpu) ? readGPU() : nil, net: net?.0, vpn: net?.1 ?? false,
                   temps: wants.contains(.temperature) ? Sensors.shared.temperatures() : nil,
                   fans: wants.contains(.temperature) ? Sensors.shared.fanSpeeds() : [],
                   disk: wants.contains(.disk) ? readDisk() : nil)
    }

    nonisolated private static func readCPU() -> [CPUTicks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        // Per core: user, system, idle, nice (CPU_STATE_*).
        return (0..<Int(count)).map { i in
            func tick(_ state: Int) -> UInt32 { UInt32(bitPattern: info[i * 4 + state]) }
            return CPUTicks(user: tick(0), system: tick(1), idle: tick(2), nice: tick(3))
        }
    }

    nonisolated static func readMemory() -> MemoryInfo {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard status == KERN_SUCCESS else { return MemoryInfo(used: 0, app: 0, compressed: 0, total: total) }
        let page = UInt64(getpagesize())
        // As Activity Monitor: used = app + wired + compressed.
        let app = (UInt64(stats.internal_page_count) - min(UInt64(stats.purgeable_count), UInt64(stats.internal_page_count))) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        return MemoryInfo(used: app + UInt64(stats.wire_count) * page + compressed, app: app, compressed: compressed, total: total)
    }

    nonisolated private static func readPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return MemoryPressure(level: level)
    }

    nonisolated private static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            best = max(best ?? 0, value)
        }
        return best
    }

    /// Byte counters of the physical (en*) interfaces; utun* tunnels would double count the same traffic,
    /// so they only decide the VPN badge (an up utun with an IPv4 address).
    nonisolated private static func readNetwork() -> ([String: IfBytes], Bool) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return ([:], false) }
        defer { freeifaddrs(list) }
        var bytes: [String: IfBytes] = [:]
        var tunnelsWithAddress = false
        for ifa in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = ifa.pointee.ifa_addr else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            if name.hasPrefix("utun") {
                if Int32(addr.pointee.sa_family) == AF_INET { tunnelsWithAddress = true }
            } else if name.hasPrefix("en"), Int32(addr.pointee.sa_family) == AF_LINK, let data = ifa.pointee.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                bytes[name] = IfBytes(rx: d.ifi_ibytes, tx: d.ifi_obytes)
            }
        }
        return (bytes, tunnelsWithAddress)
    }

    nonisolated private static func readDisk() -> DiskInfo? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return DiskInfo(free: free, total: Int64(total))
    }

    /// Cumulative CPU time (ns) per pid, plus per-app % since `previous` with names resolved here (off the main actor).
    /// Skips kernel_task (pid 0) and ourselves.
    nonisolated private static func scanProcesses(previous: (ns: [pid_t: UInt64], time: Date)?) -> ProcessScan {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)   // + slack for new pids
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))   // returns a pid count
        guard count > 0 else { return ProcessScan(ns: [:], apps: nil, time: Date()) }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let me = getpid()
        var out: [pid_t: UInt64] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 && pid != me {
            var usage = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard status == 0 else { continue }
            // rusage times are in mach absolute time units.
            out[pid] = (usage.ri_user_time &+ usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)
        }
        let time = Date()
        var apps: [String: Double]?
        if let previous {
            let pct = StatsMath.pidPercents(prev: previous.ns, now: out, seconds: time.timeIntervalSince(previous.time))
            apps = StatsMath.aggregate(pct, name: processName)
        }
        return ProcessScan(ns: out, apps: apps, time: time)
    }

    nonisolated private static func processName(_ pid: pid_t) -> String {
        if let name = NSRunningApplication(processIdentifier: pid)?.localizedName { return name }
        var buffer = [CChar](repeating: 0, count: 256)
        proc_name(pid, &buffer, UInt32(buffer.count))
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "pid \(pid)" : name
    }
}

nonisolated struct ProcessScan: Sendable {
    var ns: [pid_t: UInt64]
    var apps: [String: Double]?   // nil without a baseline
    var time: Date
}
