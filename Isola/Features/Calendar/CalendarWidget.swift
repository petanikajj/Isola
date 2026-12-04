import SwiftUI

struct CalendarWidget: View {
    @Environment(CalendarService.self) private var service

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Upcoming").font(.system(size: 10, weight: .semibold))
                Spacer()
                Text(Date.now, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(.system(size: 9)).foregroundStyle(.white.opacity(0.6))
            }
            if service.access != .granted {
                Spacer(minLength: 0)
                Button { Task { await service.requestAccess() } } label: {
                    Label("Allow Calendar", systemImage: "calendar")
                        .font(.system(size: 10)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.white.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else if service.events.isEmpty {
                Text("No upcoming events")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Re-evaluated each minute so the Join capsule appears on time.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(service.events.prefix(3)) { row($0, now: context.date) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .islandCard(width: IslandLayout.mediumCard)
        .task { if service.access == .unknown { await service.requestAccess() } }
    }

    private func row(_ item: CalendarItem, now: Date) -> some View {
        let joinable = item.meetingURL != nil && item.start.timeIntervalSince(now) < 15 * 60 && item.end > now
        return HStack(spacing: 5) {
            Circle().fill(item.color ?? .accentColor).frame(width: 6, height: 6)
            Text(item.when(now: now))
                .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
            Text(item.title).font(.system(size: 10.5)).lineLimit(1)
            Spacer(minLength: 0)
            if joinable {
                Button { service.join(item) } label: {
                    Image(systemName: "video.fill").font(.system(size: 9))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.green.opacity(0.8), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { service.open(item) }
    }
}
