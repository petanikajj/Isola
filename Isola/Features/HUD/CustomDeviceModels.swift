import AppKit
import AVFoundation
import SceneKit
import SwiftUI

/// Optional media the user drops in per model: a 3D model or a turntable video shown on the connect card instead of
/// the symbol. Isola ships none; files stay in the user's own folder.
enum CustomDeviceModels {
    enum Media: Equatable { case model(URL), video(URL) }

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Isola/Models", isDirectory: true)
    }

    private static let extensions: [(String, (URL) -> Media)] = [
        ("usdz", Media.model), ("usdc", Media.model), ("scn", Media.model), ("mp4", Media.video), ("mov", Media.video),
    ]

    /// `<rawValue>.<ext>` in `folder`, models before videos. Guesses (.airpods, .beats) get nothing: they aren't one model.
    static func media(for model: HeadphoneModel, in folder: URL = folder) -> Media? {
        guard model != .airpods, model != .beats,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return nil }
        // Built from `folder` rather than the listing's URLs, which resolve symlinks (/var vs /private/var).
        let candidates = names.map { folder.appendingPathComponent($0) }.filter {
            $0.deletingPathExtension().lastPathComponent == model.rawValue
                && (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
        for (ext, make) in extensions {
            if let url = candidates.first(where: { $0.pathExtension.lowercased() == ext }) { return make(url) }
        }
        return nil
    }

    /// Opens the folder with a cheat sheet of the file names, since raw values aren't guessable.
    static func openFolder() {
        let folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lines = HeadphoneModel.allCases.filter { $0 != .airpods && $0 != .beats }
            .map { model in
                // Lightning and USB-C share a display name but need different files.
                let variant = switch model {
                case .airpodsPro2, .airpodsMax: " (Lightning)"
                case .airpodsPro2USBC, .airpodsMaxUSBC: " (USB-C)"
                default: ""
                }
                return "\(model.displayName)\(variant) → \(model.rawValue).usdz or \(model.rawValue).mp4"
            }
        let text = (lines + ["", "These files stay on this Mac; Isola only reads them to show your model's card."])
            .joined(separator: "\n") + "\n"
        try? text.write(to: folder.appendingPathComponent("File names.txt"), atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(folder)
    }
}

/// The symbol's entrance (scale, turn, blur, fade), shared with the video so both arrive the same way.
struct DeviceEntrance: ViewModifier {
    let animated: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(shown ? 1 : 0.5)
            .rotationEffect(.degrees(shown ? 0 : -12))
            .blur(radius: shown ? 0 : 6)
            .opacity(shown ? 1 : 0)
            .onAppear {
                // Reduce Motion: the island's own cross-fade brings it in.
                guard animated else { shown = true; return }
                withAnimation(.spring(duration: 0.6, bounce: 0.35)) { shown = true }
            }
    }
}

// MARK: 3D model

/// The user's model, normalized to a unit sphere: it spins in from behind, then swings gently.
struct DeviceModelView: NSViewRepresentable {
    let url: URL
    let animated: Bool
    /// Called on a later main-actor turn when the file can't be loaded or holds no geometry.
    let onFailure: () -> Void

    func makeNSView(context: Context) -> SCNView {
        let view = PassthroughSCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = true
        let url = url, animated = animated, onFailure = onFailure
        Task { [weak view] in
            // A photoreal USDZ takes hundreds of ms to parse: off the main thread so the island and card keep animating.
            let loaded = await Task.detached {
                // Reduce Motion: the file's own animations stay paused too, not just the spin.
                (try? SCNScene(url: url, options: [
                    .animationImportPolicy: animated ? SCNSceneSource.AnimationImportPolicy.playRepeatedly : .doNotPlay,
                ])).map(LoadedScene.init)
            }.value
            guard let view else { return }
            guard let loaded else { onFailure(); return }
            Self.install(loaded.scene, in: view, animated: animated, onFailure: onFailure)
        }
        return view
    }

    /// SCNScene isn't Sendable; it is only handed from the loader to the main actor and never shared.
    nonisolated private struct LoadedScene: @unchecked Sendable { let scene: SCNScene }

    private static func install(_ loaded: SCNScene, in view: SCNView, animated: Bool, onFailure: () -> Void) {
        let container = SCNNode()
        for child in loaded.rootNode.childNodes { container.addChildNode(child) }
        let radius = container.boundingSphere.radius
        // Loads but holds no geometry (empty scene, unresolved USD meshes): nothing to show, use the symbol.
        guard radius > 0 else { onFailure(); return }
        let s = Float(1 / radius)
        container.scale = SCNVector3(s, s, s)
        let box = container.boundingBox
        let center = SCNVector3((box.min.x + box.max.x) / 2, (box.min.y + box.max.y) / 2, (box.min.z + box.max.z) / 2)
        container.position = SCNVector3(-center.x * CGFloat(s), -center.y * CGFloat(s), -center.z * CGFloat(s))

        let spin = SCNNode()
        spin.addChildNode(container)
        let scene = SCNScene()
        scene.rootNode.addChildNode(spin)
        scene.lightingEnvironment.contents = Self.studioImage
        scene.lightingEnvironment.intensity = 2.4   // white plastic reads white, not grey, on black

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 28
        let half = CGSize(width: CGFloat(s) * (box.max.x - box.min.x) / 2, height: CGFloat(s) * (box.max.y - box.min.y) / 2)
        let aspect = view.bounds.height > 0 && view.bounds.width > 0 ? view.bounds.width / view.bounds.height : 32 / 22
        camera.position = SCNVector3(0, 0, cameraDistance(half: half, depth: CGFloat(s) * (box.max.z - box.min.z) / 2, aspect: aspect))
        scene.rootNode.addChildNode(camera)

        view.scene = scene
        view.pointOfView = camera
        view.rendersContinuously = animated
        view.isPlaying = animated
        if animated { Self.animate(spin) }
    }

    func updateNSView(_ nsView: SCNView, context: Context) {}

    private static func animate(_ node: SCNNode) {
        node.eulerAngles.y = -1.25 * .pi
        node.scale = SCNVector3(0.6, 0.6, 0.6)
        node.opacity = 0
        let spinIn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 1.3, usesShortestUnitArc: false)
        let grow = SCNAction.scale(to: 1, duration: 1.3)
        // A plain function, not a closure: SceneKit calls it off the main thread.
        spinIn.timingFunction = springEase
        grow.timingFunction = springEase
        let fade = SCNAction.fadeIn(duration: 0.5)

        func swing(to yaw: CGFloat, _ duration: TimeInterval) -> SCNAction {
            let a = SCNAction.rotateTo(x: 0, y: yaw, z: 0, duration: duration)
            a.timingMode = .easeInEaseOut
            return a
        }
        func bob(_ dy: CGFloat) -> SCNAction {
            let a = SCNAction.moveBy(x: 0, y: dy, z: 0, duration: 2)
            a.timingMode = .easeInEaseOut
            return a
        }
        let idle = SCNAction.group([
            .sequence([swing(to: 0.35, 1.6), .repeatForever(.sequence([swing(to: -0.35, 3.2), swing(to: 0.35, 3.2)]))]),
            .repeatForever(.sequence([bob(0.04), bob(-0.04)])),
        ])
        node.runAction(.sequence([.group([spinIn, grow, fade]), idle]))
    }

    /// Fills the view with the model's box (a pair is wide and flat, so its sphere would leave half of it empty).
    nonisolated static func cameraDistance(half: CGSize, depth: CGFloat, aspect: CGFloat) -> CGFloat {
        let t = tan(14 * CGFloat.pi / 180)   // half of the camera's 28° field of view
        return max(half.height / t, half.width / (t * aspect)) * 1.03 + depth
    }

    /// Damped spring from 0 to 1 that overshoots about 3% (ζ ≈ 0.745) and has settled by t = 1.
    nonisolated static func springEase(_ t: Float) -> Float {
        let zeta: Float = 0.745, omega: Float = 10
        let wd = omega * (1 - zeta * zeta).squareRoot()
        return 1 - exp(-zeta * omega * t) * (cos(wd * t) + zeta * omega / wd * sin(wd * t))
    }

    /// Small studio environment for PBR materials: bright top, dark floor, two softboxes.
    private static let studioImage: CGImage? = {
        let w = 256, h = 128
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [CGColor(gray: 0.9, alpha: 1), CGColor(gray: 0.35, alpha: 1),
                                                 CGColor(gray: 0.05, alpha: 1)] as CFArray,
                                        locations: [0, 0.5, 1])
        else { return nil }
        // CG's origin is bottom-left: the top of the image is y = h.
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: .zero, options: [])
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        for x in [48, 176] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: 76, width: 32, height: 28), cornerWidth: 4, cornerHeight: 4,
                               transform: nil))
        }
        ctx.fillPath()
        return ctx.makeImage()
    }()
}

private final class PassthroughSCNView: SCNView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: Video

/// The user's turntable video, muted and looping; paused on its first frame under Reduce Motion.
struct DeviceVideoView: NSViewRepresentable {
    let url: URL
    let animated: Bool
    /// Called on the main actor when the file can't be played (bad codec, truncated, not really a video).
    let onFailure: () -> Void

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let player = AVQueuePlayer()
        player.isMuted = true
        if animated {
            view.looper = AVPlayerLooper(player: player, templateItem: item)
            player.play()
        } else {
            player.insert(item, after: nil)
        }
        view.player = player
        view.playerLayer.player = player
        // The extension only names the file; ask AVFoundation whether it can actually play it.
        // A sound-only file plays too, but shows nothing.
        Task {
            let playable = (try? await asset.load(.isPlayable)) == true
            let picture = (try? await asset.loadTracks(withMediaType: .video))?.isEmpty == false
            if !playable || !picture { onFailure() }
        }
        return view
    }

    func updateNSView(_ nsView: PlayerView, context: Context) {}

    static func dismantleNSView(_ nsView: PlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.looper?.disableLooping()
        nsView.playerLayer.player = nil
        nsView.looper = nil
        nsView.player = nil
    }

    final class PlayerView: NSView {
        let playerLayer = AVPlayerLayer()
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = .clear
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unused") }

        override func layout() {
            super.layout()
            playerLayer.frame = bounds
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
