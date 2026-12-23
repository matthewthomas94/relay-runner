import AVFoundation
import Foundation

public enum LipCaptureError: Error, Equatable {
    /// Camera access is not granted. Request it through the app's permission
    /// flow first; this session never prompts.
    case notAuthorized
    case noCamera
    case configurationFailed
}

/// Opens one camera for True Whisper and hands its BGRA frames to a delegate.
///
/// AVCaptureVideoDataOutput does not retain its sample-buffer delegate, so the
/// owner must keep it for as long as it wants frames (the spike's last bug fix).
final class CameraSession {
    static let deviceTypes: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]

    static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(deviceTypes: deviceTypes, mediaType: .video, position: .unspecified)
    }

    let captureSession = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.relayrunner.truewhisper.session")
    private let authorizationStatus: () -> AVAuthorizationStatus

    init(authorizationStatus: @escaping () -> AVAuthorizationStatus) {
        self.authorizationStatus = authorizationStatus
    }

    /// `deviceFilter` is a case-insensitive substring of the camera name, or
    /// nil for the default camera. A camera without `preset` gets `.high`.
    func start(deviceFilter: String?, preset: AVCaptureSession.Preset, unmirrored: Bool = false,
               delegate: AVCaptureVideoDataOutputSampleBufferDelegate, queue: DispatchQueue) throws {
        guard authorizationStatus() == .authorized else { throw LipCaptureError.notAuthorized }

        let device: AVCaptureDevice?
        if let filter = deviceFilter {
            device = Self.discovery().devices.first { $0.localizedName.localizedCaseInsensitiveContains(filter) }
        } else {
            device = AVCaptureDevice.default(for: .video) ?? Self.discovery().devices.first
        }
        guard let device else { throw LipCaptureError.noCamera }

        let session = captureSession
        try sessionQueue.sync {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(delegate, queue: queue)
            guard session.canAddInput(input), session.canAddOutput(output) else {
                throw LipCaptureError.configurationFailed
            }
            session.addInput(input)
            session.addOutput(output)
            session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
            if unmirrored, let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
        }
        // startRunning blocks until the camera is up; keep it off the caller's thread.
        sessionQueue.async { session.startRunning() }
    }

    /// Stops capture and removes the camera input so macOS releases the device.
    /// Safe to call repeatedly.
    func stop() {
        let session = captureSession
        sessionQueue.sync {
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            for output in session.outputs {
                (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
                session.removeOutput(output)
            }
            for input in session.inputs { session.removeInput(input) }
            session.commitConfiguration()
        }
    }
}
