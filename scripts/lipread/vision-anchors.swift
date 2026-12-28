// Runs Apple Vision on every frame of a video, as LipCaptureSession does on camera frames,
// and writes `FaceAnchors` for each as a JSON array (null where no face is found).
// A measuring tool for RR-655, not part of the app. scripts/lipread/anchors.py builds it
// together with Sources/TrueWhisper/{LipGeometry,FaceAnchors}.swift and runs it:
//
//     vision-anchors <video> <out.json>
import AVFoundation
import Vision

@main
enum VisionAnchors {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3 else { fatalError("usage: vision-anchors <video> <out.json>") }
        let asset = AVURLAsset(url: URL(fileURLWithPath: args[1]))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: try await asset.loadTracks(withMediaType: .video)[0],
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()

        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        var frames: [Any] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            try VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up).perform([request])
            let size = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
            guard let face = request.results?.first, let a = FaceAnchors(face: face, imageSize: size) else {
                frames.append(NSNull())
                continue
            }
            frames.append([
                "anchors": [a.rightEye, a.leftEye, a.noseBase, a.mouth].map { [$0.x, $0.y] },
                "opening": a.lipOpening, "width": a.mouthWidth, "eyes": a.eyeDistance,
            ] as [String: Any])
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        try JSONSerialization.data(withJSONObject: ["mouthDrop": FaceAnchors.mouthDrop, "frames": frames])
            .write(to: URL(fileURLWithPath: args[2]))
    }
}
