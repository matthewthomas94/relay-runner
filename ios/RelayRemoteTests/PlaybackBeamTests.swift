import SwiftUI
import XCTest
@testable import RelayRemote

final class PlaybackBeamTests: XCTestCase {
    private func swells(time: Double) -> [Double] {
        PlaybackBeam.swells(at: time).map(Double.init)
    }

    /// The whole border glows: even where the swell ebbs each layer keeps
    /// some of its opacity, and nowhere is it dark.
    func testTheWholeBorderGlows() {
        for time in stride(from: 0.0, to: 12, by: 0.7) {
            let sampled = PlaybackBeam.swells(at: time)
            XCTAssertEqual(sampled.count, PlaybackBeam.samples)
            for swell in sampled {
                XCTAssert((0...1).contains(swell))
                XCTAssertGreaterThanOrEqual(PlaybackBeam.window(swell: Double(swell)), Double(PlaybackBeam.windowFloor))
            }
        }
    }

    /// It undulates: at any moment some stretches swell and others ebb, not
    /// one bright patch, and the pattern moves on over time.
    func testTheGlowUndulatesRoundTheBorder() {
        for time in stride(from: 0.0, to: 12, by: 0.9) {
            let now = swells(time: time)
            XCTAssertGreaterThan(now.max()! - now.min()!, 0.5, "uneven round the border at \(time)")
            XCTAssertGreaterThan(now.filter { $0 > 0.5 }.count, PlaybackBeam.samples / 6,
                                 "more than one small patch swells at \(time)")
        }
        XCTAssertGreaterThan(zip(swells(time: 0), swells(time: 1.3)).map { abs($0 - $1) }.max()!, 0.3)
    }

    /// The pattern is the same at the start and end of the border, so no seam shows.
    func testTheBorderClosesWithoutASeam() {
        for time in [0.0, 2.2, 7.9] {
            XCTAssertEqual(PlaybackBeam.swell(at: 0, time: time), PlaybackBeam.swell(at: 1, time: time), accuracy: 1e-9)
        }
    }

    /// Inactive draws nothing and runs no timeline; Reduce Motion holds the
    /// glow still; otherwise it moves.
    func testModes() {
        XCTAssertEqual(PlaybackBeam.mode(active: false, reduceMotion: false), .hidden)
        XCTAssertEqual(PlaybackBeam.mode(active: false, reduceMotion: true), .hidden)
        XCTAssertEqual(PlaybackBeam.mode(active: true, reduceMotion: true), .still)
        XCTAssertEqual(PlaybackBeam.mode(active: true, reduceMotion: false), .moving)
    }

    /// Border Beam's playback blobs are blue-violets; the inner glow's are
    /// its border's at 0.9 the size and 0.45 alpha.
    func testBorderBeamPalette() {
        for blob in PlaybackBeam.blobs {
            let floats = blob.floats()
            XCTAssertGreaterThan(floats[6], floats[4], "blue over red")
            XCTAssertGreaterThan(floats[6], floats[5], "blue over green")
        }
        XCTAssertEqual(PlaybackBeam.strokeBlobs.count, PlaybackBeam.blobs.count * 8)
        XCTAssertEqual(PlaybackBeam.innerBlobs[0], 63)
        XCTAssertEqual(PlaybackBeam.innerBlobs[7], 0.45)
    }

    /// Border Beam's 1 pt stroke, never past its own strength.
    func testStrokeAndStrength() {
        XCTAssertEqual(PlaybackBeam.borderWidth, 1)
        XCTAssertLessThanOrEqual(PlaybackBeam.strength, 1)
    }
}
