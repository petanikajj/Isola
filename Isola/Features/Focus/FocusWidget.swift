import SwiftUI

struct FocusWidget: View {
    @Environment(FocusCoach.self) private var coach

    var body: some View {
        Group {
            if coach.phase == .idle { idle } else { running }
        }
        .padding(8)
        .islandCard(width: IslandLayout.smallCard)
    }

    private var idle: some View {
        VStack(spacing: 6) {
            Image(systemName: "timer").font(.system(size: 15)).foregroundStyle(.white)
            Text("Focus").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
            Button { coach.start() } label: {
                Text("\(coach.focusMinutes) min")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.white.opacity(0.15)))
            }
            .buttonStyle(.plain)
            Text(Self.summary(seconds: coach.todayFocusSeconds, sessions: coach.todaySessions))
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    static func summary(seconds: TimeInterval, sessions n: Int) -> String {
        let s = Int(seconds)
        guard s >= 60 else { return "Nothing yet today" }
        let time = s >= 3600 ? String(format: "%dh %02dm", s / 3600, s % 3600 / 60) : "\(s / 60)m"
        return "Today \(time)" + (n > 0 ? " · \(n) session\(n == 1 ? "" : "s")" : "")
    }

    private var running: some View {
        let tint: Color = coach.phase == .focus ? .green : .orange
        return VStack(spacing: 6) {
            if coach.isPaused {
                ring(at: .now, tint: tint)
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ring(at: $0.date, tint: tint) }
            }
            HStack(spacing: 10) {
                control(coach.isPaused ? "play.fill" : "pause.fill") { coach.isPaused ? coach.resume() : coach.pause() }
                control("stop.fill") { coach.stop() }
                control("forward.end.fill") { coach.skip() }
            }
        }
    }

    private func ring(at date: Date, tint: Color) -> some View {
        let left = Int(coach.remaining(at: date).rounded(.up))
        return ZStack {
            Circle().stroke(.white.opacity(0.15), lineWidth: 4)
            Circle()
                .trim(from: 0, to: coach.progress(at: date))
                .stroke(tint, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(String(format: "%02d:%02d", left / 60, left % 60))
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(coach.isPaused ? .white.opacity(0.6) : .white)
        }
        .frame(width: 52, height: 52)
        .contentShape(Circle())
        .onTapGesture { coach.isPaused ? coach.resume() : coach.pause() }
    }

    private func control(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
