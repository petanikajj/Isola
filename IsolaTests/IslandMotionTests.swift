import Testing
@testable import Isola

@MainActor
struct IslandMotionTests {
    private func hud(_ id: String) -> IslandActivity {
        IslandActivity(id: id, priority: 0, duration: nil, kind: .hud(symbol: "speaker.fill", value: 0.5, label: "x"))
    }
    private func message(_ id: String) -> IslandActivity {
        IslandActivity(id: id, priority: 0, duration: nil, kind: .message(symbol: "bell", title: "t", subtitle: nil))
    }

    @Test func newMessagePulsesEvenIfSameId() {
        #expect(IslandModel.shouldPulse(posted: message("m"), previousCurrentID: nil, state: .compact))
        #expect(IslandModel.shouldPulse(posted: message("m"), previousCurrentID: "m", state: .peek))
    }

    @Test func deviceCardDoesNotPulseButDevicePeekDoes() {
        func device(card: Bool) -> IslandActivity {
            IslandActivity(id: "hud.bluetooth", priority: 30, duration: nil,
                           kind: .device(DeviceEvent(name: "x", connected: true, symbol: "airpods", card: card)))
        }
        #expect(!IslandModel.shouldPulse(posted: device(card: true), previousCurrentID: nil, state: .compact))
        #expect(IslandModel.shouldPulse(posted: device(card: false), previousCurrentID: "hud.bluetooth", state: .peek))
    }

    @Test func repeatedVolumeHudDoesNotPulse() {
        #expect(!IslandModel.shouldPulse(posted: hud("volume"), previousCurrentID: "volume", state: .peek))
    }

    @Test func newHudIdPulses() {
        #expect(IslandModel.shouldPulse(posted: hud("brightness"), previousCurrentID: "volume", state: .peek))
        #expect(IslandModel.shouldPulse(posted: hud("volume"), previousCurrentID: nil, state: .compact))
    }

    @Test func nothingPulsesWhileExpanded() {
        #expect(!IslandModel.shouldPulse(posted: message("m"), previousCurrentID: nil, state: .expanded))
        #expect(!IslandModel.shouldPulse(posted: hud("v"), previousCurrentID: nil, state: .expanded))
    }

    @Test func modelRecordsPreviousCurrentID() {
        let m = IslandModel()
        m.post(hud("a"))
        #expect(m.previousCurrentID == nil)
        m.post(hud("a"))
        #expect(m.previousCurrentID == "a")
    }

    @Test func pulseScaleAboveOneForEveryPreset() {
        for preset in IslandAnimation.allCases { #expect(preset.pulseScale > 1) }
    }
}
