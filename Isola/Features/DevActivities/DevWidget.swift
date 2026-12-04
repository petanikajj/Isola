import SwiftUI

struct DevWidget: View {
    @Environment(DevActivities.self) private var dev

    private enum Row: Identifiable {
        case claude(ClaudeSession), command(CommandResult), ci(CIRun), problem(String)

        var id: String {
            switch self {
            case let .claude(s): "claude.\(s.project)"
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
        return Array(rows.prefix(dev.ports.isEmpty ? 4 : 3))
    }

    var body: some View {
        let rows = rows
        VStack(alignment: .leading, spacing: 4) {
            if rows.isEmpty && dev.ports.isEmpty {
                Text("Set up hooks in Settings → Widgets")
                    .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(rows) { row in
                    switch row {
                    case let .claude(s): claudeRow(s)
                    case let .command(c): commandRow(c)
                    case let .ci(r): ciRow(r)
                    case let .problem(text): line(symbol: "exclamationmark.triangle.fill", tint: .yellow, text, trailing: EmptyView())
                    }
                }
                if !dev.ports.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 4)], alignment: .leading, spacing: 4) {
                        ForEach(dev.ports.prefix(6)) { port in
                            Button { dev.open(port) } label: {
                                Text(verbatim: "\(port.port) \(port.process)")
                                    .font(.system(size: 9)).lineLimit(1)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .frame(maxWidth: .infinity)
                                    .background(Capsule().fill(.white.opacity(0.15)))
                            }
                            .buttonStyle(.plain)
                            .help(port.process)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.white)
        .padding(8)
        .islandCard(width: IslandLayout.mediumCard)
        .onAppear { dev.startPortWatch() }
        .onDisappear { dev.stopPortWatch() }
    }

    private func line(symbol: String, tint: Color = .white, _ text: String, trailing: some View) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9)).foregroundStyle(tint).frame(width: 12)
            Text(text).font(.system(size: 10)).lineLimit(1)
            Spacer(minLength: 0)
            trailing
        }
    }

    private func claudeRow(_ s: ClaudeSession) -> some View {
        line(symbol: "sparkle", tint: .orange, s.project, trailing: Group {
            switch s.state {
            case .working:
                HStack(spacing: 3) {
                    ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 8, height: 8)
                    Text("working…").foregroundStyle(.white.opacity(0.6))
                }
            case .waiting: Text("needs you").foregroundStyle(.orange)
            case .done, .idle, .ended: Text("done").foregroundStyle(.green)
            }
        }.font(.system(size: 9)))
    }

    private func commandRow(_ c: CommandResult) -> some View {
        line(symbol: "terminal.fill", c.cmd.isEmpty ? "command" : c.cmd, trailing: HStack(spacing: 2) {
            Text(c.exitCode == 0 ? "✓" : "✗").foregroundStyle(c.exitCode == 0 ? .green : .red)
            Text(DevActivities.durationText(c.seconds)).foregroundStyle(.white.opacity(0.6))
        }.font(.system(size: 9)))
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
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 6, height: 6).frame(width: 12)
                Text("\(name) · \(r.workflow)").font(.system(size: 10)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
