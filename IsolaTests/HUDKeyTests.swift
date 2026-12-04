import Testing
import CoreGraphics
@testable import Isola

struct HUDKeyTests {
    @Test func decodesKeyCodeAndState() {
        let down = decodeMediaKeyData((2 << 16) | (0xA << 8))
        #expect(down.keyCode == 2 && down.isDown)
        let up = decodeMediaKeyData((21 << 16) | (0xB << 8))
        #expect(up.keyCode == 21 && !up.isDown)
        // Auto-repeat sets the low bit and is still a key-down.
        #expect(decodeMediaKeyData((0 << 16) | (0xA << 8) | 1).isDown)
        #expect(MediaKey(rawValue: 7) == .mute)
        #expect(MediaKey(rawValue: 5) == nil)
    }

    @Test func stepsSnapToTheGrid() {
        #expect(HUDLevel.step(0.5, up: true, fine: false) == 0.5625)
        #expect(HUDLevel.step(0.5, up: false, fine: false) == 0.4375)
        #expect(abs(HUDLevel.step(0.53, up: true, fine: false) - 0.5625) < 1e-6)
        #expect(abs(HUDLevel.step(0.53, up: false, fine: false) - 0.5) < 1e-6)
        #expect(HUDLevel.step(0.5, up: true, fine: true) == 0.515625)
    }

    @Test func stepsClamp() {
        #expect(HUDLevel.step(1, up: true, fine: false) == 1)
        #expect(HUDLevel.step(0, up: false, fine: false) == 0)
        #expect(HUDLevel.step(0.99, up: true, fine: false) == 1)
        #expect(HUDLevel.step(0.01, up: false, fine: false) == 0)
    }

    @Test func fineNeedsOptionAndShift() {
        #expect(HUDLevel.isFine([.maskAlternate, .maskShift]))
        #expect(!HUDLevel.isFine(.maskAlternate))
        #expect(!HUDLevel.isFine([.maskShift, .maskCommand]))
    }

    @Test func muteRules() {
        #expect(HUDLevel.volumeStep(value: 0.5, muted: true, key: .soundUp, fine: false).muted == false)
        #expect(HUDLevel.volumeStep(value: 0.5, muted: true, key: .soundDown, fine: false).muted == true)
        #expect(HUDLevel.volumeStep(value: 0.5, muted: false, key: .mute, fine: false) == (0.5, true))
        #expect(HUDLevel.volumeStep(value: 0.5, muted: true, key: .mute, fine: false) == (0.5, false))
    }

    @Test func volumeSymbols() {
        #expect(HUDLevel.volumeSymbol(value: 0.8, muted: true) == "speaker.slash.fill")
        #expect(HUDLevel.volumeSymbol(value: 0, muted: false) == "speaker.fill")
        #expect(HUDLevel.volumeSymbol(value: 0.2, muted: false) == "speaker.wave.1.fill")
        #expect(HUDLevel.volumeSymbol(value: 0.5, muted: false) == "speaker.wave.2.fill")
        #expect(HUDLevel.volumeSymbol(value: 1, muted: false) == "speaker.wave.3.fill")
    }
}
