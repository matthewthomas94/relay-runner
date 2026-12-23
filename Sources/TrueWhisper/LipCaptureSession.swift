import AVFoundation
import Foundation
import Vision

/// Receives one frame of lip geometry: seconds since the source started and
/// the 6 `LipGeometry` channels.
public typealias LipGeometryHandler = (_ t: Double, _ geometry: [Double]) -> Void

/// Anything that produces lip-geometry frames. `LipCaptureSession` reads the
/// camera; tests and the Caps Lock path can inject recorded frames instead.
///
/// Set `onFrame` before `start()`. Frames may arrive on any queue.
public protocol FrameSource: AnyObject {
    var onFrame: LipGeometryHandler? { get set }
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

/// Camera -> Apple Vision face landmarks -> `LipGeometry` frames.
///
/// The owner must keep this object for as long as it wants frames.
/// AVCaptureVideoDataOutput does not retain its sample-buffer delegate, so a
/// session that nobody holds stops delivering frames at once (the spike's
/// last bug fix). Releasing the session stops it and releases the camera.
public final class LipCaptureSession: FrameSource {
    public static func availableDeviceNames() -> [String] {
        CameraSession.discovery().devices.map(\.localizedName)
    }

    /// Case-insensitive substring of the camera name, or nil for the default camera.
    public let deviceFilter: String?
    public var onFrame: LipGeometryHandler?
    public private(set) var isRunning = false

    var captureSession: AVCaptureSession { camera.captureSession }
    private let camera: CameraSession
    /// Strongly held here because the video output holds it weakly.
    private var processor: LipFrameProcessor?

    public init(deviceFilter: String? = nil,
                authorizationStatus: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) }) {
        self.deviceFilter = deviceFilter
        camera = CameraSession(authorizationStatus: authorizationStatus)
    }

    deinit {
        stop()
    }

    public func start() throws {
        guard !isRunning else { return }
        let processor = LipFrameProcessor(onFrame: onFrame)
        try camera.start(deviceFilter: deviceFilter, preset: .vga640x480, delegate: processor, queue: processor.queue)
        self.processor = processor
        isRunning = true
    }

    /// Stops capture and releases the camera. Safe to call repeatedly.
    public func stop() {
        camera.stop()
        processor = nil
        isRunning = false
    }
}

/// Runs Vision on each camera frame on its own serial queue.
final class LipFrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "com.relayrunner.truewhisper.frames")
    private let request = VNDetectFaceLandmarksRequest()
    private let onFrame: LipGeometryHandler?
    private var start: CFTimeInterval?

    init(onFrame: LipGeometryHandler?) {
        self.onFrame = onFrame
        request.revision = VNDetectFaceLandmarksRequestRevision3
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        if start == nil { start = ts }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        do { try handler.perform([request]) } catch { return }
        guard let face = request.results?.first else { return }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        guard let g = LipGeometry.frame(from: face, imageSize: size) else { return }
        onFrame?(ts - (start ?? ts), g)
    }
}

/// Thread-safe frame buffer shared between the capture queue and a consumer.
public final class FrameBuffer {
    private let lock = NSLock()
    private var items: [(t: Double, g: [Double])] = []

    public init() {}

    public func push(_ t: Double, _ g: [Double]) { lock.lock(); items.append((t, g)); lock.unlock() }
    public func drain() -> [(t: Double, g: [Double])] { lock.lock(); defer { lock.unlock() }; let out = items; items = []; return out }
}
