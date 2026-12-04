import SwiftUI

struct SystemStatsPopover: View {
    let kind: MenuBarItemKind
    @Environment(SystemStats.self) private var stats

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch kind {
            case .cpu: cpu
            case .memory: memory
            case .gpu: gpu
            case .network: network
            case .temperature: temperature
            case .disk: disk
            case .weather, .sports, .stocks: EmptyView()
            }
            Divider()
            Button("Open Activity Monitor") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
            .buttonStyle(.link)
            .font(.system(size: 11))
        }
        .padding(12)
        .frame(width: 280)
    }

    // MARK: Per kind

    private var cpu: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(StatsFormat.percent(stats.cpuUsage), title: "CPU", symbol: "cpu")
            Sparkline(values: stats.cpuHistory, ceiling: 100)
            if !stats.cpuCores.isEmpty {
                HStack(spacing: 2) {
                    ForEach(stats.cpuCores.indices, id: \.self) { i in
                        MeterBar(fraction: stats.cpuCores[i] / 100, vertical: true)
                    }
                }
                .frame(height: 28)
            }
            if !stats.topProcesses.isEmpty {
                VStack(spacing: 3) {
                    ForEach(stats.topProcesses) { p in
                        HStack {
                            Text(p.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(StatsFormat.percent(p.percent)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11))
                    }
                }
            }
        }
    }

    @ViewBuilder private var memory: some View {
        if let m = stats.memory {
            header(StatsFormat.percent(m.fraction * 100), title: "Memory", symbol: "memorychip",
                   detail: "\(StatsFormat.memory(m.used)) of \(StatsFormat.memory(m.total))")
            MeterBar(fraction: m.fraction)
            HStack {
                Text("Pressure")
                Spacer()
                Text(stats.pressure.title).font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(stats.pressure.color.opacity(0.2), in: Capsule())
                    .foregroundStyle(stats.pressure.color)
            }
            .font(.system(size: 11))
            row("App memory", StatsFormat.memory(m.app))
            row("Compressed", StatsFormat.memory(m.compressed))
        }
    }

    private var gpu: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(stats.gpu.map(StatsFormat.percent) ?? "–", title: "GPU", symbol: kind.symbol)
            Sparkline(values: stats.gpuHistory, ceiling: 100)
        }
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(StatsFormat.rate(stats.netDown), title: "Network", symbol: kind.symbol,
                   detail: "↓ download")
            Sparkline(values: stats.netHistory, ceiling: max(stats.netHistory.max() ?? 0, 100_000))
            row("Download", StatsFormat.rate(stats.netDown))
            row("Upload", StatsFormat.rate(stats.netUp))
            if stats.vpn {
                Label("VPN active", systemImage: "lock.shield.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.green)
            }
        }
    }

    @ViewBuilder private var temperature: some View {
        header(stats.temps.map { StatsFormat.temperature($0.cpu, unit: unit) } ?? "–", title: "Temperature",
               symbol: "thermometer.medium")
        if let t = stats.temps {
            row("CPU", StatsFormat.temperature(t.cpu, unit: unit))
            if t.hasGPU { row("GPU", t.gpu.map { StatsFormat.temperature($0, unit: unit) } ?? "–") }
        }
        ForEach(stats.fans.indices, id: \.self) { i in
            row("Fan \(i + 1)", "\(stats.fans[i].formatted()) rpm")
        }
    }

    @ViewBuilder private var disk: some View {
        if let d = stats.disk {
            header(StatsFormat.bytes(d.free), title: "Disk", symbol: "internaldrive", detail: "free")
            MeterBar(fraction: d.total == 0 ? 0 : Double(d.used) / Double(d.total))
            row("Used", StatsFormat.bytes(d.used))
            row("Total", StatsFormat.bytes(d.total))
        }
    }

    // MARK: Pieces

    private var unit: TemperatureUnit { stats.temperatureUnit }

    private func header(_ value: String, title: String, symbol: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary) }
            Text(value).font(.system(size: 22, weight: .semibold)).monospacedDigit()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

extension MemoryPressure {
    var title: String {
        switch self {
        case .normal: "Normal"
        case .warn: "Warning"
        case .critical: "Critical"
        }
    }

    var color: Color {
        switch self {
        case .normal: .green
        case .warn: .orange
        case .critical: .red
        }
    }
}

/// Fill meter: horizontal capsule, or vertical (per-core) bar. Tinted by fill unless given a tint.
struct MeterBar: View {
    let fraction: Double
    var vertical = false
    var tint: Color?
    var thickness: CGFloat = 6

    var body: some View {
        let f = min(max(fraction, 0), 1)
        let tint: Color = tint ?? (f > 0.9 ? .red : f > 0.75 ? .orange : .accentColor)
        GeometryReader { geo in
            ZStack(alignment: vertical ? .bottom : .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint)
                    .frame(width: vertical ? nil : geo.size.width * f, height: vertical ? geo.size.height * f : nil)
            }
        }
        .frame(height: vertical ? nil : thickness)
    }
}

private struct Sparkline: View {
    let values: [Double]
    let ceiling: Double

    var body: some View {
        ZStack {
            SparklineShape(values: values, ceiling: ceiling, closed: true).fill(Color.accentColor.opacity(0.18))
            SparklineShape(values: values, ceiling: ceiling, closed: false)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
        .frame(height: 36)
    }
}

/// Newest sample at the right edge; the full width always spans `SystemStats.historyLength` samples.
private nonisolated struct SparklineShape: Shape {
    let values: [Double]
    let ceiling: Double
    let closed: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, ceiling > 0 else { return path }
        let step = rect.width / CGFloat(SystemStats.historyLength - 1)
        let points = values.enumerated().map { i, v in
            CGPoint(x: rect.maxX - CGFloat(values.count - 1 - i) * step,
                    y: rect.maxY - rect.height * CGFloat(min(max(v / ceiling, 0), 1)))
        }
        path.move(to: closed ? CGPoint(x: points[0].x, y: rect.maxY) : points[0])
        if closed { path.addLine(to: points[0]) }
        for p in points.dropFirst() { path.addLine(to: p) }
        if closed {
            path.addLine(to: CGPoint(x: points[points.count - 1].x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}
