import Testing
import CoreAudio
import Foundation
@testable import Isola

@MainActor
final class AppVolumeTests {
    private let box = DefaultsBox()

    /// Buffers of `channels` floats each (interleaved when one buffer has several), filled from `values`.
    private func list(_ layout: [Int], frames: Int, values: (Int, Int) -> Float = { _, _ in 0 }) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: layout.count)
        var channel = 0
        for (i, n) in layout.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: frames * n)
            for f in 0..<frames { for c in 0..<n { data[f * n + c] = values(channel + c, f) } }
            list[i] = AudioBuffer(mNumberChannels: UInt32(n), mDataByteSize: UInt32(frames * n * 4), mData: data)
            channel += n
        }
        return list
    }

    private func sample(_ list: UnsafeMutableAudioBufferListPointer, buffer: Int = 0, channel: Int, frame: Int) -> Float {
        let n = Int(list[buffer].mNumberChannels)
        return list[buffer].mData!.assumingMemoryBound(to: Float.self)[frame * n + channel]
    }

    @Test func playsTheTapAtTheGain() {
        let renderer = Renderer(gain: Gain(0.5))
        let input = list([2], frames: 4) { c, _ in c == 0 ? 1 : -1 }
        let output = list([2], frames: 4)
        renderer.render(input.unsafePointer, into: output.unsafeMutablePointer)
        #expect(sample(output, channel: 0, frame: 3) == 0.5 && sample(output, channel: 1, frame: 3) == -0.5)
        let heard = renderer.heardSignal.load(ordering: .relaxed)
        #expect(heard)
    }

    @Test func aSliderMoveFadesOverOneBuffer() {
        let gain = Gain(1)
        let renderer = Renderer(gain: gain)
        gain.set(0)
        let input = list([2], frames: 4) { _, _ in 1 }
        let output = list([2], frames: 4)
        renderer.render(input.unsafePointer, into: output.unsafeMutablePointer)
        #expect((0..<4).map { sample(output, channel: 0, frame: $0) } == [0.75, 0.5, 0.25, 0])
        renderer.render(input.unsafePointer, into: output.unsafeMutablePointer)   // then it stays there
        #expect(sample(output, channel: 0, frame: 0) == 0)
    }

    @Test func channelsMapOntoAnyOutput() {
        let renderer = Renderer(gain: Gain(1))
        // A tap with one buffer per channel, into one output with three channels: left, right, silence.
        let input = list([1, 1], frames: 2) { c, _ in c == 0 ? 0.25 : 0.75 }
        let output = list([3], frames: 2) { _, _ in 9 }
        renderer.render(input.unsafePointer, into: output.unsafeMutablePointer)
        #expect(sample(output, channel: 0, frame: 1) == 0.25 && sample(output, channel: 1, frame: 1) == 0.75)
        #expect(sample(output, channel: 2, frame: 1) == 0)
        // A mono output gets the left channel.
        let mono = list([1], frames: 2)
        renderer.render(input.unsafePointer, into: mono.unsafeMutablePointer)
        #expect(sample(mono, channel: 0, frame: 0) == 0.25)
    }

    @Test func silenceIsNotASignal() {
        let renderer = Renderer(gain: Gain(1))
        renderer.render(list([2], frames: 4).unsafePointer, into: list([2], frames: 4).unsafeMutablePointer)
        let heard = renderer.heardSignal.load(ordering: .relaxed)
        #expect(!heard)
    }

    @Test func levelsAndMute() {
        let p = Preferences(defaults: box.make())
        let volumes = AppVolumes(preferences: p)
        let app = pid_t(999_999)   // no such process, so nothing is tapped
        #expect(volumes.level(of: app) == 1)
        volumes.setLevel(0.4, for: app)
        #expect(volumes.level(of: app) == 0.4)
        volumes.toggleMute(app)
        #expect(volumes.isMuted(app))
        volumes.toggleMute(app)
        #expect(volumes.level(of: app) == 0.4)   // unmuting brings the old level back
        volumes.setLevel(1.5, for: app)
        #expect(volumes.levels[app] == nil)      // 100% means left alone
    }

    @Test func appVolumeIsAnOptInPanelWidget() {
        #expect(Feature.appVolume.hasWidget && !Feature.appVolume.livesInIsland && !Feature.appVolume.enabledByDefault)
        #expect(PanelTab(containing: .appVolume) == .sound && PanelTab.sound.title([.appVolume]) == "App Volume")
        #expect(SettingsPage.widgets.features.contains(.appVolume))
    }

    @Test func systemAudioRecordingStatusCanBeRead() {
        // macOS's privacy framework still has the functions the Permissions page reads the status with.
        #expect(Permissions.TCC.preflight != nil && Permissions.TCC.request != nil)
    }

    @Test func ownDevicesAreNeverOutputs() {
        #expect(!AudioDevices.outputDevices().contains { $0.uid.hasPrefix(AudioDevices.ownUIDPrefix) })
        #expect(AudioDevices.visualizerUID.hasPrefix(AudioDevices.ownUIDPrefix))
    }
}
