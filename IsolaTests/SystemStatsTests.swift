import Testing
import Foundation
@testable import Isola

@MainActor
struct SystemStatsTests {
    @Test func cpuLoadFromTickDeltas() {
        let a = [CPUTicks(user: 100, system: 50, idle: 850, nice: 0), CPUTicks(user: 0, system: 0, idle: 1000, nice: 0)]
        let b = [CPUTicks(user: 150, system: 70, idle: 930, nice: 0), CPUTicks(user: 0, system: 0, idle: 1100, nice: 0)]
        let load = StatsMath.cpuLoad(prev: a, now: b)
        #expect(load.cores[0] == 46.666666666666664 || abs(load.cores[0] - 46.67) < 0.01)   // 70 busy of 150
        #expect(load.cores[1] == 0)
        #expect(abs(load.total - 70.0 / 250 * 100) < 0.001)
    }

    @Test func cpuLoadSurvivesCounterWrapAndMismatch() {
        let a = [CPUTicks(user: UInt32.max - 9, system: 0, idle: 0, nice: 0)]
        let b = [CPUTicks(user: 10, system: 0, idle: 20, nice: 0)]   // 20 busy, 20 idle
        #expect(abs(StatsMath.cpuLoad(prev: a, now: b).total - 50) < 0.001)
        #expect(StatsMath.cpuLoad(prev: a, now: a + a).cores.isEmpty)
        #expect(StatsMath.cpuLoad(prev: a, now: a).total == 0)
    }

    @Test func networkRates() {
        let a = ["en0": IfBytes(rx: 1000, tx: 500), "en1": IfBytes(rx: 0, tx: 0)]
        let b = ["en0": IfBytes(rx: 3400, tx: 1500), "en2": IfBytes(rx: 9, tx: 9)]   // en1 gone, en2 new: both ignored
        let rate = StatsMath.netRate(prev: a, now: b, seconds: 2)
        #expect(rate.down == 1200 && rate.up == 500)
        let wrapped = StatsMath.netRate(prev: ["en0": IfBytes(rx: UInt32.max - 99, tx: 0)],
                                        now: ["en0": IfBytes(rx: 100, tx: 0)], seconds: 1)
        #expect(wrapped.down == 200)
    }

    @Test func formatsRatesAndLabels() {
        #expect(StatsFormat.rate(0) == "0 B/s")
        #expect(StatsFormat.rate(80_000) == "80 KB/s")
        #expect(StatsFormat.rate(1_200_000) == "1.2 MB/s")
        #expect(StatsFormat.rate(250_000_000) == "250 MB/s")
        #expect(StatsFormat.rate(9_960_000) == "10 MB/s")
        #expect(StatsFormat.rate(99_900_000) == "100 MB/s")
        #expect(StatsFormat.rate(999_900) == "1.0 MB/s")
        #expect(StatsFormat.compactRate(1_200_000) == "1.2M")
        #expect(StatsFormat.compactRate(80_000) == "80K")
        #expect(StatsFormat.compactRate(512) == "512B")
        #expect(StatsFormat.networkLabel(down: 1_200_000, up: 80_000) == "↓1.2M ↑80K")
        #expect(StatsFormat.percent(22.6) == "23%")
        #expect(StatsFormat.temperature(54.4, unit: .celsius) == "54°")
        #expect(StatsFormat.temperature(100, unit: .fahrenheit) == "212°")
        #expect(StatsFormat.bytes(212_000_000_000) == "212 GB")
    }

    @Test func pressureLevels() {
        #expect(MemoryPressure(level: 1) == .normal)
        #expect(MemoryPressure(level: 2) == .warn)
        #expect(MemoryPressure(level: 4) == .critical)
        #expect(MemoryPressure(level: 0) == .normal)
    }

    @Test func processPercentsAndAggregation() {
        let prev: [pid_t: UInt64] = [1: 0, 2: 0, 3: 5_000_000_000]
        let now: [pid_t: UInt64] = [1: 9_000_000_000, 2: 1_000_000_000, 3: 5_000_000_000, 4: 7_000_000_000]
        let pct = StatsMath.pidPercents(prev: prev, now: now, seconds: 10)
        #expect(pct[1] == 90 && pct[2] == 10 && pct[3] == 0 && pct[4] == nil)   // pid 4 is new: no baseline
        let apps = StatsMath.aggregate(pct) { $0 == 3 ? "idle" : "Chrome" }
        #expect(apps == ["Chrome": 100])                                         // idle pid dropped, 1 + 2 summed
    }

    @Test func hogNeedsSustainedLoad() {
        var tracker = HogTracker()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let r1 = tracker.update(["Xcode": 95, "Mail": 5], now: t0)
        #expect(r1.isEmpty)
        let r2 = tracker.update(["Xcode": 90], now: t0 + 30)
        #expect(r2.isEmpty)
        let r3 = tracker.update(["Xcode": 85], now: t0 + 60)
        #expect(r3.map(\.name) == ["Xcode"])
        // A dip below the threshold restarts the clock.
        let r4 = tracker.update(["Xcode": 20], now: t0 + 70)
        #expect(r4.isEmpty)
        let r5 = tracker.update(["Xcode": 99], now: t0 + 80)
        #expect(r5.isEmpty)
        let r6 = tracker.update(["Xcode": 99], now: t0 + 139)
        #expect(r6.isEmpty)
        let r7 = tracker.update(["Xcode": 99], now: t0 + 140)
        #expect(r7.count == 1)
    }

    @Test func cooldownAndSustained() {
        var cooldown = Cooldown()
        let t0 = Date(timeIntervalSince1970: 0)
        let r8 = cooldown.allow("a", now: t0, interval: 600)
        #expect(r8)
        let r9 = cooldown.allow("a", now: t0 + 599, interval: 600)
        #expect(!r9)
        let r10 = cooldown.allow("b", now: t0 + 1, interval: 600)
        #expect(r10)
        let r11 = cooldown.allow("a", now: t0 + 600, interval: 600)
        #expect(r11)

        var hot = Sustained()
        let r12 = hot.update(true, now: t0, seconds: 30)
        #expect(!r12)
        let r13 = hot.update(true, now: t0 + 30, seconds: 30)
        #expect(r13)
        let r14 = hot.update(false, now: t0 + 31, seconds: 30)
        #expect(!r14)
        let r15 = hot.update(true, now: t0 + 32, seconds: 30)
        #expect(!r15)
    }

    @Test func picksHottestCPUSensor() {
        let temps = Sensors.pick([("PMU tdie1", 61), ("PMU tdie2", 68.5), ("pACC MTR Temp Sensor0", 64),
                                  ("GPU MTR Temp Sensor1", 52), ("NAND CH0 temp", 40), ("PMU tdie3", -3000)])
        #expect(temps == Temps(cpu: 68.5, gpu: 52, hasGPU: true))
        // Powered down: its sensor reads nonsense, but it has one.
        #expect(Sensors.pick([("PMU tdie1", 61), ("GPU MTR Temp Sensor1", 0)]) == Temps(cpu: 61, gpu: nil, hasGPU: true))
        #expect(Sensors.pick([("NAND CH0 temp", 40), ("gas gauge battery", 31)]) == nil)
    }
}

@Test func cpuLabelOnlyMovesOnMeaningfulChange() {
    #expect(!StatsMath.labelShouldMove(shown: 20, new: 22))
    #expect(StatsMath.labelShouldMove(shown: 20, new: 23))
    #expect(StatsMath.labelShouldMove(shown: 20, new: 15))
}

@MainActor
@Test func usageTabAddsItsReadingsWhileWatched() {
    let box = DefaultsBox()
    let p = Preferences(defaults: box.make())
    p.menuBarItems = []
    p.islandAlerts = []
    let stats = SystemStats(model: IslandModel(), preferences: p)
    #expect(stats.currentNeeds().isEmpty)
    stats.beginWatchingUsage()
    let watched = stats.currentNeeds()
    #expect(watched.kinds == [.cpu, .memory, .gpu, .temperature, .disk])
    #expect(watched.interval == 3)
    stats.endWatchingUsage()
    stats.endWatchingUsage()   // unbalanced end must not go negative
    #expect(stats.currentNeeds().isEmpty)
}

@MainActor
@Test func busiestHogGetsThePopup() {
    let box = DefaultsBox()
    let model = IslandModel()
    let stats = SystemStats(model: model, preferences: Preferences(defaults: box.make()))
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    for t in [t0, t0 + 60] {
        stats.ingestProcesses(ProcessScan(ns: [:], apps: ["Busy": 400, "Helper": 90], time: t), checkHogs: true)
    }
    guard case let .message(_, title, _)? = model.current?.kind else { Issue.record("no popup"); return }
    #expect(title.hasPrefix("Busy"))
    #expect(stats.topProcesses.isEmpty)   // only the open CPU popover fills the list
}

@MainActor
@Test func usedMemoryCoversItsParts() {
    let m = SystemStats.readMemory()
    #expect(m.app > 0 && m.used > m.app + m.compressed && m.used <= m.total)
}

@MainActor
@Test(arguments: [true, false]) func readingsNobodyWatchesAreDropped(alerts: Bool) async throws {
    let box = DefaultsBox()
    let p = Preferences(defaults: box.make())
    if !alerts { p.islandAlerts = [] }
    let stats = SystemStats(model: IslandModel(), preferences: p)
    stats.start()
    stats.beginWatchingUsage()
    for _ in 0..<50 where stats.cpuHistory.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!stats.cpuHistory.isEmpty && stats.memory != nil)
    stats.endWatchingUsage()
    try await Task.sleep(for: .milliseconds(300))
    #expect(stats.cpuHistory.isEmpty && stats.gpu == nil)
    #expect((stats.memory == nil) == !alerts)   // the memory alert still reads it
    p.setEnabled(.menuBarStats, false)
    try await Task.sleep(for: .milliseconds(100))
    #expect(stats.memory == nil && stats.temps == nil)
}
