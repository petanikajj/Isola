import SwiftUI
import UniformTypeIdentifiers

struct ShelfWidget: View {
    @Environment(ShelfStore.self) private var store
    @Environment(NotchShare.self) private var share
    @State private var isTargeted = false

    // peers is empty unless Notch-to-Notch Sharing is enabled and paired.
    private var maxCells: Int { share.peers.isEmpty ? 4 : 2 }   // one grid row leaves room for the peer row

    var body: some View {
        VStack(spacing: 6) {
            content
            if !share.peers.isEmpty { peerRow }
        }
        .padding(8)
        .islandCard(width: IslandLayout.smallCard)
        .overlay {
            RoundedRectangle(cornerRadius: IslandLayout.cardRadius)
                .strokeBorder(.white.opacity(isTargeted ? 0.8 : 0),
                              style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { store.add(providers: $0) }
    }

    private var content: some View {
        Group {
            if store.visibleItems.isEmpty {
                VStack(spacing: 3) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 15))
                    Text("Drop files").font(.system(size: 9.5))
                }
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            } else {
                VStack(spacing: 6) {
                    grid
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
    }

    private var peerRow: some View {
        HStack(spacing: 6) {
            ForEach(share.peers.prefix(2)) { PeerTarget(peer: $0) }
            Spacer(minLength: 0)
        }
    }

    private var grid: some View {
        let overflow = store.visibleItems.count > maxCells
        let shown = overflow ? Array(store.visibleItems.prefix(maxCells - 1)) : store.visibleItems
        let rest = overflow ? Array(store.visibleItems.dropFirst(maxCells - 1)) : []
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 2),
                         alignment: .leading, spacing: 6) {
            ForEach(shown) { cell($0) }
            if overflow { moreTile(rest) }
        }
    }

    private func moreTile(_ rest: [ShelfStore.Item]) -> some View {
        Menu {
            ForEach(rest) { item in
                Menu(item.name) {
                    Button("Open") { store.open(item) }
                    Button("Show in Finder") { store.reveal(item) }
                    Button("Remove") { store.remove(item) }
                }
            }
        } label: {
            Text("+\(rest.count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.12)))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: 28, height: 28)
    }

    private var actions: some View {
        HStack(spacing: 7) {
            Button { store.airDrop(store.visibleItems) } label: { Image(systemName: "dot.radiowaves.up.forward") }
            ShareLink(items: store.visibleItems.map(\.url)) { Image(systemName: "square.and.arrow.up") }
            Button { store.clear() } label: { Image(systemName: "trash") }
            Spacer(minLength: 0)
            Text("\(store.visibleItems.count)").font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.4))
        }
        .font(.system(size: 10.5))
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.6))
    }

    private func cell(_ item: ShelfStore.Item) -> some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
            .resizable().frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(item.name)
            .onTapGesture(count: 2) { store.open(item) }
            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
            .contextMenu {
                Button("Open") { store.open(item) }
                Button("Show in Finder") { store.reveal(item) }
                Button("AirDrop") { store.airDrop([item]) }
                ForEach(share.peers) { peer in
                    Button("Send to \(peer.name)") { share.send([item.url], to: peer) }
                }
                Divider()
                Button("Remove") { store.remove(item) }
            }
    }
}

/// A drop target that sends dropped files to one paired Mac.
private struct PeerTarget: View {
    @Environment(NotchShare.self) private var share
    let peer: NotchShare.Peer
    @State private var isTargeted = false

    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(isTargeted ? 0.3 : 0.12))
            if share.sending.contains(peer.id) {
                ProgressView().controlSize(.mini).scaleEffect(0.6)
            } else {
                Image(systemName: "laptopcomputer").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: 18, height: 18)
        .help(peer.name)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
            guard !files.isEmpty else { return false }
            Task {
                var urls: [URL] = []
                for provider in files { if let url = await provider.fileURL() { urls.append(url) } }
                share.send(urls, to: peer)
            }
            return true
        }
    }
}

private extension NSItemProvider {
    nonisolated func fileURL() async -> URL? {
        await withCheckedContinuation { continuation in
            _ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }
}
