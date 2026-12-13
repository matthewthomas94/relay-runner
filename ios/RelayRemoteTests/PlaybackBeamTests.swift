import SwiftUI
import XCTest
@testable import RelayRemote

final class PlaybackBeamTests: XCTestCase {
    /// The head goes once round the border every lap and wraps back to the start.
    func testHeadWrapsOncePerLap() {
        let lap = PlaybackBeam.replyLap
        XCTAssertEqual(PlaybackBeam.head(at: 0, lap: lap), 0)
        XCTAssertEqual(PlaybackBeam.head(at: lap / 4, lap: lap), 0.25, accuracy: 1e-9)
        XCTAssertEqual(PlaybackBeam.head(at: lap * 0.999, lap: lap), 0.999, accuracy: 1e-9)
        XCTAssertEqual(PlaybackBeam.head(at: lap, lap: lap), 0, accuracy: 1e-9)
        XCTAssertEqual(PlaybackBeam.head(at: lap * 3.5, lap: lap), 0.5, accuracy: 1e-9)

        // Across one lap it only ever moves forward, and wraps exactly once.
        var wraps = 0
        var last = PlaybackBeam.head(at: 1_000, lap: lap)
        for frame in 1...Int(lap * PlaybackBeam.fps) {
            let now = PlaybackBeam.head(at: 1_000 + Double(frame) / PlaybackBeam.fps, lap: lap)
            XCTAssertTrue((0..<1).contains(now))
            if now < last { wraps += 1 }
            last = now
        }
        XCTAssertEqual(wraps, 1)
    }

    /// Play's, the reply's and the talk button's laps differ, so they never run in step.
    func testLapsDiffer() {
        XCTAssertEqual(Set([PlaybackBeam.playLap, PlaybackBeam.replyLap, PlaybackBeam.talkLap]).count, 3)
    }

    /// The light is one unbroken stretch of the tripled border, even across its start point.
    func testTrailNeverWraps() {
        for head in stride(from: 0.0, to: 1, by: 0.01) {
            let trim = PlaybackBeam.loopTrim(head: head, back: PlaybackBeam.tail, front: -PlaybackBeam.lead)
            XCTAssertGreaterThanOrEqual(trim.from, 0)
            XCTAssertLessThanOrEqual(trim.to, 1)
            XCTAssertEqual(Double(trim.to - trim.from) * 3, PlaybackBeam.tail + PlaybackBeam.lead, accuracy: 1e-9)
        }
    }

    /// Brightest at the head: it fades up just ahead of it and dies away down the tail.
    func testBrightnessPeaksAtTheHead() {
        XCTAssertEqual(PlaybackBeam.brightness(behind: 0, falloff: 2), 1)
        XCTAssertEqual(PlaybackBeam.brightness(behind: -PlaybackBeam.lead, falloff: 2), 0)
        XCTAssertEqual(PlaybackBeam.brightness(behind: PlaybackBeam.tail, falloff: 2), 0)
        XCTAssertLessThan(PlaybackBeam.brightness(behind: PlaybackBeam.tail / 2, falloff: 3),
                          PlaybackBeam.brightness(behind: PlaybackBeam.tail / 2, falloff: 1.6),
                          "the line is shorter than the glow")
    }

    /// Inactive draws nothing and runs no timeline; Reduce Motion holds a
    /// still glow; otherwise the light travels.
    func testModes() {
        XCTAssertEqual(PlaybackBeam.mode(active: false, reduceMotion: false), .hidden)
        XCTAssertEqual(PlaybackBeam.mode(active: false, reduceMotion: true), .hidden)
        XCTAssertEqual(PlaybackBeam.mode(active: true, reduceMotion: true), .still)
        XCTAssertEqual(PlaybackBeam.mode(active: true, reduceMotion: false), .travelling)
    }

    /// Playback is the app's purples, listening its oranges.
    func testPalettes() {
        XCTAssertEqual(PlaybackBeam.Palette.playback, .init(line: RelayColor.accent2, glow: RelayColor.playing))
        XCTAssertEqual(PlaybackBeam.Palette.listening, .init(line: RelayColor.brand, glow: RelayColor.listening))
        let environment = EnvironmentValues()
        for colour in [PlaybackBeam.Palette.playback.line, PlaybackBeam.Palette.playback.glow] {
            let rgb = colour.resolve(in: environment)
            XCTAssertGreaterThan(rgb.blue, rgb.red, "purple")
            XCTAssertGreaterThan(rgb.blue, rgb.green, "purple")
        }
        for colour in [PlaybackBeam.Palette.listening.line, PlaybackBeam.Palette.listening.glow] {
            let rgb = colour.resolve(in: environment)
            XCTAssertGreaterThan(rgb.red, rgb.green, "orange")
            XCTAssertGreaterThan(rgb.green, rgb.blue, "orange")
        }
    }

    /// The glow stays within about 10 pt of the edge, and the dock's buttons run at half strength.
    func testReachAndStrength() {
        XCTAssertLessThanOrEqual(PlaybackBeam.reach, 10)
        XCTAssertEqual(PlaybackBeam.buttonStrength, 0.5)
    }
}
