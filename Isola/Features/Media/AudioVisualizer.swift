import Accelerate
import CoreAudio
import Observation
import OSLog

/// Five-band spectrum of the system output via a Core Audio process tap. `levels` stays empty
/// unless `preferences.realAudioVisualizer` is on and the tap works; the views animate on their own then.
@Observable final class AudioVisualizer {
    private static let log = Logger(subsystem: "app.isola", category: "visualizer")

    private(set) var levels: [Float] = []

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var tapID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var procID: AudioDeviceIOProcID?
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private let ioQueue = DispatchQueue(label: "app.isola.visualizer", qos: .userInteractive)

    init(preferences: Preferences) { self.preferences = preferences }

    /// Set when the tap could not be built or never delivered any signal (typically: System Audio
    /// Recording denied — the tap still "works" but hands us zeros). Cleared when the music stops or the setting changes.
    @ObservationIgnored private var failed = false
    @ObservationIgnored private var silentTicks = 0
    /// Any signal proves the permission is there; from then on silence is just a quiet track.
    @ObservationIgnored private var heardSignal = false
    /// Tests: stands in for the real tap.
    @ObservationIgnored var openTap: (() -> Bool)?

    var isRunning: Bool { publishTask != nil }

    func start() {
        guard !failed, preferences.realAudioVisualizer, publishTask == nil else { return }
        let analyzer = BandAnalyzer()
        guard openTap?() ?? setUpTap(analyzer: analyzer) else { markFailed(); return }
        silentTicks = 0
        // Known to work: the bars rest at the bottom and rise with the sound, rather than animating for a frame first.
        if heardSignal { levels = Array(repeating: 0, count: 5) }
        publishTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled else { return }   // stopped meanwhile: would fill `levels` again
                self?.publish(analyzer.bands())
            }
        }
    }

    func stop() {
        publishTask?.cancel()
        publishTask = nil
        tearDown()
        if !levels.isEmpty { levels = [] }
    }

    /// The tap is clocked by the output device it was built on, so rebuild it after the output changes.
    func restartIfRunning() {
        guard publishTask != nil else { return }
        stop()
        start()
    }

    private func markFailed() {
        stop()
        failed = true
    }

    /// Try the real tap again next time (the permission may have been granted meanwhile).
    func resetFailure() { failed = false }

    func publish(_ raw: [Float]) {
        // ~6 s of silence from the start while music plays => no permission; give up on the tap.
        let silent = raw.allSatisfy { $0 < 0.001 }
        if !silent { heardSignal = true }
        silentTicks = silent ? silentTicks + 1 : 0
        if silentTicks > 180, !heardSignal {
            Self.log.notice("visualizer: only silence from the tap; using animated bars")
            markFailed()
            return
        }
        guard heardSignal else { return }   // until then the bars stay animated
        let old = levels.count == raw.count ? levels : raw.map { _ in 0 }   // rise from rest, not jump
        // Fast attack, slow release.
        let next = zip(old, raw).map { $1 > $0 ? $0 + ($1 - $0) * 0.6 : $0 * 0.85 + $1 * 0.15 }
        // Skip invisible changes so SwiftUI isn't invalidated 30x a second for nothing.
        if zip(next, levels).contains(where: { abs($0 - $1) > 0.01 }) || levels.count != next.count { levels = next }
    }

    private func setUpTap(analyzer: BandAnalyzer) -> Bool {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Isola visualizer"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard check(AudioHardwareCreateProcessTap(description, &tapID), "create tap") else { return false }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 {
            analyzer.sampleRate = Float(format.mSampleRate)
        }

        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Isola visualizer",
            kAudioAggregateDeviceUIDKey: AudioDevices.visualizerUID + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        // Clock the aggregate from the current output device, as Apple's tap sample does.
        if let output = AudioDevices.defaultOutput(),
           let device = AudioDevices.outputDevices().first(where: { $0.id == output }) {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = device.uid
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: device.uid]]
        }
        guard check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "create aggregate"),
              check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue, Self.makeIOBlock(analyzer)), "create IOProc"),
              let procID,
              check(AudioDeviceStart(aggregateID, procID), "start") else { return false }
        return true
    }

    /// nonisolated: the block runs on the IO queue, not the main actor.
    private nonisolated static func makeIOBlock(_ analyzer: BandAnalyzer) -> AudioDeviceIOBlock {
        { _, input, _, _, _ in analyzer.process(input) }
    }

    private func tearDown() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private func check(_ status: OSStatus, _ what: String) -> Bool {
        if status != noErr { Self.log.error("visualizer: \(what) failed (\(status)); using animated bars") }
        return status == noErr
    }
}

/// Collects channel-0 samples, runs a 1024-point FFT and reduces it to five bands. `process` runs
/// on the IO queue only; `bands()` is safe from anywhere.
private nonisolated final class BandAnalyzer: @unchecked Sendable {
    private static let size = 1024
    private static let edges: [Float] = [40, 150, 400, 1200, 4000, 12000] // Hz

    var sampleRate: Float = 48000 // set before the IOProc starts
    private let setup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                                     count: BandAnalyzer.size, isHalfWindow: false)
    private var samples = [Float](repeating: 0, count: BandAnalyzer.size)
    private var filled = 0
    private let result = OSAllocatedUnfairLock(initialState: [Float](repeating: 0, count: 5))

    deinit { vDSP_destroy_fftsetup(setup) }

    func bands() -> [Float] { result.withLock { $0 } }

    func process(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let buffer = buffers.first, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = max(1, Int(buffer.mNumberChannels))
        let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
        for frame in 0..<frames {
            samples[filled] = data[frame * channels]
            filled += 1
            if filled == Self.size {
                analyze()
                filled = 0
            }
        }
    }

    private func analyze() {
        let n = Self.size
        var windowed = [Float](repeating: 0, count: n)
        vDSP.multiply(samples, window, result: &windowed)
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var magnitudes = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, 10, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }
        let binWidth = sampleRate / Float(n)
        let levels = (0..<5).map { band -> Float in
            let lo = max(1, Int(Self.edges[band] / binWidth))
            let hi = min(n / 2 - 1, max(lo, Int(Self.edges[band + 1] / binWidth)))
            let mean = vDSP.mean(magnitudes[lo...hi]) / Float(n) // zrip output is scaled by 2, window by ~0.5
            let db = 20 * log10(max(mean, 1e-6))
            return min(1, max(0, (db + 70) / 50)) // -70 dB -> 0, -20 dB -> 1
        }
        result.withLock { $0 = levels }
    }
}
