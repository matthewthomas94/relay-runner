import Accelerate
import AVFoundation
import Foundation
import Vision

/// One camera frame for the sentence lip reader (docs/specs/lipread-service-protocol.md).
public struct SentenceFrame {
    /// Seconds on a clock that keeps running between captures.
    public var time: Double
    public var width: Int
    public var height: Int
    /// `width * height` full-range luma bytes, row by row from the top, unmirrored.
    public var luma: Data
    /// Nil when the frame shows no usable face.
    public var anchors: FaceAnchors?

    public init(time: Double, width: Int, height: Int, luma: Data, anchors: FaceAnchors?) {
        self.time = time
        self.width = width
        self.height = height
        self.luma = luma
        self.anchors = anchors
    }
}

/// Anything that produces frames for the sentence lip reader.
/// `SentenceCaptureSession` reads the camera; tests inject recorded frames.
///
/// Set `onFrame` before `start()`. Frames may arrive on any queue.
public protocol SentenceFrameSource: AnyObject {
    var onFrame: ((SentenceFrame) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    func stop()
}

/// Camera -> Apple Vision face landmarks -> 1280x720 luma frames with their
/// anchors, also for frames without a face. Nothing is stored.
public final class SentenceCaptureSession: SentenceFrameSource {
    public var onFrame: ((SentenceFrame) -> Void)?
    public private(set) var isRunning = false

    let camera: CameraSession
    /// Strongly held here because the video output holds it weakly.
    private var processor: SentenceFrameProcessor?

    public init(authorizationStatus: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) }) {
        camera = CameraSession(authorizationStatus: authorizationStatus)
    }

    deinit {
        stop()
    }

    public func start() throws {
        guard !isRunning else { return }
        let processor = SentenceFrameProcessor(onFrame: onFrame)
        try camera.start(deviceFilter: nil, preset: .hd1280x720, unmirrored: true,
                         delegate: processor, queue: processor.queue)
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

final class SentenceFrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Frames closer together than this are skipped, so that a 60 fps camera gives 30.
    static let minimumInterval = 1.0 / 45

    let queue = DispatchQueue(label: "com.relayrunner.truewhisper.sentence-frames")
    private let request = VNDetectFaceLandmarksRequest()
    private let onFrame: ((SentenceFrame) -> Void)?
    private var lastTime = -Double.infinity

    init(onFrame: ((SentenceFrame) -> Void)?) {
        self.onFrame = onFrame
        // The 76 points `FaceAnchors` knows.
        request.revision = VNDetectFaceLandmarksRequestRevision3
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        process(pixelBuffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
    }

    func process(_ pixelBuffer: CVPixelBuffer, time: Double) {
        guard time - lastTime >= Self.minimumInterval, let luma = Self.luma(of: pixelBuffer) else { return }
        lastTime = time
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var anchors: FaceAnchors?
        do {
            try VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up).perform([request])
            anchors = request.results?.first.flatMap { FaceAnchors(face: $0, imageSize: size) }
        } catch {
            // A frame Vision fails on counts as one without a face.
        }
        onFrame?(SentenceFrame(time: time, width: Int(size.width), height: Int(size.height), luma: luma, anchors: anchors))
    }

    /// `0.299 R + 0.587 G + 0.114 B` of a BGRA buffer, without row padding.
    static func luma(of pixelBuffer: CVPixelBuffer) -> Data? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        var source = vImage_Buffer(data: CVPixelBufferGetBaseAddress(pixelBuffer), height: vImagePixelCount(height),
                                   width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(pixelBuffer))
        var luma = Data(count: width * height)
        let error = luma.withUnsafeMutableBytes { bytes in
            var target = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width)
            // The weights of B, G, R and A in 4096ths, and half a unit to round.
            let weights: [Int16] = [467, 2404, 1225, 0]
            return vImageMatrixMultiply_ARGB8888ToPlanar8(&source, &target, weights, 4096, nil, 2048, vImage_Flags(kvImageNoFlags))
        }
        return error == kvImageNoError ? luma : nil
    }
}
