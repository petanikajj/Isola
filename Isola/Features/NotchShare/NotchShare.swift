import CoreServices
import Foundation
import Network
import Observation

/// Sends files between Macs running Isola. Bonjour finds peers, TLS-PSK (keyed by the pairing key) authenticates.
@Observable final class NotchShare {
    struct Peer: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    private(set) var peers: [Peer] = []
    private(set) var pairingKey: String?
    private(set) var sending: Set<String> = []

    @ObservationIgnored private let model: IslandModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let shelf: ShelfStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var runningKey: String?
    @ObservationIgnored private var generation = 0
    /// The transfers made with `transfersKey`, both ways. They end when sharing is turned off or the key changes,
    /// not when a listener has to be rebuilt.
    @ObservationIgnored private var transfers = ShareTransfers()
    @ObservationIgnored private var transfersKey: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private lazy var deviceID: String = {
        if let id = defaults.string(forKey: "isola.share.deviceID") { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "isola.share.deviceID")
        return id
    }()
    @ObservationIgnored private let macName = Host.current().localizedName ?? "Mac"

    init(model: IslandModel, preferences: Preferences, shelf: ShelfStore, defaults: UserDefaults = .standard) {
        self.model = model
        self.preferences = preferences
        self.shelf = shelf
        self.defaults = defaults
        pairingKey = ShareKey.load()
    }

    func start() {
        guard !started else { return }
        started = true
        reconcile()
    }

    /// False when the Keychain refused the new key; the old one then stays in use.
    @discardableResult func generateKey() -> Bool {
        let key = ShareKey.generate()
        guard ShareKey.save(key) else { return false }
        pairingKey = key
        return true
    }

    func setKey(_ text: String) -> Bool {
        guard let key = ShareKey.normalize(text), ShareKey.save(key) else { return false }
        pairingKey = key
        return true
    }

    /// Received files land on the shelf, so sharing needs both features on (and a key).
    static func activeKey(_ key: String?, preferences: Preferences) -> String? {
        preferences.isEnabled(.notchShare) && preferences.isEnabled(.shelf) ? key : nil
    }

    /// Runs the network only while enabled and paired; re-armed after every change of either.
    private func reconcile() {
        let key = Self.activeKey(pairingKey, preferences: preferences)
        if key != runningKey { stop() }
        if key != transfersKey {
            transfers.cancelAll()
            transfers = ShareTransfers()
            transfersKey = key
        }
        if let key, runningKey == nil { run(key: key) }
        withObservationTracking {
            _ = preferences.isEnabled(.notchShare)
            _ = preferences.isEnabled(.shelf)
            _ = pairingKey
        } onChange: { [weak self] in
            Task { @MainActor in self?.reconcile() }
        }
    }

    private func stop() {
        generation += 1
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        runningKey = nil
        peers = []
    }

    private func run(key: String) {
        guard let psk = ShareKey.psk(for: key), let fingerprint = ShareKey.fingerprint(of: key) else { return }
        runningKey = key
        generation += 1
        let gen = generation
        let root = ShareTransport.receivedRoot
        let name = macName, id = deviceID

        let failed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.restart(after: gen) }
        }
        listener = ShareTransport.makeListener(psk: psk, name: name, id: id, fingerprint: fingerprint, root: root,
                                               transfers: transfers, onFailed: failed) { [weak self] url, from in
            Task { @MainActor in self?.received(url, from: from) }
        }
        guard listener != nil else { return failed() }
        browser = ShareTransport.makeBrowser(psk: psk, ownID: id, fingerprint: fingerprint, onFailed: failed) { [weak self] found in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.peers = found.map { Peer(id: $0.id, name: $0.name, endpoint: $0.endpoint) }
            }
        }
    }

    /// A listener or browser died (network change, port clash): rebuild both after a pause.
    private func restart(after gen: Int) {
        guard generation == gen, let key = runningKey else { return }
        stop()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.runningKey == nil, Self.activeKey(self.pairingKey, preferences: self.preferences) == key
            else { return }
            self.run(key: key)
        }
    }

    /// The sender was told the file arrived, so it is kept even if the feature was turned off in the same moment.
    private func received(_ url: URL, from: String) {
        shelf.add([url])
        guard preferences.isEnabled(.notchShare) else { return }
        model.post(IslandActivity(id: "share.received", priority: 30, duration: 4,
                                  kind: .message(symbol: "dot.radiowaves.left.and.right", title: "From \(from)",
                                                 subtitle: url.lastPathComponent), tint: .accent,
                                  mark: .symbol("arrow.down.circle.fill")))
    }

    func send(_ urls: [URL], to peer: Peer) {
        guard let key = runningKey, let psk = ShareKey.psk(for: key), !sending.contains(peer.id) else { return }
        guard !urls.isEmpty else { return post(failure: ShareError.unreadable.reason) }
        // A link's own size is the length of its path: send the file it points to.
        let files = urls.map { (url: $0.resolvingSymlinksInPath(), name: $0.lastPathComponent) }
            .filter { (try? $0.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
        guard !files.isEmpty else { return post(failure: "Folders aren't supported yet") }
        sending.insert(peer.id)
        let from = macName, transfers = transfers
        Task {
            defer { sending.remove(peer.id) }
            var sent = 0
            do {
                for file in files {
                    try await ShareTransport.send(file.url, name: file.name, to: peer.endpoint, psk: psk, from: from, transfers: transfers)
                    sent += 1
                }
                guard preferences.isEnabled(.notchShare) else { return }
                model.post(IslandActivity(id: "share.sent", priority: 20, duration: 3,
                                          kind: .message(symbol: "paperplane.fill", title: "Sent to \(peer.name)",
                                                         subtitle: files.count < urls.count ? "Folders skipped"
                                                             : files.count == 1 ? files[0].name
                                                             : "\(files.count) files"),
                                          tint: .accent, mark: .check))
            } catch {
                let reason = (error as? ShareError)?.reason ?? "Couldn't connect"
                post(failure: sent > 0 ? "\(sent) of \(files.count) sent · \(reason)" : reason)
            }
        }
    }

    private func post(failure reason: String) {
        guard preferences.isEnabled(.notchShare) else { return }
        model.post(IslandActivity(id: "share.sent", priority: 20, duration: 3,
                                  kind: .message(symbol: "paperplane.fill", title: "Couldn't send",
                                                 subtitle: reason), tint: .red, mark: .cross))
    }
}

nonisolated enum ShareError: Error {
    case timeout, closed, rejected, tooBig, unreadable
    var reason: String {
        switch self {
        case .timeout: "Mac not reachable"
        case .closed: "Connection lost"
        case .rejected: "Mac refused the file"
        case .tooBig: "Files over 5 GB can't be sent"
        case .unreadable: "Couldn't read the file"
        }
    }
}

// MARK: - Wire format (pure)

nonisolated enum ShareWire {
    struct Header: Codable, Equatable {
        var v: Int = 1
        var name: String
        var size: Int64
        var from: String
    }

    static let maxHeader = 16 * 1024
    static let maxSize: Int64 = 5_000_000_000
    static let chunk = 256 * 1024

    /// 4-byte big-endian length followed by the JSON header.
    static func encode(_ header: Header) -> Data {
        let json = (try? JSONEncoder().encode(header)) ?? Data()
        var length = UInt32(json.count).bigEndian
        return Data(bytes: &length, count: 4) + json
    }

    /// Header length from the 4-byte prefix, nil when it is out of range.
    static func headerLength(_ prefix: Data) -> Int? {
        guard prefix.count == 4 else { return nil }
        let n = prefix.reduce(0) { $0 << 8 | Int($1) }
        return (1...maxHeader).contains(n) ? n : nil
    }

    static func decodeHeader(_ json: Data) -> Header? {
        guard json.count <= maxHeader, let h = try? JSONDecoder().decode(Header.self, from: json),
              h.v == 1, (0...maxSize).contains(h.size), !h.name.isEmpty else { return nil }
        return h
    }

    /// A peer-supplied name is only ever a file name: no path, no control chars, no leading dot.
    static func safeFileName(_ name: String) -> String {
        let last = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        var clean = String(String.UnicodeScalarView(last.unicodeScalars.filter {
            $0 != ":" && !$0.properties.generalCategory.isControl
        }))
        clean = String(clean.drop { $0 == "." || $0.isWhitespace }).trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return "file" }
        // Filesystems cap names at 255 UTF-8 bytes; cut the stem, not the extension.
        let limit = 240
        guard clean.utf8.count > limit else { return clean }
        let ext = (clean as NSString).pathExtension
        let tail = ext.utf8.count <= 20 && !ext.isEmpty ? "." + ext : ""
        var stem = String(clean.dropLast(tail.count))
        while stem.utf8.count + tail.utf8.count > limit { stem.removeLast() }
        return (stem.isEmpty ? "file" : stem) + tail
    }
}

private extension Unicode.GeneralCategory {
    nonisolated var isControl: Bool { self == .control || self == .format || self == .lineSeparator || self == .paragraphSeparator }
}

// MARK: - Transport (all off the main actor)

nonisolated enum ShareTransport {
    private static let queue = DispatchQueue(label: "app.isola.notchshare")
    private static let active = Counter(limit: 4)
    /// A paired peer that goes quiet this long mid-transfer is dropped (and its partial file deleted).
    static let stallTimeout: Duration = .seconds(30)
    private static let type = "_isola._tcp"

    static var receivedRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Isola/Received", isDirectory: true)
    }

    static func parameters(psk: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("isola".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        // Keepalive so a vanished peer fails the connection instead of hanging an ack wait forever.
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let params = NWParameters(tls: tls, tcp: tcp)
        params.includePeerToPeer = true
        return params
    }

    struct Found: Sendable { let id: String; let name: String; let endpoint: NWEndpoint }

    /// Only Macs with the same key: anything else on the network (or an older Isola) couldn't be sent to.
    static func peer(txt: NWTXTRecord, name: String, endpoint: NWEndpoint, ownID: String, fingerprint: String) -> Found? {
        guard let id = txt["id"], id != ownID, txt["k"] == fingerprint else { return nil }
        return Found(id: id, name: name, endpoint: endpoint)
    }

    static func makeBrowser(psk: Data, ownID: String, fingerprint: String, onFailed: @escaping @Sendable () -> Void,
                            onChange: @escaping @Sendable ([Found]) -> Void) -> NWBrowser {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: parameters(psk: psk))
        browser.stateUpdateHandler = { if case .failed = $0 { onFailed() } }
        browser.browseResultsChangedHandler = { results, _ in
            let found: [Found] = results.compactMap { result in
                guard case .bonjour(let txt) = result.metadata,
                      case .service(let name, _, _, _) = result.endpoint else { return nil }
                return peer(txt: txt, name: name, endpoint: result.endpoint, ownID: ownID, fingerprint: fingerprint)
            }
            onChange(found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
        browser.start(queue: queue)
        return browser
    }

    static func makeListener(psk: Data, name: String, id: String, fingerprint: String, root: URL, transfers: ShareTransfers,
                             onFailed: @escaping @Sendable () -> Void,
                             onFile: @escaping @Sendable (URL, String) -> Void) -> NWListener? {
        guard let listener = try? NWListener(using: parameters(psk: psk)) else { return nil }
        var service = NWListener.Service(name: name, type: type)
        service.txtRecordObject = NWTXTRecord(["id": id, "k": fingerprint])
        listener.service = service
        listener.stateUpdateHandler = { if case .failed = $0 { onFailed() } }
        listener.newConnectionHandler = { connection in
            // ponytail: global cap, not per peer; plenty for a handful of your own Macs.
            guard active.enter() else { connection.cancel(); return }
            Task {
                defer { active.leave() }
                if let (url, from) = await receive(connection, root: root, transfers: transfers) { onFile(url, from) }
            }
        }
        listener.start(queue: queue)
        return listener
    }

    // MARK: Send

    @concurrent static func send(_ file: URL, name: String, to endpoint: NWEndpoint, psk: Data, from: String,
                                 transfers: ShareTransfers = ShareTransfers()) async throws {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value,
              let handle = try? FileHandle(forReadingFrom: file) else { throw ShareError.unreadable }
        defer { try? handle.close() }
        guard size <= ShareWire.maxSize else { throw ShareError.tooBig }
        let connection = NWConnection(to: endpoint, using: parameters(psk: psk))
        defer { connection.cancel(); transfers.remove(connection) }
        guard transfers.add(connection) else { throw ShareError.closed }
        try await connection.waitReady()
        let progress = Counter(limit: .max)
        let watchdog = watch(connection, progress: progress)
        defer { watchdog.cancel() }
        do {
            try await connection.sendAll(ShareWire.encode(.init(name: name, size: size, from: from)))
            // Listens from the start: a Mac that refuses says so while the file is still being sent.
            let answered = Counter(limit: 1)
            let answer = Task {
                defer { _ = answered.enter() }
                return try await connection.receiveExactly(1)
            }
            var remaining = size
            while remaining > 0, answered.value == 0 {
                guard let data = try handle.read(upToCount: Int(min(Int64(ShareWire.chunk), remaining))), !data.isEmpty
                else { throw ShareError.closed }   // file shrank while sending
                try await connection.sendAll(data)
                remaining -= Int64(data.count)
                _ = progress.enter()
            }
            guard try await answer.value == Data([1]), remaining == 0 else { throw ShareError.rejected }
        } catch let error as ShareError {
            throw error
        } catch {
            throw ShareError.closed   // it did connect
        }
    }

    /// Cancels a connection that makes no progress. That fails its pending send or receive, which unwinds the transfer.
    private static func watch(_ connection: NWConnection, progress: Counter) -> Task<Void, Never> {
        Task {
            var seen = -1
            while !Task.isCancelled {
                try? await Task.sleep(for: stallTimeout)
                let now = progress.value
                if now == seen { connection.cancel(); return }
                seen = now
            }
        }
    }

    // MARK: Receive

    /// Tells the sender no, then reads on until it hangs up: closing with data unread could lose the answer.
    private static func refuse(_ connection: NWConnection) async {
        try? await connection.sendAll(Data([0]))
        while (try? await connection.receiveChunk(max: ShareWire.chunk)) != nil {}
    }

    @concurrent static func receive(_ connection: NWConnection, root: URL,
                                    transfers: ShareTransfers = ShareTransfers()) async -> (URL, String)? {
        defer { connection.cancel(); transfers.remove(connection) }
        guard transfers.add(connection) else { return nil }
        let progress = Counter(limit: .max)
        let watchdog = watch(connection, progress: progress)
        defer { watchdog.cancel() }
        var folder: URL?
        do {
            try await connection.waitReady(timeout: 3)   // short: unauthenticated peers must not hold a slot
            let prefix = try await connection.receiveExactly(4)
            guard let length = ShareWire.headerLength(prefix),
                  let header = ShareWire.decodeHeader(try await connection.receiveExactly(length)) else {
                await refuse(connection)
                return nil
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let free = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            guard header.size + 1_000_000_000 < free else {   // keep 1 GB spare
                await refuse(connection)
                return nil
            }

            let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            folder = dir
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(ShareWire.safeFileName(header.name))
            guard FileManager.default.createFile(atPath: dest.path, contents: nil) else { throw ShareError.unreadable }
            let handle = try FileHandle(forWritingTo: dest)
            defer { try? handle.close() }

            var remaining = header.size
            while remaining > 0 {
                let data = try await connection.receiveChunk(max: Int(min(Int64(ShareWire.chunk), remaining)))
                try handle.write(contentsOf: data)
                remaining -= Int64(data.count)
                _ = progress.enter()
            }
            // Same treatment as AirDrop/Safari downloads: Gatekeeper checks it before it opens or runs.
            var values = URLResourceValues()
            values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Isola",
                                           kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
            var quarantined = dest
            try quarantined.setResourceValues(values)
            try await connection.sendAll(Data([1]))
            return (dest, String(header.from.prefix(60)))
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return nil
        }
    }
}

private extension NWConnection {
    /// Starts the connection and returns once it is ready; a connection that isn't ready in `timeout` s is cancelled.
    nonisolated func waitReady(timeout seconds: Int = 10) async throws {
        let states = AsyncStream<NWConnection.State> { continuation in
            stateUpdateHandler = { state in
                continuation.yield(state)
                if case .cancelled = state { continuation.finish() }
            }
        }
        start(queue: DispatchQueue(label: "app.isola.notchshare.connection"))
        let timeout = Task { [self] in
            // Cancelled once ready: the connection must stay open then.
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            cancel()
        }
        defer { timeout.cancel() }
        for await state in states {
            switch state {
            case .ready: return
            case .failed(let error): throw error
            case .waiting(let error): throw error
            case .cancelled: throw ShareError.timeout
            default: continue
            }
        }
        throw ShareError.timeout
    }

    nonisolated func receiveChunk(max: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(throwing: ShareError.closed) }
            }
        }
    }

    nonisolated func receiveExactly(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count { data += try await receiveChunk(max: count - data.count) }
        return data
    }

    nonisolated func sendAll(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}

/// The connections made with one key, so that turning it off (or changing the key) ends them.
nonisolated final class ShareTransfers: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [ObjectIdentifier: NWConnection] = [:]
    private var ended = false

    /// False once ended: the connection must not be used.
    func add(_ connection: NWConnection) -> Bool {
        lock.withLock {
            if !ended { open[ObjectIdentifier(connection)] = connection }
            return !ended
        }
    }
    func remove(_ connection: NWConnection) { lock.withLock { open[ObjectIdentifier(connection)] = nil } }
    func cancelAll() {
        let connections = lock.withLock { ended = true; return Array(open.values) }
        connections.forEach { $0.cancel() }
    }
}

/// Lock-protected counter, usable from any thread.
nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    var value: Int { lock.withLock { count } }
    /// Increments unless at the limit.
    func enter() -> Bool { lock.withLock { count < limit ? (count += 1, true).1 : false } }
    func leave() { lock.withLock { count -= 1 } }
}
