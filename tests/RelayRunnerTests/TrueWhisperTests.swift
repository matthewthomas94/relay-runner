import AVFoundation
import CoreGraphics
import XCTest
@testable import relay_runner
@testable import TrueWhisper

final class TrueWhisperFaceAnchorsTests: XCTestCase {
    private typealias Points = [CGPoint]
    // The outer corner is point 0 of each eye.
    private let imageLeftEye: Points = [(80, 100), (92, 94), (108, 94), (120, 100), (108, 106), (92, 106)].map(CGPoint.init)
    private let imageRightEye: Points = [(220, 100), (208, 94), (192, 94), (180, 100), (192, 106), (208, 106)].map(CGPoint.init)
    // Only points 2 to 6, the nostril line, count.
    private let nose: Points = [(150, 110), (120, 150), (130, 160), (140, 160), (150, 165), (160, 160), (170, 160), (180, 150)].map(CGPoint.init)
    // Corners are points 13 and 7. With the inner lips the 20 points average to (150, 199).
    private let outerLips: Points = [(120, 190), (130, 190), (140, 190), (150, 190), (160, 190), (170, 190), (180, 190),
                                     (190, 200), (180, 210), (165, 210), (150, 210), (135, 210), (120, 210), (110, 200)].map(CGPoint.init)
    // The middles are points 1 (upper) and 4 (lower).
    private let innerLips: Points = [(130, 198), (150, 196), (170, 198), (170, 202), (150, 204), (130, 202)].map(CGPoint.init)

    private func anchors(_ move: (CGPoint) -> CGPoint = { $0 }, mouthDrop: Double = FaceAnchors.mouthDrop) -> FaceAnchors? {
        FaceAnchors(imageLeftEye: imageLeftEye.map(move), imageRightEye: imageRightEye.map(move), nose: nose.map(move),
                    outerLips: outerLips.map(move), innerLips: innerLips.map(move), mouthDrop: mouthDrop)
    }

    private func assertEqual(_ a: CGPoint, _ b: CGPoint, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: 1e-9, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: 1e-9, line: line)
    }

    func testAnchorsAndMouthMeasures() throws {
        let a = try XCTUnwrap(anchors(mouthDrop: 0))
        assertEqual(a.rightEye, CGPoint(x: 100, y: 100))
        assertEqual(a.leftEye, CGPoint(x: 200, y: 100))
        assertEqual(a.noseBase, CGPoint(x: 150, y: 161))
        assertEqual(a.mouth, CGPoint(x: 150, y: 199))
        XCTAssertEqual(a.lipOpening, 8, accuracy: 1e-9)
        XCTAssertEqual(a.mouthWidth, 80, accuracy: 1e-9)
        XCTAssertEqual(a.eyeDistance, 140, accuracy: 1e-9)
    }

    func testMouthCorrectionPointsDownAnUprightFace() throws {
        let a = try XCTUnwrap(anchors())
        assertEqual(a.mouth, CGPoint(x: 150, y: 199 + 100 * FaceAnchors.mouthDrop))
        assertEqual(a.noseBase, CGPoint(x: 150, y: 161))
    }

    /// Turning, scaling and moving the face must move the corrected anchors with it.
    func testCorrectionFollowsTheFace() throws {
        let c = CGFloat(cos(0.4)), s = CGFloat(sin(0.4))
        let turn: (CGPoint) -> CGPoint = { p in
            let x = p.x * c - p.y * s, y = p.x * s + p.y * c
            return CGPoint(x: 300 + 0.5 * x, y: 40 + 0.5 * y)
        }
        let upright = try XCTUnwrap(anchors()), turned = try XCTUnwrap(anchors(turn))
        assertEqual(turned.rightEye, turn(upright.rightEye))
        assertEqual(turned.leftEye, turn(upright.leftEye))
        assertEqual(turned.noseBase, turn(upright.noseBase))
        assertEqual(turned.mouth, turn(upright.mouth))
        XCTAssertEqual(turned.lipOpening, upright.lipOpening / 2, accuracy: 1e-9)
        XCTAssertEqual(turned.mouthWidth, upright.mouthWidth / 2, accuracy: 1e-9)
        XCTAssertEqual(turned.eyeDistance, upright.eyeDistance / 2, accuracy: 1e-9)
    }

    func testMissingOrUnexpectedRegionsAndCoincidentEyesGiveNil() {
        XCTAssertNil(FaceAnchors(imageLeftEye: [], imageRightEye: imageRightEye, nose: nose,
                                 outerLips: outerLips, innerLips: innerLips))
        XCTAssertNil(FaceAnchors(imageLeftEye: imageLeftEye, imageRightEye: imageRightEye, nose: nose,
                                 outerLips: Array(outerLips.prefix(10)), innerLips: innerLips))
        XCTAssertNil(anchors { _ in .zero })
    }
}

final class TrueWhisperCameraPermissionTests: XCTestCase {
    func testCameraStatusMapping() {
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .authorized), .granted)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .denied), .denied)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .restricted), .restricted)
        XCTAssertEqual(PermissionsManager.cameraStatus(for: .notDetermined), .notDetermined)
    }

    func testCameraKindIsOptInOnly() {
        XCTAssertEqual(PermissionKind.camera.displayName, "Camera")
        XCTAssertFalse(PermissionKind.guidedSetupOrder.contains(.camera))
        XCTAssertFalse(PermissionKind.camera.opensSystemSettingsDuringSetup)
        XCTAssertTrue(PermissionKind.camera.settingsURL.hasSuffix("Privacy_Camera"))
    }
}
