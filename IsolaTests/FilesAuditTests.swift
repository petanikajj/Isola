import AppKit
import Network
import Testing
@testable import Isola

/// What a transfer's far end got, set from the connection's own queue.
private nonisolated final class Received: @unchecked Sendable {
    var url: URL?
    var done = false
}

/// Mac Care, Shelf, Clipboard and sharing: everything that removes, keeps or moves files. Temp folders, fake Trash, UNIX sockets.
@MainActor @Suite(.serialized)
final class FilesAuditTests {
    private let dir = URL(filePath: NSTemporaryDirectory()).appending(path: "isola-files-\(UUID().uuidString.prefix(8))")
    private let box = DefaultsBox()
    private let fm = FileManager.default

    init() throws { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: dir) }

    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: dir.appending(path: path).path) }

    @discardableResult private func file(_ path: String, _ data: Data = Data("x".utf8)) throws -> URL {
        let url = dir.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func app(_ path: String, id: String) throws -> URL {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try file(path + "/Contents/Info.plist", plist)
        return dir.appending(path: path)
    }

    // MARK: Uninstaller

    private func refusal(_ url: URL, _ id: String? = "com.foo.App") -> String? {
        UninstallPlan.refusal(appURL: url, bundleID: id, ownBundleID: "app.isola.Isola")
    }

    @Test func linksToAppsAreRefused() throws {
        let real = try app("Applications/Foo.app", id: "com.foo.App")
        let nested = try app("Applications/Big.app/Contents/Helpers/H.app", id: "com.big.h")
        let link = dir.appending(path: "Foo.app"), folder = dir.appending(path: "helpers")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        try fm.createSymbolicLink(at: folder, withDestinationURL: nested.deletingLastPathComponent())
        #expect(refusal(link)?.contains("link") == true)
        #expect(refusal(URL(filePath: link.path, directoryHint: .isDirectory)) != nil)   // as a drop may spell it
        #expect(refusal(folder.appending(path: "H.app"))?.contains("part of another app") == true)
        #expect(refusal(real) == nil)
    }

    @Test func missingAppIsReportedAsMissing() throws {
        #expect(refusal(dir.appending(path: "Gone.app"), nil)?.contains("isn't there") == true)
        try fm.createDirectory(at: dir.appending(path: "Odd.app"), withIntermediateDirectories: true)
        #expect(refusal(dir.appending(path: "Odd.app"), nil)?.contains("no bundle identifier") == true)
    }

    @Test func leftoversNeverMatchByNameOrTakeProtectedFolders() {
        let library = ["Application Support": ["Firefox", "Isola", "MobileSync", "app.isola.Isola"], "Caches": ["Firefox"]]
        for id in ["org.mozilla.firefox", "Isola", "app.isola.Isola"] {
            let found = UninstallPlan.leftovers(bundleID: id, ownID: "app.isola.Isola", home: dir,
                                                list: { library[$0.lastPathComponent] ?? [] }, isInstalled: { _ in true })
            #expect(found.isEmpty, "\(id)")
        }
    }

    @Test func bundleIDIsReadFresh() throws {
        let url = try app("Foo.app", id: "com.first.App")
        #expect(UninstallPlan.bundleID(of: url) == "com.first.App")
        try fm.removeItem(at: url)
        _ = try app("Foo.app", id: "com.second.App")
        #expect(UninstallPlan.bundleID(of: url) == "com.second.App")
    }

    @Test func groupContainersAndSharedSettingsStartUnchecked() {
        let app = URL(filePath: "/Applications/Foo.app"), library = URL(filePath: "/Users/test/Library")
        let urls = [library.appending(path: "Caches/com.foo.App"), library.appending(path: "Group Containers/group.com.foo.App")]
        #expect(UninstallPlan.items(app: app, leftovers: urls, hasOtherCopies: false).map(\.checked) == [true, true, false])
        #expect(UninstallPlan.items(app: app, leftovers: urls, hasOtherCopies: true).map(\.checked) == [true, false, false])
    }

    @Test func helpersInsideTheAppCountAsRunning() {
        let app = URL(filePath: "/Applications/Foo.app")
        func part(_ id: String?, _ path: String?) -> Bool {
            UninstallPlan.isPart(of: app, bundleID: "com.foo.App", runningID: id, runningURL: path.map { URL(filePath: $0) })
        }
        #expect(part("com.foo.Agent", "/Applications/Foo.app/Contents/Library/LoginItems/Agent.app"))
        #expect(part("com.foo.App", "/elsewhere/Foo.app"))
        #expect(!part("com.foo.Other", "/Applications/Foo.app 2/x.app"))
        #expect(!part(nil, nil))
    }

    @Test func nothingElseMovesWhenTheAppCannot() async {
        let app = URL(filePath: "/Applications/Foo.app"), prefs = URL(filePath: "/tmp/com.foo.App.plist")
        let items = [CareItem(url: app), CareItem(url: prefs)]
        var asked: [[URL]] = []
        let failed = await trashReport(items, first: app) { urls in asked.append(urls); return ([], "Not allowed.") }
        #expect(failed.moved.isEmpty && asked == [[app]] && failed.message.contains("nothing was moved. Not allowed."))
        asked = []
        let done = await trashReport(items, first: app) { urls in asked.append(urls); return (Set(urls), nil) }
        #expect(done.moved == [app, prefs] && asked == [[app], [prefs]])
        asked = []
        _ = await trashReport([items[1]], first: app) { urls in asked.append(urls); return (Set(urls), nil) }
        #expect(asked == [[prefs]])   // the app itself isn't selected
        let part = await trashReport(items) { _ in ([app], "Busy.") }
        #expect(part.message == "Moved 1 item to the Trash. 1 couldn't be moved (Busy.): com.foo.App.plist.")
    }

    /// Apps from the App Store or an installer belong to root. A folder without write access is refused the same way.
    @Test func finderMovesWhatIsolaMayNot() async throws {
        let app = fm.temporaryDirectory.appending(path: "IsolaLocked-\(UUID().uuidString).app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: app.path)
        defer { try? fm.removeItem(at: app) }
        var asked: [[URL]] = []
        let cancelled = await CareFiles.recycle([app]) { asked.append($0); return "Cancelled." }
        #expect(cancelled.moved.isEmpty && cancelled.error == "Cancelled." && asked == [[app]])
        let done = await CareFiles.recycle([app]) { urls in
            for url in urls { try? FileManager.default.removeItem(at: url) }
            return nil
        }
        #expect(done.moved == [app] && done.error == nil)
    }

    @Test func missingFilesAreNotSentToFinder() async {
        let gone = fm.temporaryDirectory.appending(path: "IsolaGone-\(UUID().uuidString)")
        var asked = false
        let result = await CareFiles.recycle([gone]) { _ in asked = true; return nil }
        #expect(result.moved.isEmpty && !asked)
    }

    @Test func alertListsEverythingAndReturnDoesNothing() throws {
        let urls = (1...30).map { URL(filePath: "/tmp/thing\($0)") }
        let alert = trashAlert(urls.map { CareItem(url: $0) }, app: "Foo")
        alert.layout()   // what runModal does first
        let list = try #require((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)
        #expect(list.string.components(separatedBy: "\n") == urls.map(\.path))
        alert.window.layoutIfNeeded()
        if let container = list.textContainer { list.layoutManager?.ensureLayout(for: container) }
        let drawn = list.textContainer.flatMap { list.layoutManager?.usedRect(for: $0) } ?? .zero
        #expect(list.frame.width > 300 && drawn.height > 300, "\(list.frame) \(drawn)")   // 30 lines, scrolled
        #expect(alert.accessoryView?.frame.height == 220)
        #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
        #expect(alert.window.defaultButtonCell == nil)
        #expect(alert.window.initialFirstResponder === alert.buttons[1])
    }

    @Test func promptAdmitsUnknownSizes() {
        #expect(CareFiles.trashPrompt(count: 2, bytes: 0, atLeast: true) == "Move 2 items to the Trash?")
        #expect(CareFiles.trashPrompt(count: 2, bytes: 5000, atLeast: true).contains("at least \(StatsFormat.bytes(5000))"))
    }

    // MARK: Cleaner

    private func scan(running: Set<String> = [], installed: Set<String> = []) throws -> [CareItem] {
        try #require(CleanupRules.scan(home: dir, ownID: "app.isola.Isola", ownBundle: URL(filePath: "/x"), running: running,
                                       list: CareFiles.list, isInstalled: installed.contains)).flatMap(\.items)
    }

    @Test func onlyCachesOfClosedAppsAreChecked() throws {
        for name in ["com.foo.Closed", "com.foo.Open", "com.foo.Helped"] { try file("Library/Caches/\(name)/x", Data(count: 5000)) }
        try file("Library/Developer/Xcode/DerivedData/Proj/x", Data(count: 5000))
        let items = try scan(running: ["com.foo.open", "com.foo.Helped.agent"], installed: ["com.foo.Closed", "com.foo.Open", "com.foo.Helped"])
        #expect(items.count == 4)
        #expect(items.filter(\.checked).map(\.url.lastPathComponent) == ["com.foo.Closed"])
    }

    @Test func itemsThatChangedSinceTheScanAreSkipped() {
        func stale(_ item: CareItem, running: Set<String> = [], installed: Set<String> = []) -> Bool {
            CleanupRules.isStale(item, running: running, isInstalled: installed.contains)
        }
        let cache = CareItem(url: dir, owner: "com.foo.App"), open = CareItem(url: dir, owner: "com.foo.App", wasInUse: true)
        let orphan = CareItem(url: dir, owner: "com.foo.App", orphan: true)
        #expect(!stale(cache, installed: ["com.foo.App"]))
        #expect(stale(cache, running: ["com.foo.App"]))
        #expect(!stale(open, running: ["com.foo.App"]))   // known when it was confirmed
        #expect(stale(orphan, installed: ["com.foo.App"]))
        #expect(!stale(orphan))
    }

    @Test func linkedLibraryFoldersAreNotListed() throws {
        try file("Documents/com.my.Project/thesis", Data(count: 5000))
        try fm.createDirectory(at: dir.appending(path: "Library"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dir.appending(path: "Library/Caches"), withDestinationURL: dir.appending(path: "Documents"))
        #expect(try scan(installed: ["com.my.Project"]).isEmpty)
    }

    @Test func partlyUnreadableFoldersHaveNoSizeAndStartUnchecked() throws {
        try file("Library/Caches/com.foo.App/readable", Data(count: 5000))
        try file("Library/Caches/com.foo.App/locked/x", Data(count: 500_000))
        let locked = dir.appending(path: "Library/Caches/com.foo.App/locked")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(CareFiles.diskSize(locked.deletingLastPathComponent()) == nil)
        let item = try #require(try scan(installed: ["com.foo.App"]).first)
        #expect(item.size == nil && !item.checked)
    }

    // MARK: Cleaning mode (no tap, no window)

    @Test func lockProblemNamesTheCause() {
        #expect(CleaningMode.lockProblem(accessibility: true, tapEnabled: true, secureInput: false) == nil)
        #expect(CleaningMode.lockProblem(accessibility: false, tapEnabled: false, secureInput: false)?.contains("Accessibility") == true)
        #expect(CleaningMode.lockProblem(accessibility: true, tapEnabled: false, secureInput: false) != nil)
        #expect(CleaningMode.lockProblem(accessibility: true, tapEnabled: true, secureInput: true)?.contains("secure") == true)
    }

    // MARK: Shelf

    private func shelf(_ defaults: UserDefaults, trash: ((URL) throws -> Void)? = nil) -> ShelfStore {
        ShelfStore(model: IslandModel(), preferences: Preferences(defaults: defaults), defaults: defaults,
                   receivedRoot: dir.appendingPathComponent("Received", isDirectory: true), trash: trash ?? fakeTrash(in: dir))
    }

    @Test func removingAReceivedFileLeavesWhatElseIsInItsFolder() throws {
        let zip = try file("Received/U1/a.zip"), work = try file("Received/U1/unpacked.txt")
        let store = shelf(box.make())
        store.add([zip, work])
        store.remove(store.items[0])
        #expect(exists("Received/U1/unpacked.txt") && exists("FakeTrash/a.zip") && !exists("Received/U1/a.zip"))
        store.clear()
        #expect(exists("FakeTrash/unpacked.txt") && !exists("Received/U1"))
    }

    @Test func aFileTheTrashRefusesStaysOnTheShelf() throws {
        let store = shelf(box.make(), trash: { _ in throw CocoaError(.fileWriteNoPermission) })
        store.add([try file("Received/U1/a.zip")])
        store.clear()
        #expect(store.items.count == 1 && exists("Received/U1/a.zip"))
    }

    @Test func clearKeepsEntriesItCannotShow() throws {
        let store = shelf(box.make()), gone = try file("gone")
        store.add([gone, try file("here")])
        try fm.removeItem(at: gone)
        store.clear()
        #expect(store.items.map(\.name) == ["gone"])
    }

    // MARK: Clipboard

    /// One private pasteboard for the (serialized) suite, never the user's.
    private static let pasteboard = NSPasteboard.withUniqueName()
    private static func freshPasteboard() -> NSPasteboard {
        pasteboard.clearContents()
        return pasteboard
    }

    private func clipboard(_ pasteboard: NSPasteboard = FilesAuditTests.freshPasteboard(), preferences: Preferences? = nil) -> ClipboardStore {
        ClipboardStore(model: IslandModel(), preferences: preferences ?? clipboardOn(),
                       directory: dir.appending(path: "Clipboard"), pasteboard: pasteboard, trash: fakeTrash(in: dir))
    }

    /// Clipboard History starts off for new installs; these tests are about what it records once on.
    private func clipboardOn() -> Preferences {
        let p = Preferences(defaults: box.make())
        p.enabledFeatures.insert(.clipboard)
        return p
    }

    private func png(_ side: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func copyingBackGivesTheWholeText() throws {
        let pb = Self.freshPasteboard(), text = "    let a = 1\n" + String(repeating: "x", count: 50_000) + "\n"
        pb.clearContents()
        pb.setString(text, forType: .string)
        let store = clipboard(pb)
        let item = try #require(store.read(pb))
        #expect(item.text == text && ClipboardStore.preview(item) == "let a = 1")
        pb.clearContents()
        store.copy(item)
        #expect(pb.string(forType: .string) == text)
        pb.clearContents()
        pb.setString(String(repeating: "x", count: ClipboardStore.maxText + 1), forType: .string)
        #expect(store.read(pb) == nil)
    }

    @Test func copyingBackGivesTheOriginalImage() throws {
        let pb = Self.freshPasteboard(), data = try png(1200)
        pb.clearContents()
        pb.setData(data, forType: .png)
        let store = clipboard(pb)
        let item = try #require(store.read(pb))
        #expect(max(store.image(for: item)?.representations.first?.pixelsWide ?? 0, 0) == 512)   // rows get the thumbnail
        pb.clearContents()
        store.copy(item)
        #expect(pb.data(forType: .png) == data)
        store.remove(item)
        #expect(try fm.contentsOfDirectory(atPath: dir.appending(path: "Clipboard/images").path).isEmpty)
    }

    @Test func aLargeTIFFIsKeptAsPNG() async throws {
        let rep = try #require(NSBitmapImageRep(data: try png(2000)))
        let tiff = try #require(rep.tiffRepresentation)
        #expect(tiff.count > ClipboardStore.maxImage)
        let pb = Self.freshPasteboard(), store = clipboard(pb)
        pb.clearContents()
        pb.setData(tiff, forType: .tiff)
        store.poll()
        store.poll()
        for _ in 0..<100 where store.items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let item = try #require(store.items.first)
        #expect(item.originalType == NSPasteboard.PasteboardType.png.rawValue)
        store.copy(item)
        #expect(NSBitmapImageRep(data: try #require(pb.data(forType: .png)))?.pixelsWide == 2000)
    }

    @Test func olderStoredItemsStillLoad() throws {
        try file("Clipboard/clipboard.json", Data("""
        [{"id":"6F1B5F0E-3C39-4B5C-9C1E-1B7E5E0C0001","kind":"image","imageFile":"old.png","date":0,"isPinned":false}]
        """.utf8))
        try file("Clipboard/images/old.png", try png(64))
        let pb = Self.freshPasteboard(), store = clipboard(pb)
        #expect(store.items.count == 1)
        store.copy(store.items[0])
        #expect(pb.canReadObject(forClasses: [NSImage.self]))
    }

    @Test func aMissingFileLeavesThePasteboardAlone() {
        let pb = Self.freshPasteboard()
        pb.clearContents()
        pb.setString("mine", forType: .string)
        clipboard(pb).copy(ClipItem(kind: .file, fileURLs: [dir.appending(path: "gone.txt")]))
        #expect(pb.string(forType: .string) == "mine")
    }

    @Test func aCopyIsReadOnlyOnceItHasSettled() {
        let pb = Self.freshPasteboard(), store = clipboard(pb)
        pb.clearContents()
        pb.setString("hunter2", forType: .string)
        store.poll()   // the app hasn't marked it concealed yet
        #expect(store.items.isEmpty)
        pb.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        store.poll()
        store.poll()
        #expect(store.items.isEmpty)
        pb.clearContents()
        store.poll()
        pb.setString("plain", forType: .string)   // data added after the first look
        store.poll()
        #expect(store.items.map(\.text) == ["plain"])
    }

    @Test func historyHasASizeBudgetThatSparesSmallItems() {
        let store = clipboard()
        store.add(ClipItem(kind: .text, text: "oldest"))
        for i in 0..<25 { store.add(ClipItem(kind: .text, text: "\(i)" + String(repeating: "x", count: 900_000))) }
        #expect(store.items.reduce(0) { $0 + ($1.text?.utf8.count ?? 0) } <= ClipboardStore.maxTotalText)
        #expect(store.items.contains { $0.text == "oldest" })
        #expect(store.items.first?.text?.hasPrefix("24") == true)
    }

    @Test func unreadableHistoryIsKeptWithItsImages() throws {
        try file("Clipboard/clipboard.json", Data("[{".utf8))
        try file("Clipboard/images/p.png")
        let preferences = Preferences(defaults: box.make())
        preferences.setEnabled(.clipboard, false)
        let store = clipboard(preferences: preferences)
        store.start()
        store.save()
        clipboard(preferences: preferences).start()   // and still on the launch after that
        #expect(exists("Clipboard/images/p.png"))
        store.clear()
        let names = try fm.contentsOfDirectory(atPath: dir.appending(path: "Clipboard").path)
        #expect(!names.contains { $0.contains("corrupt") })
        #expect(try fm.contentsOfDirectory(atPath: dir.appending(path: "FakeTrash").path).count == 1)
    }

    @Test func clearedTextLeavesTheDiskAtOnce() throws {
        let store = clipboard()
        store.add(ClipItem(kind: .text, text: "secret"))
        store.save()
        store.clear()
        let json = dir.appending(path: "Clipboard/clipboard.json")
        #expect(try !String(contentsOf: json, encoding: .utf8).contains("secret"))
        let file = try fm.attributesOfItem(atPath: json.path)[.posixPermissions] as? Int
        let folder = try fm.attributesOfItem(atPath: json.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(file == 0o600 && folder == 0o700)
    }

    @Test func unreadableJSONIsMovedAside() throws {
        let url = dir.appending(path: "x.json")
        JSONFile.save(["precious"], to: url)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(JSONFile.load([String].self, from: url) == nil)
        JSONFile.save([String](), to: url)
        let aside = try #require(try fm.contentsOfDirectory(atPath: dir.path).first { $0.contains("corrupt") })
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dir.appending(path: aside).path)
        #expect(JSONFile.load([String].self, from: dir.appending(path: aside)) == ["precious"])
    }

    // MARK: Sharing (TLS over a UNIX socket, no network)

    private let key = "ABCDE-FGHJK-MNPQR-STVWX"

    /// Sends `file` through a real listener and connection. `outcome` is what the sender would show.
    private func transfer(_ file: URL, name: String? = nil, key: String? = nil,
                          transfers: ShareTransfers = ShareTransfers()) async throws -> (outcome: String, url: URL?) {
        let path = "/tmp/isola-test-\(UUID().uuidString.prefix(8)).sock", root = dir.appending(path: "Received")
        let parameters = ShareTransport.parameters(psk: try #require(ShareKey.psk(for: self.key)))
        parameters.requiredLocalEndpoint = .unix(path: path)
        parameters.includePeerToPeer = false
        let listener = try NWListener(using: parameters)
        defer { listener.cancel(); try? fm.removeItem(atPath: path) }
        let received = Received()
        listener.newConnectionHandler = { connection in
            Task {
                received.url = await ShareTransport.receive(connection, root: root, transfers: transfers)?.0
                received.done = true
            }
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: DispatchQueue(label: "test"))
        }
        var outcome = "sent"
        do {
            try await ShareTransport.send(file, name: name ?? file.lastPathComponent, to: .unix(path: path),
                                          psk: try #require(ShareKey.psk(for: key ?? self.key)), from: "Test")
        } catch { outcome = (error as? ShareError)?.reason ?? "Couldn't connect" }
        for _ in 0..<50 where !received.done { try await Task.sleep(for: .milliseconds(20)) }
        return (outcome, received.url)
    }

    @Test func aFileArrivesWhole() async throws {
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let result = try await transfer(try file("big.bin", data))
        #expect(result.outcome == "sent")
        let url = try #require(result.url)
        #expect(try Data(contentsOf: url) == data)
        #expect(try await transfer(try file("empty", Data())).outcome == "sent")
    }

    @Test func aMacWithAnotherKeyGetsNothing() async throws {
        let result = try await transfer(try file("a"), key: "ABCDE-FGHJK-MNPQR-STVWY")
        #expect(result.outcome == "Couldn't connect" && result.url == nil)
    }

    @Test func refusalsAndFailuresSayWhy() async throws {
        // An empty name is refused in the header, while megabytes are still being sent.
        let big = try file("big.bin", Data(count: 20_000_000))
        #expect(try await transfer(big, name: "").outcome == "Mac refused the file")
        #expect(try await transfer(dir.appending(path: "gone")).outcome == "Couldn't read the file")
        let huge = try file("huge.bin")
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(ShareWire.maxSize) + 1)   // sparse
        try handle.close()
        #expect(try await transfer(huge).outcome == "Files over 5 GB can't be sent")
    }

    @Test func turningSharingOffEndsTransfers() async throws {
        let transfers = ShareTransfers()
        transfers.cancelAll()
        let result = try await transfer(try file("a"), transfers: transfers)
        #expect(result.outcome != "sent" && result.url == nil)
        #expect((try? fm.contentsOfDirectory(atPath: dir.appending(path: "Received").path))?.isEmpty ?? true)
    }

    @Test func sharingNeedsTheShelf() {
        let preferences = Preferences(defaults: box.make())
        preferences.setEnabled(.notchShare, true)
        preferences.setEnabled(.shelf, true)
        #expect(NotchShare.activeKey(key, preferences: preferences) == key)
        preferences.setEnabled(.shelf, false)
        #expect(NotchShare.activeKey(key, preferences: preferences) == nil)
    }

    @Test func onlyMacsWithTheSameKeyArePeers() throws {
        let mine = try #require(ShareKey.fingerprint(of: key))
        func peer(_ txt: [String: String]) -> Bool {
            ShareTransport.peer(txt: NWTXTRecord(txt), name: "M", endpoint: .unix(path: "/x"), ownID: "me", fingerprint: mine) != nil
        }
        #expect(mine.count == 16 && mine == ShareKey.fingerprint(of: key.lowercased()))
        #expect(peer(["id": "other", "k": mine]))
        #expect(!peer(["id": "other"]))
        #expect(!peer(["id": "other", "k": ShareKey.fingerprint(of: "ABCDE-FGHJK-MNPQR-STVWY") ?? ""]))
        #expect(!peer(["id": "me", "k": mine]))
    }

    @Test func receivedNamesAreNeverHidden() {
        #expect(ShareWire.safeFileName(". .bashrc") == "bashrc")
        #expect(ShareWire.safeFileName(" ..") == "file")
        #expect(ShareWire.safeFileName("a" + String(repeating: "\u{301}", count: 400) + ".pdf") == "file.pdf")
    }
}
