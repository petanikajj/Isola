import Testing
import Foundation
@testable import Isola

@MainActor
struct DownloadsTests {
    private typealias Rules = DownloadRules
    private let box = DefaultsBox()
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func item(_ done: Int64, _ total: Int64, name: String? = "a") -> Rules.Item {
        .init(name: name, completed: done, total: total)
    }

    @Test func nameDropsDownload() {
        #expect(Rules.name(of: URL(filePath: "/x/Firefox 161.0.dmg.download")) == "Firefox 161.0.dmg")
        #expect(Rules.name(of: URL(filePath: "/x/Firefox 161.0.dmg")) == "Firefox 161.0.dmg")
    }

    @Test func labels() {
        #expect(Rules.label([item(1, 2, name: "a.zip")]) == "Downloading a.zip")
        #expect(Rules.label([item(1, 2, name: nil)]) == "Downloading a file")
        #expect(Rules.label([item(1, 2), item(1, 2), item(1, 2)]) == "Downloading 3 files")
    }

    @Test func combinedFraction() {
        #expect(Rules.fraction([item(10, 100), item(90, 100)]) == 0.5)
        #expect(Rules.fraction([item(50, 100), item(5, 0)]) == 0.5)    // unknown size is left out
        #expect(Rules.fraction([item(5, 0), item(0, -1)]) == nil)
        #expect(Rules.fraction([]) == nil)
        #expect(Rules.fraction([item(0, 100)]) == 0)
        #expect(Rules.fraction([item(300, 100)]) == 1)
    }

    @Test func finishedDecision() {
        let done = URL(filePath: "/x/a.dmg"), part = URL(filePath: "/x/a.dmg.download")
        #expect(Rules.finishedFile(isFinished: true, url: done) == done)
        #expect(Rules.finishedFile(isFinished: true, url: part) == nil)
        #expect(Rules.finishedFile(isFinished: false, url: done) == nil)
        #expect(Rules.finishedFile(isFinished: true, url: nil) == nil)
    }

    @Test func onlyDownloadsCount() {
        #expect(Rules.isDownload(kind: "NSProgressFileOperationKindDownloading"))
        #expect(Rules.isDownload(kind: Progress.FileOperationKind.downloading.rawValue))
        #expect(!Rules.isDownload(kind: Progress.FileOperationKind.copying.rawValue))
        #expect(!Rules.isDownload(kind: nil))
    }

    @Test func throttle() {
        let a = Rules.Snapshot(fraction: 0.5, label: "x")
        #expect(!Rules.shouldUpdate(last: a, now: .init(fraction: 0.6, label: "x"), elapsed: 0.1))
        #expect(Rules.shouldUpdate(last: a, now: .init(fraction: 0.6, label: "x"), elapsed: 0.25))
        #expect(!Rules.shouldUpdate(last: a, now: .init(fraction: 0.502, label: "x"), elapsed: 1))
        #expect(Rules.shouldUpdate(last: a, now: .init(fraction: 0.51, label: "x"), elapsed: 1))
        #expect(Rules.shouldUpdate(last: a, now: .init(fraction: 0.5, label: "y"), elapsed: 1))
        #expect(!Rules.shouldUpdate(last: a, now: .init(fraction: 0.5, label: "y"), elapsed: 0.1))
        #expect(Rules.shouldUpdate(last: a, now: .init(fraction: nil, label: "x"), elapsed: 1))
        #expect(!Rules.shouldUpdate(last: .init(fraction: nil, label: "x"), now: .init(fraction: nil, label: "x"), elapsed: 1))
    }

    @Test func offByDefaultAndNotSwitchedOnForExistingUsers() {
        #expect(!Feature.downloads.enabledByDefault && !Feature.downloads.hasWidget)
        #expect(!Preferences(defaults: box.make()).isEnabled(.downloads))
        let d = box.make()
        d.set(["media", "shelf"], forKey: "isola.enabledFeatures")
        #expect(!Preferences(defaults: d).isEnabled(.downloads))
        d.set(Feature.allCases.map(\.rawValue).filter { $0 != "downloads" }, forKey: "isola.seenFeatures")
        #expect(!Preferences(defaults: d).isEnabled(.downloads))
    }

    @Test func shelfPreference() {
        let d = box.make()
        #expect(Preferences(defaults: d).downloadsToShelf)
        Preferences(defaults: d).downloadsToShelf = false
        #expect(!Preferences(defaults: d).downloadsToShelf)
    }

    private func finish(shelfOn: Bool, option: Bool) throws -> [ShelfStore.Item] {
        let defaults = box.make(), prefs = Preferences(defaults: defaults), model = IslandModel()
        prefs.setEnabled(.shelf, shelfOn)
        prefs.downloadsToShelf = option
        let shelf = ShelfStore(model: model, preferences: prefs, defaults: defaults,
                               receivedRoot: dir.appendingPathComponent("Received"), trash: fakeTrash(in: dir))
        let downloads = Downloads(model: model, preferences: prefs, shelf: shelf, folder: dir)
        downloads.finish(URL(filePath: "/x/a.dmg"))
        let done = try #require(model.activities.first { $0.id == "downloads.done" })
        #expect(done.priority == 20 && done.duration == 3 && done.mark == .check && done.appPath == "/x/a.dmg")
        #expect(done.kind == .message(symbol: "arrow.down.circle.fill", title: "Downloaded", subtitle: "a.dmg"))
        return shelf.items
    }

    @Test func finishedFileGoesOnTheShelfOnlyWhenBothAreOn() throws {
        #expect(try finish(shelfOn: true, option: true).map(\.name) == ["a.dmg"])
        #expect(try finish(shelfOn: true, option: false).isEmpty)
        #expect(try finish(shelfOn: false, option: true).isEmpty)
    }

    /// The Shelf only keeps a reference: removing a downloaded file there must never trash it.
    @Test func removingFromTheShelfLeavesAFileOutsideReceivedAlone() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("Downloaded.dmg")
        try Data("x".utf8).write(to: file)
        let defaults = box.make()
        var trashed: [URL] = []
        let shelf = ShelfStore(model: IslandModel(), preferences: Preferences(defaults: defaults), defaults: defaults,
                               receivedRoot: dir.appendingPathComponent("Received"), trash: { trashed.append($0) })
        shelf.add([file])
        shelf.remove(shelf.items[0])
        #expect(shelf.items.isEmpty)
        shelf.add([file])
        shelf.clear()
        #expect(shelf.items.isEmpty)
        #expect(trashed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    /// A real subscription needs another process to publish (a process doesn't hear its own progress), so osascript
    /// (JavaScript for Automation, on every Mac) plays Safari: publishes a download, then finishes it.
    @Test func realProgressFromAnotherProcess() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let folder = dir.resolvingSymlinksInPath()
        let defaults = box.make(), prefs = Preferences(defaults: defaults), model = IslandModel()
        prefs.setEnabled(.shelf, true)
        let shelf = ShelfStore(model: model, preferences: prefs, defaults: defaults,
                               receivedRoot: dir.appendingPathComponent("Received"), trash: fakeTrash(in: dir))
        let downloads = Downloads(model: model, preferences: prefs, shelf: shelf, ignoresSwitch: true, folder: folder)
        downloads.start()
        let script = """
        ObjC.import('Foundation');
        const part = '\(folder.path)/Fake 1.0.dmg.download', done = '\(folder.path)/Fake 1.0.dmg';
        const p = $.NSProgress.progressWithTotalUnitCount(1000);
        p.kind = 'NSProgressKindFile';
        p.setUserInfoObjectForKey('NSProgressFileOperationKindDownloading', 'NSProgressFileOperationKindKey');
        p.fileURL = $.NSURL.fileURLWithPath(part);   // macOS only hands the progress to a folder's subscribers once it has a file
        p.performSelector('publish');   // JXA doesn't expose publish() by name
        const wait = (s) => $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(s));
        for (let i = 1; i <= 20; i++) {
          p.completedUnitCount = i * 40;
          wait(0.1);
        }
        $.NSString.stringWithString('x').writeToFileAtomicallyEncodingError(done, true, $.NSUTF8StringEncoding, null);
        p.fileURL = $.NSURL.fileURLWithPath(done);
        p.completedUnitCount = 1000;
        p.performSelector('unpublish');
        wait(0.3);
        """
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/osascript")
        child.arguments = ["-l", "JavaScript", "-e", script]
        try child.run()
        defer { if child.isRunning { child.terminate() } }

        var sawProgress = false
        for _ in 0..<400 where shelf.items.isEmpty {
            sawProgress = sawProgress || model.activities.contains { $0.id == "downloads" }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(sawProgress)
        #expect(shelf.items.map(\.name) == ["Fake 1.0.dmg"])
        #expect(model.activities.contains { $0.id == "downloads.done" })
        #expect(!model.activities.contains { $0.id == "downloads" })
    }
}
