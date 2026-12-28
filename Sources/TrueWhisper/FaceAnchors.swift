import CoreGraphics
import Foundation
import Vision

/// What the sentence lip reader needs from one frame's face landmarks: the four
/// anchors its crops are aligned to and the mouth measures its phrase detector
/// uses. The model was trained on MediaPipe landmarks; spikes/lipread-runtime/ANCHORS.md
/// has the measurements behind using Vision's instead.
///
/// Everything is in image pixels with a top-left origin. `rightEye` is the
/// subject's right eye, which is on the left of an unmirrored image.
public struct FaceAnchors: Equatable {
    public var rightEye: CGPoint
    public var leftEye: CGPoint
    public var noseBase: CGPoint
    public var mouth: CGPoint
    /// Between the middles of the inner upper and inner lower lip.
    public var lipOpening: Double
    /// Between the mouth corners.
    public var mouthWidth: Double
    /// Between the outer eye corners.
    public var eyeDistance: Double

    /// How far MediaPipe's mouth anchor sits below Vision's, as a fraction of
    /// the distance between the eye anchors.
    static let mouthDrop = 0.017

    /// Returns nil when the observation lacks the regions we need or has
    /// another landmark constellation than the 76 points of request revision 3.
    public init?(face: VNFaceObservation, imageSize: CGSize) {
        guard let lm = face.landmarks else { return nil }
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            // Vision's image origin is bottom-left.
            (region?.pointsInImage(imageSize: imageSize) ?? []).map { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
        }
        // Vision names the eyes by their side of the image, not of the subject.
        self.init(imageLeftEye: points(lm.leftEye), imageRightEye: points(lm.rightEye), nose: points(lm.nose),
                  outerLips: points(lm.outerLips), innerLips: points(lm.innerLips))
    }

    /// The anchors for one frame of landmark points in Vision's order, already
    /// in top-left image coordinates.
    init?(imageLeftEye: [CGPoint], imageRightEye: [CGPoint], nose: [CGPoint],
          outerLips: [CGPoint], innerLips: [CGPoint], mouthDrop: Double = Self.mouthDrop) {
        guard imageLeftEye.count == 6, imageRightEye.count == 6, nose.count == 8,
              outerLips.count == 14, innerLips.count == 6 else { return nil }
        rightEye = Self.center(imageLeftEye)
        leftEye = Self.center(imageRightEye)
        // Points 2 to 6 run along the nostrils; the others are on the sides of the nose.
        noseBase = Self.center(Array(nose[2...6]))
        mouth = Self.center(outerLips + innerLips)
        lipOpening = Self.distance(innerLips[1], innerLips[4])
        mouthWidth = Self.distance(outerLips[13], outerLips[7])
        eyeDistance = Self.distance(imageLeftEye[0], imageRightEye[0])
        guard Self.distance(rightEye, leftEye) > 1e-6 else { return nil }
        // Down the face: the eye line turned by 90 degrees.
        mouth.x -= (leftEye.y - rightEye.y) * mouthDrop
        mouth.y += (leftEye.x - rightEye.x) * mouthDrop
    }

    private static func center(_ points: [CGPoint]) -> CGPoint {
        let n = CGFloat(points.count)
        return CGPoint(x: points.map(\.x).reduce(0, +) / n, y: points.map(\.y).reduce(0, +) / n)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }
}
