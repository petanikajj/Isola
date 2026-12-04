import Testing
import Foundation
@testable import Isola

/// Stands in for the Trash: moves the file into a folder of the test's own, so tests never fill the user's.
func fakeTrash(in dir: URL) -> (URL) throws -> Void {
    { url in
        let bin = dir.appendingPathComponent("FakeTrash")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
    }
}

@MainActor
struct ShelfTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let box = DefaultsBox()
    private let defaults: UserDefaults

    init() { defaults = box.make() }   // one suite per test, shared by every store it makes

    private func file(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private func store() -> ShelfStore {
        ShelfStore(model: IslandModel(), preferences: Preferences(defaults: defaults),
                   defaults: defaults, receivedRoot: dir.appendingPathComponent("Received"), trash: fakeTrash(in: dir))
    }

    @Test func addDedupes() throws {
        let a = try file("a.txt"), b = try file("b.txt")
        let s = store()
        s.add([a, b, a])
        s.add([a])
        #expect(s.items.map(\.name) == ["a.txt", "b.txt"])
    }

    @Test func persistsAcrossStores() throws {
        let a = try file("a.txt")
        store().add([a])
        #expect(store().items.map(\.name) == ["a.txt"])
    }

    @Test func hidesMissingFilesButKeepsEntries() throws {
        let a = try file("a.txt"), b = try file("b.txt")
        store().add([a, b])
        try FileManager.default.removeItem(at: a)
        let s = store()
        #expect(s.visibleItems.map(\.name) == ["b.txt"])
        try Data("x".utf8).write(to: a)   // drive remounted
        #expect(s.visibleItems.map(\.name) == ["a.txt", "b.txt"])
    }

    @Test func removingReceivedItemMovesItToTheTrash() throws {
        let folder = dir.appendingPathComponent("Received/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let received = folder.appendingPathComponent("r.txt")
        try Data("x".utf8).write(to: received)
        let other = try file("keep.txt")
        let s = store()
        s.add([received, other])
        s.remove(s.items[0])
        #expect(!FileManager.default.fileExists(atPath: folder.path))   // empty, so gone too
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("FakeTrash/r.txt").path))
        s.clear()
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func removeAndClear() throws {
        let a = try file("a.txt"), b = try file("b.txt")
        let s = store()
        s.add([a, b])
        s.remove(s.items[0])
        #expect(s.items.map(\.name) == ["b.txt"])
        s.clear()
        #expect(s.items.isEmpty)
        #expect(store().items.isEmpty)
    }
}
