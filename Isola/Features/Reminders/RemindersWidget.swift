import SwiftUI

struct RemindersWidget: View {
    @Environment(RemindersService.self) private var service
    @State private var draft = ""
    /// Scrolled to once its row is there.
    @State private var added: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if service.access != .granted {
                Spacer(minLength: 0)
                Button { Task { await service.requestAccess() } } label: {
                    Label("Allow Reminders", systemImage: "checklist")
                        .font(.system(size: 10)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.white.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                if service.reminders.isEmpty {
                    Text("All done").font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) { ForEach(service.reminders) { row($0) } }
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .onChange(of: service.reminders) { _, reminders in
                            guard let id = added, reminders.contains(where: { $0.id == id }) else { return }
                            added = nil
                            withAnimation { proxy.scrollTo(id) }
                        }
                    }
                }
                TextField("New reminder", text: $draft)
                    .textFieldStyle(.plain).font(.system(size: 10.5))
                    .onSubmit {
                        guard let id = service.add(title: draft) else { return }   // keeps the text
                        added = id
                        draft = ""
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .islandCard(width: IslandLayout.mediumCard)
        .task { if service.access == .unknown { await service.requestAccess() } }
    }

    private func row(_ item: ReminderItem) -> some View {
        HStack(spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.2)) { service.toggle(item) } } label: {
                Image(systemName: "circle").font(.system(size: 11))
                    .foregroundStyle(item.listColor ?? .white.opacity(0.6))
            }
            .buttonStyle(.plain)
            Text(item.title).font(.system(size: 10.5)).lineLimit(1)
                .foregroundStyle(item.isOverdue ? .red : .white)
            Spacer(minLength: 0)
        }
        .transition(.opacity)
    }
}
