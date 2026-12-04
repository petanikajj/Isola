import AVFoundation
import SwiftUI

struct CameraMirrorWidget: View {
    @State private var camera = CameraMirror()

    var body: some View {
        ZStack {
            switch camera.authorized {
            case true where camera.isRunning:
                // Mirrored in SwiftUI: the preview layer's connection only exists once the session has
                // an input (async), so mirroring it there missed the first appearance.
                CameraPreview(session: camera.session)
                    .scaleEffect(x: -1, y: 1)
                    .onTapGesture { camera.stop() }
            case true:
                // Tap to start, so opening the menu bar panel never switches the camera light on by itself.
                Button { camera.start() } label: {
                    VStack(spacing: 5) {
                        Image(systemName: camera.noCamera ? "video.slash" : "video.fill").font(.system(size: 13))
                        Text(camera.noCamera ? "No camera. Tap to try again" : "Tap to mirror").font(.system(size: 10))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
            case false:
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.system(size: 13))
                    Text("Camera access denied").font(.system(size: 10))
                    Button("Open Settings") { Permissions.openPrivacyPane("Privacy_Camera") }
                        .buttonStyle(.plain).font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(.white.opacity(0.15)))
                }
                .foregroundStyle(.white.opacity(0.6))
            default:
                Button { camera.start() } label: {
                    Label("Allow Camera", systemImage: "video.fill").font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(.white.opacity(0.15)))
                }
                .buttonStyle(.plain).foregroundStyle(.white)
            }
        }
        .islandCard(width: IslandLayout.mediumCard)
        .onDisappear { camera.stop() }
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
