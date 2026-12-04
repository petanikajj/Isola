import Foundation
import Observation

/// What the island says about running downloads. Plain values in, text and numbers out, so tests need no Progress.
nonisolated struct DownloadRules {
    struct Item: Equatable {
        var name: String?
        var completed: Int64
        var total: Int64
    }

    struct Snapshot: Equatable {
        var fraction: Double?
        var label: String
    }

    /// A download must still run this long before it is shown, so small files don't flash.
    static let showAfter: Duration = .milliseconds(500)
    static let updateInterval: TimeInterval = 0.25
    static let updateStep = 0.005

    /// Safari works in "<name>.download" until the file is done.
    static func name(of url: URL) -> String {
        url.pathExtension.lowercased() == "download" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }

    static func label(_ items: [Item]) -> String {
        guard items.count == 1 else { return "Downloading \(items.count) files" }
        return "Downloading \(items[0].name ?? "a file")"
    }

    /// Bytes done over bytes expected, among the downloads that know their size.
    static func fraction(_ items: [Item]) -> Double? {
        let known = items.filter { $0.total > 0 }
        guard !known.isEmpty else { return nil }
        let done = known.reduce(0) { $0 + $1.completed }, total = known.reduce(0) { $0 + $1.total }
        return min(max(Double(done) / Double(total), 0), 1)
    }

    /// Finder copies and other apps publish progress for the folder too; only downloads count.
    static func isDownload(kind: String?) -> Bool { kind == Progress.FileOperationKind.downloading.rawValue }

    /// The finished file. Stopped or cancelled downloads end without a file, or still as ".download".
    static func finishedFile(isFinished: Bool, url: URL?) -> URL? {
        guard isFinished, let url, url.pathExtension.lowercased() != "download" else { return nil }
        return url
    }

    static func shouldUpdate(last: Snapshot, now: Snapshot, elapsed: TimeInterval) -> Bool {
        guard elapsed >= updateInterval else { return false }
        if last.label != now.label { return true }
        switch (last.fraction, now.fraction) {
        case let (a?, b?): return abs(a - b) >= updateStep
        case (nil, nil): return false
        default: return true
        }
    }
}

/// Running downloads in the island; a finished file goes on the Shelf.
/// macOS publishes each download's Progress for its folder, so there is nothing to watch or list.
final class Downloads {
    static let id = "downloads"
    static let symbol = "arrow.down.circle.fill"

    private final class Entry {
        let progress: Progress
        var shown = false
        var watch: NSKeyValueObservation?
        init(_ progress: Progress) { self.progress = progress }

        var item: DownloadRules.Item {
            .init(name: progress.fileURL.map(DownloadRules.name), completed: progress.completedUnitCount, total: progress.totalUnitCount)
        }
        var kind: String? { progress.userInfo[.fileOperationKindKey] as? String }
    }

    private let model: IslandModel
    private let preferences: Preferences
    private let shelf: ShelfStore
    private let folder: URL
    /// Test hook: watch the folder whatever the feature switch says.
    private let ignoresSwitch: Bool
    private var token: Any?
    private var running: [ObjectIdentifier: Entry] = [:]
    private var pushed: DownloadRules.Snapshot?
    private var pushedAt = Date.distantPast
    private var retry: Task<Void, Never>?

    init(model: IslandModel, preferences: Preferences, shelf: ShelfStore, ignoresSwitch: Bool = false,
         folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        self.model = model
        self.preferences = preferences
        self.shelf = shelf
        self.folder = folder
        self.ignoresSwitch = ignoresSwitch
    }

    func start() { sync() }

    private var isOn: Bool { ignoresSwitch || preferences.isEnabled(.downloads) }

    private func sync() {
        withObservationTracking {
            _ = preferences.isEnabled(.downloads)
        } onChange: { [weak self] in
            Task { @MainActor in self?.sync() }
        }
        if isOn { subscribe() } else { unsubscribe() }
    }

    private func subscribe() {
        guard token == nil else { return }
        // Callbacks may come from any thread: only hop to the main actor, carrying what the Progress says right now.
        token = Progress.addSubscriber(forFileURL: folder) { @Sendable [weak self] progress in
            Task { @MainActor in self?.begin(progress) }
            return { @Sendable in
                let kind = progress.userInfo[.fileOperationKindKey] as? String
                let file = DownloadRules.finishedFile(isFinished: progress.isFinished, url: progress.fileURL)
                Task { @MainActor in self?.end(progress, kind: kind, file: file) }
            }
        }
    }

    private func unsubscribe() {
        if let token { Progress.removeSubscriber(token) }
        token = nil
        running.removeAll()
        refresh()
    }

    private func begin(_ progress: Progress) {
        guard isOn else { return }   // even when already finished: a tiny file still gets its check in end()
        let entry = Entry(progress)
        // The kind can still be missing at first: undecided until it shows, and never shown while undecided.
        if let kind = entry.kind, !DownloadRules.isDownload(kind: kind) { return }
        entry.watch = progress.observe(\.fractionCompleted, options: []) { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        let id = ObjectIdentifier(progress)
        running[id] = entry
        Task { [weak self] in
            try? await Task.sleep(for: DownloadRules.showAfter)
            guard let self, let entry = running[id] else { return }
            if DownloadRules.isDownload(kind: entry.kind) { entry.shown = true } else { running[id] = nil }
            refresh()
        }
    }

    private func end(_ progress: Progress, kind: String?, file: URL?) {
        guard running.removeValue(forKey: ObjectIdentifier(progress)) != nil else { return }
        refresh()
        if DownloadRules.isDownload(kind: kind), let file { finish(file) }
    }

    /// The Shelf only keeps a reference; the file stays in Downloads.
    func finish(_ file: URL) {
        if preferences.isEnabled(.shelf), preferences.downloadsToShelf { shelf.add([file]) }
        model.post(IslandActivity(id: "downloads.done", priority: 20, duration: 3,
                                  kind: .message(symbol: Self.symbol, title: "Downloaded", subtitle: file.lastPathComponent),
                                  tint: .accent, mark: .check, appPath: file.path))
    }

    private func refresh() {
        let items = running.values.filter(\.shown).map(\.item)
        guard isOn, !items.isEmpty else {
            if pushed != nil { model.dismiss(id: Self.id); pushed = nil }
            return
        }
        let now = DownloadRules.Snapshot(fraction: DownloadRules.fraction(items), label: DownloadRules.label(items))
        let activity = IslandActivity(id: Self.id, priority: 12, duration: nil,
                                      kind: .hud(symbol: Self.symbol, value: now.fraction, label: now.label), tint: .accent)
        guard let last = pushed else {
            model.post(activity)
            pushed = now; pushedAt = .now
            return
        }
        let elapsed = Date.now.timeIntervalSince(pushedAt)
        if DownloadRules.shouldUpdate(last: last, now: now, elapsed: elapsed) {
            model.update(activity)
            pushed = now; pushedAt = .now
        } else if retry == nil, DownloadRules.shouldUpdate(last: last, now: now, elapsed: .infinity) {
            // Changed inside the quiet time and maybe no more updates coming: look again when it is over.
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(DownloadRules.updateInterval - elapsed))
                self?.retry = nil
                self?.refresh()
            }
        }
    }
}
