import Testing
import AppKit
@testable import Isola

@MainActor
struct MediaTests {
    private func line(_ json: String) -> Data { Data(json.utf8) }

    @Test func parsesFullLine() throws {
        let update = try #require(MediaService.parse(line: line("""
            {"title":"Song","artist":"Band","duration":200.5,"elapsed":12,"timestamp":1000,
             "rate":1,"playing":true,"bundleID":"com.spotify.client","artworkID":"abc","artwork":"AQID"}
            """)))
        let np = try #require(update.nowPlaying)
        #expect(np.title == "Song" && np.artist == "Band")
        #expect(np.duration == 200.5 && np.elapsed == 12 && np.rate == 1)
        #expect(np.timestamp == Date(timeIntervalSince1970: 1000))
        #expect(np.bundleID == "com.spotify.client" && np.artworkID == "abc")
        #expect(update.isPlaying)
        #expect(update.artwork == Data([1, 2, 3]))
    }

    @Test func parsesEmptyLine() throws {
        let update = try #require(MediaService.parse(line: line(#"{"playing":false,"empty":true}"#)))
        #expect(update.nowPlaying == nil)
        #expect(!update.isPlaying)
    }

    @Test func parsesLineWithoutArtwork() throws {
        let update = try #require(MediaService.parse(line: line(#"{"title":"T","playing":false,"rate":0,"artworkID":"x"}"#)))
        #expect(update.artwork == nil)
        #expect(update.nowPlaying?.artworkID == "x")
        #expect(update.nowPlaying?.artist == "")
    }

    @Test func rejectsGarbage() {
        #expect(MediaService.parse(line: line("not json")) == nil)
    }

    private func np(elapsed: Double, rate: Double, duration: Double?) -> MediaService.NowPlaying {
        .init(title: "", artist: "", duration: duration, elapsed: elapsed,
              timestamp: Date(timeIntervalSince1970: 100), rate: rate, bundleID: nil, artworkID: nil)
    }

    @Test func elapsedAdvancesWithRate() {
        let t = Date(timeIntervalSince1970: 110)
        #expect(MediaService.elapsed(np(elapsed: 5, rate: 1, duration: 100), at: t) == 15)
        #expect(MediaService.elapsed(np(elapsed: 5, rate: 0, duration: 100), at: t) == 5)
    }

    @Test func elapsedIsClamped() {
        #expect(MediaService.elapsed(np(elapsed: 95, rate: 1, duration: 100), at: Date(timeIntervalSince1970: 200)) == 100)
        #expect(MediaService.elapsed(np(elapsed: 5, rate: 1, duration: 100), at: Date(timeIntervalSince1970: 50)) == 0)
        #expect(MediaService.elapsed(np(elapsed: 5, rate: 1, duration: nil), at: Date(timeIntervalSince1970: 200)) == 105)
    }

    // MARK: Skipping

    @MainActor private func service() -> MediaService {
        MediaService(model: IslandModel(), preferences: Preferences(defaults: DefaultsBox().make()))
    }

    /// A solid square, so different songs have different bytes.
    private func picture(_ gray: CGFloat) -> Data {
        NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor(white: gray, alpha: 1).setFill(); $0.fill(); return true }
            .tiffRepresentation!
    }

    private func song(_ title: String, _ gray: CGFloat?, hasArt: Bool = true) -> MediaService.Update {
        .init(nowPlaying: .init(title: title, artist: "x", duration: 100, elapsed: 0, timestamp: .now, rate: 1, bundleID: nil,
                                artworkID: hasArt ? "1" : nil), isPlaying: true, artwork: gray.map(picture))
    }

    /// However a player sends it, the cover flows exactly once per song.
    @MainActor @Test func coverFlowsOncePerSong() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        #expect(m.coverID == 0 && m.trackID == 0)
        m.apply(song("a", nil))                     // only the position changed
        #expect(m.coverID == 0)
        m.apply(song("b", 0.2))                     // together
        #expect(m.coverID == 1 && m.trackID == 1)
        m.apply(song("c", nil))                     // title with the old cover: nothing moves yet...
        try await Task.sleep(for: .milliseconds(400))
        #expect(m.coverID == 1 && m.trackID == 2)
        m.apply(song("c", 0.3))                     // ...until its own is here
        #expect(m.coverID == 2)
        m.apply(song("c", 0.4))                     // a sharper version of it only fades in
        #expect(m.coverID == 2 && m.artworkSerial == 4)
        m.apply(song("d", nil))                     // same album: the cover stays where it is
        try await Task.sleep(for: .milliseconds(400))
        #expect(m.coverID == 2 && m.trackID == 3)
        m.apply(song("e", 0.4))                     // the same picture sent again
        #expect(m.coverID == 2)
    }

    @MainActor @Test func lateCoverNeverFlashesTheNote() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        m.apply(song("b", nil, hasArt: false))
        m.apply(song("b", nil, hasArt: false))
        #expect(m.artwork != nil && m.coverID == 0)
        try await Task.sleep(for: .milliseconds(200))
        m.apply(song("b", 0.2))
        #expect(m.coverID == 1)
        try await Task.sleep(for: .milliseconds(1100))
        #expect(m.coverID == 1 && m.artwork != nil)           // the wait was called off
        m.apply(song("c", nil, hasArt: false))                // really has no cover
        try await Task.sleep(for: .milliseconds(1250))
        #expect(m.artwork == nil && m.coverID == 2)
    }

    @MainActor @Test func coverBeforeItsTitleFlowsOnce() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        m.songChangedAt = .distantPast
        m.apply(song("a", 0.2))                               // long after the last song change: the next song's cover
        #expect(m.coverID == 1)
        m.apply(song("b", nil))
        m.apply(song("b", 0.3))                               // its sharper version
        #expect(m.coverID == 1 && m.trackID == 1)
    }

    @MainActor @Test func skipDirection() {
        let m = service()
        #expect(m.skipDirection == 1)
        m.previous()
        #expect(m.skipDirection == -1 && m.previousCount == 1 && m.nextCount == 0)
        m.next()
        #expect(m.skipDirection == 1 && m.nextCount == 1)
    }

    private func skipped(_ m: MediaService) async throws {
        m.next()
        #expect(m.coverGone && m.titleGone && m.pull == 0)    // at the click itself
        try await Task.sleep(for: .milliseconds(230))         // out
    }

    /// The song leaves at the click, whatever the player does next.
    @MainActor @Test func songLeavesAtTheClick() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        try await skipped(m)
        #expect(m.coverGone && m.titleGone)
        m.apply(song("b", nil))                               // title, still the old picture: wait for both...
        #expect(m.titleGone && m.coverGone)
        m.apply(song("b", 0.2))                               // ...and bring them in together
        #expect(!m.coverGone && !m.titleGone && m.coverID == 1 && m.trackID == 1)
        try await skipped(m)
        m.apply(song("b2", nil))
        try await Task.sleep(for: .milliseconds(450))
        #expect(!m.titleGone && m.coverGone)                  // a title doesn't wait for a slow cover for long
        m.apply(song("b2", 0.25))
        #expect(!m.coverGone && m.coverID == 2)
        try await skipped(m)
        m.apply(song("c", 0.3))                               // together
        #expect(!m.titleGone && !m.coverGone && m.coverID == 3)
        try await skipped(m)
        m.apply(song("c", 0.4))                               // picture first
        #expect(!m.coverGone && m.titleGone && m.coverID == 4)
        m.apply(song("d", nil))
        #expect(!m.titleGone && m.coverID == 4)
    }

    @MainActor @Test func sameAlbumDoesNotWaitForAPicture() async throws {
        let m = service()
        func track(_ title: String, _ gray: CGFloat?) -> MediaService.Update {
            var u = song(title, gray); u.nowPlaying?.album = "X"; return u
        }
        m.apply(track("a", 0.1))
        try await skipped(m)
        m.apply(track("b", nil))
        #expect(!m.coverGone && !m.titleGone && m.coverID == 1 && m.artwork != nil)
    }

    /// The last song, a deaf player, or "previous" starting the same song again: what left comes back.
    @MainActor @Test func unansweredSkipComesBack() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        try await skipped(m)
        #expect(m.coverGone)
        try await Task.sleep(for: .seconds(2.2))
        #expect(!m.coverGone && !m.titleGone)
        var playing = song("a", nil)
        playing.nowPlaying?.elapsed = 60
        m.apply(playing)
        try await skipped(m)
        m.apply(song("a", nil))                               // back at 0:00
        #expect(!m.coverGone && !m.titleGone)
        try await skipped(m)
        m.apply(.init(nowPlaying: nil, isPlaying: false, artwork: nil))
        #expect(!m.coverGone && !m.titleGone)
    }

    /// Position updates while waiting bring nothing back.
    @MainActor @Test func waitingIgnoresPositionUpdates() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        try await skipped(m)
        m.apply(song("a", nil))
        #expect(m.coverGone && m.titleGone)
    }

    /// An answer that comes while the old song is still leaving waits until it is out.
    @MainActor @Test func fastAnswerDoesNotCutTheOldSongOff() async throws {
        let m = service()
        m.apply(song("a", 0.1))
        m.pull = 12
        m.previous()
        #expect(m.skipDirection == -1 && m.pull == 0)
        m.apply(song("b", nil))
        m.apply(song("b", 0.2))
        #expect(m.nowPlaying?.title == "a" && m.coverGone)
        try await Task.sleep(for: .milliseconds(300))
        #expect(m.nowPlaying?.title == "b" && !m.coverGone && !m.titleGone && m.coverID == 1)
    }
}

@Test func helperLibraryCopyDropsTheDownloadMark() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "isola-unmark-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let lib = dir.appending(path: "lib.dylib")
    try Data("v1".utf8).write(to: lib)
    let mark = Data("0083;00000000;Safari;".utf8)
    _ = mark.withUnsafeBytes { setxattr(lib.path, "com.apple.quarantine", $0.baseAddress, mark.count, 0, 0) }

    let out = dir.appending(path: "out")
    let copy = MediaService.unmarkedCopy(of: lib, in: out)
    #expect(copy != lib && (try? Data(contentsOf: copy)) == Data("v1".utf8))
    #expect(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0) == -1)   // no mark on the copy

    try Data("v2".utf8).write(to: lib)   // an update replaces the bundled library
    #expect((try? Data(contentsOf: MediaService.unmarkedCopy(of: lib, in: out))) == Data("v2".utf8))
}
