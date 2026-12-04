@preconcurrency import AVFoundation
import Observation

@Observable final class CameraMirror {
    private(set) var isRunning = false
    /// nil = not asked yet, false = denied.
    private(set) var authorized: Bool?
    /// The last start found no usable camera (lid closed, none connected).
    private(set) var noCamera = false
    /// Started and not stopped since: the answer to the permission dialog can come after the widget is gone.
    @ObservationIgnored private var wanted = false
    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.isola.camera")

    init() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .denied, .restricted: authorized = false
        default: authorized = nil
        }
    }

    func start() {
        wanted = true
        if authorized == nil {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    self.authorized = granted
                    if granted, self.wanted { self.start() }
                }
            }
            return
        }
        guard authorized == true, !isRunning else { return }
        isRunning = true
        noCamera = false
        let session = session
        queue.async {
            if session.inputs.isEmpty {   // retried next start if there was no camera
                session.beginConfiguration()
                session.sessionPreset = .medium
                let device = AVCaptureDevice.default(for: .video)
                if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                    session.addInput(input)
                }
                session.commitConfiguration()
            }
            guard !session.inputs.isEmpty else {
                Task { @MainActor in
                    self.isRunning = false
                    self.noCamera = true
                }
                return
            }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        wanted = false
        guard isRunning else { return }
        isRunning = false
        let session = session
        queue.async { if session.isRunning { session.stopRunning() } }
    }
}
