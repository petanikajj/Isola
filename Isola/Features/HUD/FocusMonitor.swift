import AppKit

struct FocusMode: Equatable {
    var id: String
    var name: String
    var symbol: String?
}

final class FocusMonitor {
    private let model: IslandModel
    private let preferences: Preferences
    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/DoNotDisturb/DB")
    private var current: FocusMode?
    private var debounce: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    nonisolated(unsafe) private var watcher: DispatchSourceFileSystemObject?

    init(model: IslandModel, preferences: Preferences) {
        self.model = model
        self.preferences = preferences
    }

    deinit {
        watcher?.cancel()
        debounce?.cancel()
        poll?.cancel()
    }

    func start() {
        guard poll == nil, watcher == nil else { return }
        if tryWatch() { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if self?.tryWatch() ?? true { return }
            }
        }
    }

    /// Reads once to prime state (nil = no Full Disk Access), then watches the DB directory.
    private func tryWatch() -> Bool {
        guard let mode = readMode() else { return false }
        current = mode
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return true }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleRead() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
        return true
    }

    private func scheduleRead() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.3))   // files are replaced in bursts
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func refresh() {
        guard let new = readMode() else { return }
        guard new?.id != current?.id else { return }
        let old = current
        current = new
        guard preferences.isEnabled(.systemHUD), preferences.enabledHUDs.contains(.focus),
              let shown = new ?? old else { return }
        model.post(IslandActivity(
            id: "hud.focus", priority: 30, duration: 3,
            kind: .message(symbol: shown.symbol ?? "moon.fill", title: shown.name, subtitle: new == nil ? "Off" : "On"),
            tint: new == nil ? .white : .accent, mark: .toggle(new != nil)))
    }

    /// nil = unreadable (no access); .some(nil) = readable, no active mode.
    private func readMode() -> Optional<FocusMode?> {
        guard let assertions = try? Data(contentsOf: dir.appendingPathComponent("Assertions.json")) else { return nil }
        guard let id = Self.activeModeID(assertions: assertions) else { return .some(nil) }
        let configs = try? Data(contentsOf: dir.appendingPathComponent("ModeConfigurations.json"))
        return .some(Self.mode(id: id, configs: configs))
    }

    static func activeModeID(assertions: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: assertions)) as? [String: Any],
              let data = (root["data"] as? [[String: Any]])?.first,
              let records = data["storeAssertionRecords"] as? [[String: Any]] else { return nil }
        return records.lazy
            .compactMap { ($0["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String }
            .first
    }

    static func mode(id: String, configs: Data?) -> FocusMode {
        let mode = configs
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
            .flatMap { ($0["data"] as? [[String: Any]])?.first?["modeConfigurations"] as? [String: Any] }
            .flatMap { ($0[id] as? [String: Any])?["mode"] as? [String: Any] }
        let fallback = id == "com.apple.donotdisturb.mode.default" ? "Do Not Disturb" : "Focus"
        // Some Focus symbols (Work, Mindfulness, Gaming…) are private to macOS and would draw nothing here.
        let symbol = (mode?["symbolImageName"] as? String).flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0
        }
        return FocusMode(id: id, name: mode?["name"] as? String ?? fallback, symbol: symbol)
    }
}
