import SwiftUI

struct KeepAwakeWidget: View {
    @Environment(KeepAwake.self) private var keepAwake
    /// One row when it shares the panel's tab.
    @Environment(\.sharesPanelTab) private var compact

    private enum Preset: CaseIterable {
        case minutes15, hour1, forever

        var label: String {
            switch self {
            case .minutes15: "15m"
            case .hour1: "1h"
            case .forever: "∞"
            }
        }

        var duration: TimeInterval? {
            switch self {
            case .minutes15: 15 * 60
            case .hour1: 60 * 60
            case .forever: nil
            }
        }
    }

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 8) {
                    cup
                    remaining
                    Spacer(minLength: 0)
                    presets
                }
                .padding(.horizontal, 4)
            } else {
                VStack(spacing: 6) {
                    cup
                    remaining
                    presets
                }
            }
        }
        .padding(8)
        .islandCard(width: IslandLayout.smallCard)
    }

    private var cup: some View {
        Button {
            if keepAwake.isOn { keepAwake.turnOff() } else { keepAwake.turnOn(for: keepAwake.defaultDuration) }
        } label: {
            Image(systemName: keepAwake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
                .font(.system(size: 15))
                .foregroundStyle(keepAwake.isOn ? .yellow : .white)
                .frame(width: 30, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(keepAwake.isOn ? "Let the Mac sleep" : "Keep the Mac awake")
    }

    private var remaining: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(status(at: context.date))
                .font(.system(size: compact ? 11 : 9.5))
                .foregroundStyle(keepAwake.isOn ? .yellow : .white.opacity(0.6))
        }
    }

    private var presets: some View {
        HStack(spacing: 4) {
            ForEach(Preset.allCases, id: \.self) { preset in
                Button { keepAwake.turnOn(for: preset.duration) } label: {
                    Text(preset.label)
                        .font(.system(size: compact ? 10 : 9, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, compact ? 8 : 6)
                        .padding(.vertical, compact ? 3 : 2)
                        .background(Capsule().fill(.white.opacity(0.15)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func status(at date: Date) -> String {
        guard keepAwake.isOn else { return "Off" }
        guard let until = keepAwake.until else { return "On" }
        return KeepAwake.remainingText(until.timeIntervalSince(date))
    }
}
