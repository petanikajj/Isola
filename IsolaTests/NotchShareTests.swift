import Testing
import Foundation
@testable import Isola

struct NotchShareTests {
    @Test func generatedKeyIsFormattedAndValid() {
        let key = ShareKey.generate()
        #expect(key.count == 23)
        #expect(key.split(separator: "-").map(\.count) == [5, 5, 5, 5])
        #expect(ShareKey.normalize(key) == key)
        #expect(ShareKey.generate() != key)
    }

    @Test func normalizeAcceptsSloppyInput() {
        #expect(ShareKey.normalize("abcde fghjk mnpqr stvwx") == "ABCDE-FGHJK-MNPQR-STVWX")
        #expect(ShareKey.normalize("OIL00-11111-11111-11111") == "01100-11111-11111-11111")
    }

    @Test func normalizeRejectsBadInput() {
        #expect(ShareKey.normalize("") == nil)
        #expect(ShareKey.normalize("ABCDE-FGHJK-MNPQR-STVW") == nil)       // too short
        #expect(ShareKey.normalize("ABCDE-FGHJK-MNPQR-STVWXY") == nil)     // too long
        #expect(ShareKey.normalize("ABCDE-FGHJK-MNPQR-STVWU") == nil)      // U isn't in the alphabet
        #expect(ShareKey.normalize("ABCDE-FGHJK-MNPQR-STVW!") == nil)
    }

    @Test func pskIsDeterministicAndKeyed() {
        let a = ShareKey.psk(for: "ABCDE-FGHJK-MNPQR-STVWX")
        #expect(a?.count == 32)
        #expect(a == ShareKey.psk(for: "abcdefghjkmnpqrstvwx"))
        #expect(a != ShareKey.psk(for: "ABCDE-FGHJK-MNPQR-STVWY"))
        #expect(ShareKey.psk(for: "nope") == nil)
    }

    @Test func headerRoundTrip() throws {
        let header = ShareWire.Header(name: "résumé.pdf", size: 1234, from: "Alex's MacBook")
        let frame = ShareWire.encode(header)
        let length = try #require(ShareWire.headerLength(frame.prefix(4)))
        #expect(length == frame.count - 4)
        #expect(ShareWire.decodeHeader(frame.dropFirst(4)) == header)
    }

    @Test func headerRejectsGarbage() throws {
        #expect(ShareWire.headerLength(Data([0, 0, 0, 0])) == nil)
        #expect(ShareWire.headerLength(Data([0, 0x01, 0, 0])) == nil)      // > 16 KB
        #expect(ShareWire.headerLength(Data([0, 0])) == nil)
        #expect(ShareWire.decodeHeader(Data("nope".utf8)) == nil)
        func decode(_ h: ShareWire.Header) -> ShareWire.Header? { ShareWire.decodeHeader(ShareWire.encode(h).dropFirst(4)) }
        #expect(decode(.init(name: "a", size: ShareWire.maxSize + 1, from: "x")) == nil)
        #expect(decode(.init(name: "a", size: -1, from: "x")) == nil)
        #expect(decode(.init(name: "", size: 1, from: "x")) == nil)
        #expect(decode(.init(v: 2, name: "a", size: 1, from: "x")) == nil)
        #expect(decode(.init(name: "a", size: ShareWire.maxSize, from: "x")) != nil)
    }

    @Test func safeFileNames() {
        #expect(ShareWire.safeFileName("../../etc/passwd") == "passwd")
        #expect(ShareWire.safeFileName("a/b") == "b")
        #expect(ShareWire.safeFileName("..\\..\\evil.exe") == "evil.exe")
        #expect(ShareWire.safeFileName(".hidden") == "hidden")
        #expect(ShareWire.safeFileName("..") == "file")
        #expect(ShareWire.safeFileName("") == "file")
        #expect(ShareWire.safeFileName("a:b\u{0}c\n.txt") == "abc.txt")
        #expect(ShareWire.safeFileName("日本語 фото.png") == "日本語 фото.png")
        #expect(ShareWire.safeFileName(String(repeating: "x", count: 500)).utf8.count == 240)
    }

    @Test func longCJKNameIsCappedByBytesKeepingExtension() {
        let name = ShareWire.safeFileName(String(repeating: "日", count: 200) + ".pdf")
        #expect(name.utf8.count <= 240)
        #expect(name.hasSuffix(".pdf"))
        #expect(name.hasPrefix("日"))
    }
}
