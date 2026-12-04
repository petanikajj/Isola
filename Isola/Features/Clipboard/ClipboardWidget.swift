import SwiftUI

struct ClipboardWidget: View {
    @Environment(ClipboardStore.self) private var store
    @State private var query = ""

    var body: some View {
        let rows = store.search(query)
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
                TextField("Search", text: $query)
                    .textFieldStyle(.plain)
                if !store.items.isEmpty {
                    Button { store.clear() } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                        .help("Clear unpinned")
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.white)

            if rows.isEmpty {
                Text(store.items.isEmpty ? "Copy something" : "No matches")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        ForEach(rows) { ClipRow(item: $0) }
                    }
                }
            }
        }
        .padding(8)
        .islandCard(width: IslandLayout.largeCard)
    }
}

private struct ClipRow: View {
    @Environment(ClipboardStore.self) private var store
    let item: ClipItem
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            leading.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(ClipboardStore.preview(item))
                    .font(.system(size: 10.5)).foregroundStyle(.white).lineLimit(1)
                HStack(spacing: 3) {
                    if let app = item.sourceApp { Text(app + " ·").lineLimit(1) }
                    Text(item.date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                }
                .font(.system(size: 8.5)).foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            if item.isPinned || hovering {
                Button { store.togglePin(item) } label: { Image(systemName: item.isPinned ? "pin.fill" : "pin") }
                    .buttonStyle(.plain).font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(item.isPinned ? 0.9 : 0.6))
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(hovering ? 0.1 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { store.copy(item) }
        .contextMenu {
            Button(item.isPinned ? "Unpin" : "Pin") { store.togglePin(item) }
            Button("Delete") { store.remove(item) }
        }
    }

    @ViewBuilder private var leading: some View {
        if item.kind == .image, let image = store.image(for: item) {
            Image(nsImage: image).resizable().scaledToFill().clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
        }
    }

    private var symbol: String {
        switch item.kind {
        case .text: "text.alignleft"
        case .url: "link"
        case .image: "photo"
        case .file: "doc"
        }
    }
}
