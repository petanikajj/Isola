import SwiftUI

extension CodingAgent {
    var tint: ActivityTint {
        switch self {
        case .claude: .orange
        case .codex: .mint
        case .gemini: .blue
        case .copilot: .purple
        }
    }
}

struct DevWidget: View {
    @Environment(DevActivities.self) private var dev

    private enum Row: Identifiable {
        case claude(ClaudeSession), command(CommandResult), ci(CIRun), problem(String)

        var id: String {
            switch self {
            case let .claude(s): "claude.\(s.id)"
            case .command: "command"
            case let .ci(r): "ci.\(r.repo)"
            case .problem: "problem"
            }
        }
    }

    private var rows: [Row] {
        var rows = dev.claude.map(Row.claude)
        if let last = dev.lastCommand { rows.append(.command(last)) }
        rows += dev.ciRuns.map(Row.ci)
        if let problem = dev.ghProblem { rows.append(.problem(problem)) }
        return rows
    }

    var body: some View {
        let rows = rows
        Group {
            if rows.isEmpty && dev.ports.isEmpty {
                Text("Set up hooks in Settings → Widgets")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !rows.isEmpty {
                            section("Activity") {
                                ForEach(rows) { row in
                                    switch row {
                                    case let .claude(s): claudeRow(s)
                                    case let .command(c): commandRow(c)
                                    case let .ci(r): ciRow(r)
                                    case let .problem(text):
                                        line(symbol: "exclamationmark.triangle.fill", tint: .yellow, text, trailing: EmptyView())
                                    }
                                }
                            }
                        }
                        if !dev.ports.isEmpty {
                            section("Local servers") {
                                ForEach(dev.ports) { port in PortRow(port: port, dev: dev) }
                            }
                        }
                    }
                    .padding(8)
                }
                .scrollIndicators(.never)
            }
        }
        .foregroundStyle(.white)
        .islandCard(width: IslandLayout.mediumCard)
        .onAppear { dev.startPortWatch() }
        .onDisappear { dev.stopPortWatch() }
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold)).tracking(0.5)
                .foregroundStyle(.white.opacity(0.45))
                .padding(.leading, 2)
            VStack(spacing: 2) { rows() }
        }
    }

    private func line(symbol: String, tint: Color = .white, _ text: String, trailing: some View) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(tint).frame(width: 14)
            Text(text).font(.system(size: 11)).lineLimit(1)
            Spacer(minLength: 0)
            trailing
        }
    }

    @ViewBuilder private func claudeRow(_ s: ClaudeSession) -> some View {
        let row = line(symbol: s.agent.symbol, tint: s.agent.tint.color, s.project, trailing: Group {
            switch s.state {
            case .working:
                HStack(spacing: 3) {
                    ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 8, height: 8)
                    Text(s.started, style: .timer).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                }
            case .waiting: Text("needs you").foregroundStyle(s.agent.tint.color)
            case .done, .idle, .ended: Text("done").foregroundStyle(.green)
            }
        }.font(.system(size: 9)))
        if let app = s.app, DevActivities.isRunning(app) {
            Button { DevActivities.bringForward(app) } label: { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("Open the app \(s.agent.name) runs in")
        } else {
            row
        }
    }

    private func commandRow(_ c: CommandResult) -> some View {
        line(symbol: "terminal.fill", c.cmd.isEmpty ? "command" : c.cmd, trailing: HStack(spacing: 2) {
            Text(c.exitCode == 0 ? "✓" : "✗").foregroundStyle(c.exitCode == 0 ? .green : .red)
            Text(DevActivities.durationText(c.seconds)).foregroundStyle(.white.opacity(0.6))
        }.font(.system(size: 9)))
    }

    @ViewBuilder private func ciStatus(_ r: CIRun, color: Color) -> some View {
        if r.outcome == .running {
            HStack(spacing: 3) {
                Text("running").foregroundStyle(color)
                if let started = r.started {
                    Text(started, style: .timer).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                }
            }
        } else {
            TimelineView(.everyMinute) { context in
                HStack(spacing: 3) {
                    if r.outcome == .failed { Text("failed").foregroundStyle(color) }
                    if let updated = r.updated {
                        Text(DevActivities.ageText(Int(context.date.timeIntervalSince(updated))))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
    }

    private func ciRow(_ r: CIRun) -> some View {
        let color: Color = switch r.outcome {
        case .running: .yellow
        case .passed: .green
        case .failed: .red
        case .neutral: .gray
        }
        let name = r.repo.split(separator: "/").last.map(String.init) ?? r.repo
        return Button {
            if let url = URL(string: r.url), url.scheme == "https" { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).frame(width: 14)
                Text("\(name) · \(r.workflow)").font(.system(size: 11)).lineLimit(1)
                Spacer(minLength: 0)
                ciStatus(r, color: color).font(.system(size: 9))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One local server: what it is, where it runs from and its port. Click opens it in the browser; the stop
/// button is a separate target, so a missed click doesn't stop the server.
private struct PortRow: View {
    let port: ListeningPort
    let dev: DevActivities
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button { dev.open(port) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "server.rack")
                        .font(.system(size: 11)).foregroundStyle(.cyan)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(.cyan.opacity(0.15)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(port.project ?? port.process)
                            .font(.system(size: 11, weight: .medium)).lineLimit(1)
                        Text(verbatim: port.project == nil ? "localhost:\(port.port)" : "\(port.process) · localhost:\(port.port)")
                            .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(hovering ? 0.7 : 0))
                }
                .contentShape(Rectangle())
            }
            .help("Open localhost:\(port.port)")
            if port.canStop {
                Button { dev.stop(port) } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.white.opacity(0.1)))
                        .contentShape(Circle())
                }
                .help("Stop \(port.process)")
                .accessibilityLabel("Stop \(port.project ?? port.process) on port \(port.port)")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(hovering ? 0.1 : 0.05)))
        .onHover { hovering = $0 }
    }
}
