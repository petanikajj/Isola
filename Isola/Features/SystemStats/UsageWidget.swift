import SwiftUI

/// The menu bar panel's Usage tab: temperatures, memory, CPU/GPU load and disk space, sampled only while it is shown.
struct UsageWidget: View {
    @Environment(SystemStats.self) private var stats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Temperature") {
                row("CPU", stats.temps.map { temperature($0.cpu) } ?? "—", tint: heat(stats.temps?.cpu))
                if stats.temps?.hasGPU != false {
                    row("GPU", stats.temps?.gpu.map(temperature) ?? "—", tint: heat(stats.temps?.gpu))
                }
            }
            Divider()
            section("Memory") {
                if let m = stats.memory {
                    row("Used", "\(bytes(m.used)) of \(bytes(m.total))")
                    MeterBar(fraction: m.fraction, tint: stats.pressure.color, thickness: 4)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: m.fraction)
                    HStack {
                        Text("App \(bytes(m.app)) · Compressed \(bytes(m.compressed))").numericRoll([m.app, m.compressed])
                        Spacer(minLength: 6)
                        Text(stats.pressure.title).foregroundStyle(stats.pressure.color)
                            .animation(Motion.fade, value: stats.pressure.title)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                } else {
                    row("Used", "—")
                }
            }
            Divider()
            section("CPU & GPU") {
                row("CPU", stats.cpuHistory.isEmpty ? "—" : StatsFormat.percent(stats.cpuUsage))
                row("GPU", stats.gpu.map(StatsFormat.percent) ?? "—")
            }
            Divider()
            section("Disk") {
                if let d = stats.disk {
                    row("Used", "\(StatsFormat.bytes(d.used)) of \(StatsFormat.bytes(d.total))")
                    MeterBar(fraction: d.total == 0 ? 0 : Double(d.used) / Double(d.total), thickness: 4)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: d.used)
                    Text("\(StatsFormat.bytes(d.free)) free")
                        .font(.system(size: 10))
                        .foregroundStyle(d.free < 10_000_000_000 ? Color.red : Color.secondary)   // the low-disk alert's line
                        .numericRoll(d.free)
                } else {
                    row("Used", "—")
                }
            }
        }
        .padding(12)
        .onAppear { stats.beginWatchingUsage() }
        .onDisappear { stats.endWatchingUsage() }
    }

    private func temperature(_ celsius: Double) -> String { StatsFormat.temperature(celsius, unit: stats.temperatureUnit) }
    private func bytes(_ n: UInt64) -> String { StatsFormat.memory(n) }

    private func heat(_ celsius: Double?) -> Color? {
        guard let celsius else { return nil }
        return celsius >= StatsMath.hotCelsius ? .red : celsius >= 80 ? .orange : nil
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        HStack {
            Text(label).foregroundStyle(.white.opacity(0.75))
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit().foregroundStyle(tint ?? .white).numericRoll(value)
        }
        .font(.system(size: 12))
    }
}
