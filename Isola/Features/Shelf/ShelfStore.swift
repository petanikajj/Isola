import AppKit
import Observation
import UniformTypeIdentifiers

/// Files the user parked on the island. Items are references to paths, not copies.
@Observable final class ShelfStore {
    struct Item: Identifiable, Hashable {
        let id: UUID
        let url: URL
        var name: String { url.lastPathComponent }
    }

    private static let key = "isola.shelfItems"

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let receivedRoot: URL
    @ObservationIgnored private let trash: (URL) throws -> Void
    private(set) var items: [Item]

    /// Items whose file exists now; entries on an unmounted drive stay stored and reappear when it returns.
    var visibleItems: [Item] { items.filter { FileManager.default.fileExists(atPath: $0.url.path) } }

    init(model: IslandModel, preferences: Preferences, defaults: UserDefaults = .standard,
         receivedRoot: URL = ShareTransport.receivedRoot,
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.model = model
        self.preferences = preferences
        self.defaults = defaults
        self.receivedRoot = receivedRoot
        self.trash = trash
        items = (defaults.stringArray(forKey: Self.key) ?? [])
            .map { Item(id: UUID(), url: URL(fileURLWithPath: $0)) }
    }

    func add(_ urls: [URL]) {
        var known = Set(items.map { $0.url.standardizedFileURL.path })
        var added = 0
        for url in urls where url.isFileURL && known.insert(url.standardizedFileURL.path).inserted {
            items.append(Item(id: UUID(), url: url.standardizedFileURL))
            added += 1
        }
        guard added > 0 else { return }
        persist()
        guard preferences.isEnabled(.shelf) else { return }
        model.post(IslandActivity(
            id: "shelf.added", priority: 20, duration: 2,
            kind: .message(symbol: "tray.and.arrow.down.fill", title: "Added to Shelf",
                           subtitle: added == 1 ? "1 item" : "\(added) items"), mark: .check))
    }

    func add(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        // Collect the whole drop first so it is one add (one "Added to Shelf · N items"), not N.
        let batch = DropBatch(remaining: fileProviders.count)
        for provider in fileProviders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in
                    if let url { batch.urls.append(url) }
                    batch.remaining -= 1
                    if batch.remaining == 0 { self.add(batch.urls) }
                }
            }
        }
        return !fileProviders.isEmpty
    }

    func remove(_ item: Item) {
        remove([item])
    }

    /// Only what is shown: entries on an unmounted drive stay.
    func clear() {
        remove(visibleItems)
    }

    private func remove(_ gone: [Item]) {
        let ids = Set(gone.filter(trashReceived).map(\.id))
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    /// Files from notch-to-notch sharing live in Received/<UUID>/ and may be the only copy: the file goes to the Trash,
    /// then its folder if nothing else is in it. False when the Trash refused, so the item stays on the shelf.
    private func trashReceived(_ item: Item) -> Bool {
        let folder = item.url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard folder.deletingLastPathComponent().path == receivedRoot.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: item.url.path) else { return true }
        guard (try? trash(item.url)) != nil else { return false }
        rmdir(folder.path)   // does nothing unless it is empty
        return true
    }

    func airDrop(_ items: [Item]) {
        let urls = items.map(\.url)
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else { return }
        service.perform(withItems: urls)
    }

    func reveal(_ item: Item) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }

    func open(_ item: Item) { NSWorkspace.shared.open(item.url) }

    private func persist() {
        defaults.set(items.map(\.url.path), forKey: Self.key)
    }
}

private final class DropBatch {
    var remaining: Int
    var urls: [URL] = []
    init(remaining: Int) { self.remaining = remaining }
}
