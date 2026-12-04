import Foundation
import Testing
@testable import Isola

@MainActor
struct CustomDeviceModelsTests {
    private let dir: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("IsolaModels-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func touch(_ name: String) -> URL {
        let url = dir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        return url
    }

    private func media(_ model: HeadphoneModel = .airpodsPro2USBC) -> CustomDeviceModels.Media? {
        CustomDeviceModels.media(for: model, in: dir)
    }

    @Test func noneIsNil() {
        #expect(media() == nil)
    }

    @Test func videoFound() {
        let mp4 = touch("airpodsPro2USBC.mp4")
        #expect(media() == .video(mp4))
    }

    @Test func modelBeatsVideo() {
        let usdz = touch("airpodsPro2USBC.usdz")
        _ = touch("airpodsPro2USBC.mp4")
        #expect(media() == .model(usdz))
    }

    @Test func uppercaseExtension() {
        let mov = touch("airpodsPro2USBC.MOV")
        #expect(media() == .video(mov))
    }

    @Test func wrongNameIgnored() {
        _ = touch("airpodsPro2.usdz")
        #expect(media() == nil)
    }

    @Test func directoryIgnored() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("airpodsPro2USBC.usdz"),
                                                withIntermediateDirectories: true)
        #expect(media() == nil)
    }

    @Test func symlinkFollowed() throws {
        let real = touch("elsewhere.bin")
        let link = dir.appendingPathComponent("airpodsPro2USBC.usdz")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(media() == .model(link))
    }

    @Test func guessGetsNothing() {
        _ = touch("airpods.usdz")
        #expect(media(.airpods) == nil)
    }

    @Test func springEase() {
        let f = DeviceModelView.springEase
        #expect(f(0) == 0)
        #expect(abs(f(1) - 1) < 0.002)
        let peak = stride(from: Float(0), through: 1, by: 0.005).map(f).max()!
        #expect(peak > 1 && peak < 1.05)
    }

    /// Whatever its shape, the model's nearest face fits the view in both directions.
    @Test func cameraFitsTheWholeModel() {
        let t = tan(14 * CGFloat.pi / 180)
        for half in [CGSize(width: 1, height: 0.4), CGSize(width: 0.3, height: 1), CGSize(width: 0.7, height: 0.7)] {
            let room = DeviceModelView.cameraDistance(half: half, depth: 0.5, aspect: 1.45) - 0.5
            #expect(room * t >= half.height && room * t * 1.45 >= half.width)
        }
    }

}
