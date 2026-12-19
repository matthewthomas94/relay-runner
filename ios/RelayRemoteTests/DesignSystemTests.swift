import SwiftUI
import UIKit
import XCTest
@testable import RelayRemote

final class DesignSystemTests: XCTestCase {
    func testBaiJamjureeIsRegistered() {
        XCTAssertNotNil(UIFont(name: RelayTextStyle.Weight.regular.postScriptName, size: 16))
        XCTAssertNotNil(UIFont(name: RelayTextStyle.Weight.semiBold.postScriptName, size: 16))
        XCTAssertEqual(RelayTextStyle.hero.size, 28)
        XCTAssertEqual(RelayTextStyle.hero.lineHeight, 40)
    }

    /// RR-600: the dropdown menu drops below its pill, or opens above it when
    /// the pill is low; it lines up with the pill's nearer edge and stays on screen.
    func testDropdownMenuPlacement() {
        let screen = CGRect(x: 0, y: 0, width: 400, height: 800)
        let m = RelayDropdownMetrics.self

        // A pill on the right, near the top: below it, trailing edges aligned.
        let right = CGRect(x: 280, y: 100, width: 100, height: 44)
        let below = RelayDropdownPlacement(pill: right, bounds: screen, contentHeight: 150)
        XCTAssertFalse(below.above)
        XCTAssertEqual(below.frame, CGRect(x: 380 - m.minWidth, y: 144 + m.gap, width: m.minWidth, height: 150))
        XCTAssertEqual(below.unitAnchor(pill: right).y, 0)

        // A wide pill on the left: as wide as the pill, leading edges aligned.
        let left = CGRect(x: 16, y: 100, width: 260, height: 44)
        XCTAssertEqual(RelayDropdownPlacement(pill: left, bounds: screen, contentHeight: 150).frame.minX, 16)

        // Low on the screen: above the pill.
        let low = CGRect(x: 280, y: 700, width: 100, height: 44)
        let above = RelayDropdownPlacement(pill: low, bounds: screen, contentHeight: 150)
        XCTAssertTrue(above.above)
        XCTAssertEqual(above.frame.maxY, 700 - m.gap)
        XCTAssertEqual(above.unitAnchor(pill: low).y, 1)

        // A long list stops at the maximum height and scrolls.
        let long = RelayDropdownPlacement(pill: right, bounds: screen, contentHeight: 2_000)
        XCTAssertEqual(long.frame.height, m.maxHeight)

        // Never past the screen's edge.
        let edge = RelayDropdownPlacement(pill: CGRect(x: 390, y: 100, width: 10, height: 44), bounds: screen,
                                          contentHeight: 100)
        XCTAssertLessThanOrEqual(edge.frame.maxX, 400 - m.margin)
    }

    func testEveryLucideIconParses() {
        let viewBox = CGRect(x: 0, y: 0, width: 24, height: 24)
        for icon in LucideIcon.allCases {
            let stroke = icon.geometry.stroke
            XCTAssertFalse(stroke.isEmpty, icon.rawValue)
            XCTAssertTrue(viewBox.contains(stroke.boundingRect), "\(icon.rawValue) leaves the 24-unit box")
        }
    }

    /// Rune's tag, drawn for `ticket`, fills its dot beside a stroked copy.
    func testTheTicketIconFillsItsDot() {
        XCTAssertEqual(LucideIcon.ticket.geometry.fill.boundingRect, CGRect(x: 7, y: 7, width: 1, height: 1))
    }

    func testStatusGlyphRestingStates() {
        let off = StatusGlyphRenderer.restingDots(.off)
        XCTAssertEqual(off.count, 1)
        XCTAssertEqual(off[0].diameter, 3)
        XCTAssertEqual(off[0].color, StatusGlyphRenderer.grey)
        XCTAssertEqual(StatusGlyphRenderer.restingDots(.ready).count, 4)
        XCTAssertTrue(StatusGlyphRenderer.restingDots(.ready).allSatisfy { $0.color == StatusGlyphRenderer.white })
        XCTAssertTrue(StatusGlyphRenderer.restingDots(.listening).contains { $0.color == StatusGlyphRenderer.orange })
        XCTAssertTrue(StatusGlyphRenderer.restingDots(.playing).contains { $0.color == StatusGlyphRenderer.blue })
    }

    func testReadyHoldsStillAndWorkingSpins() {
        let ready0 = StatusGlyphRenderer.dots(state: .ready, from: nil, progress: 1, time: 0, reduceMotion: false)
        let ready1 = StatusGlyphRenderer.dots(state: .ready, from: nil, progress: 1, time: 0.3, reduceMotion: false)
        XCTAssertEqual(ready0, ready1)
        let working0 = StatusGlyphRenderer.dots(state: .working, from: nil, progress: 1, time: 0, reduceMotion: false)
        let working1 = StatusGlyphRenderer.dots(state: .working, from: nil, progress: 1, time: 0.3, reduceMotion: false)
        XCTAssertNotEqual(working0.map(\.center), working1.map(\.center))
        let still = StatusGlyphRenderer.dots(state: .working, from: nil, progress: 1, time: 0.3, reduceMotion: true)
        XCTAssertEqual(still.map(\.center), StatusGlyphRenderer.restingDots(.working).map(\.center))
    }

    func testGreyDotSplitsIntoFour() {
        let start = StatusGlyphRenderer.dots(state: .ready, from: .off, progress: 0, time: 0, reduceMotion: false)
        // At the start the four new dots sit on the grey dot, invisible, and the grey dot is whole.
        let visible = start.filter { $0.alpha > 0.01 }
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible[0].center, StatusGlyphRenderer.center)
        XCTAssertTrue(start.filter { $0.alpha < 0.01 }.allSatisfy { $0.center == StatusGlyphRenderer.center })
        let middle = StatusGlyphRenderer.dots(state: .ready, from: .off, progress: 0.5, time: 0, reduceMotion: false)
        XCTAssertEqual(middle.count, 5)
        let end = StatusGlyphRenderer.dots(state: .ready, from: .off, progress: 1, time: 0, reduceMotion: false)
        XCTAssertEqual(end, StatusGlyphRenderer.restingDots(.ready))
    }

    func testOrbPalettesAndCaps() {
        XCTAssertEqual(AgentOrbEngine.Look.of(.idle), .init(palette: DotMatrix.grey, cap: 0.86), "standing by")
        XCTAssertEqual(AgentOrbEngine.Look.of(.listening), .init(palette: DotMatrix.warm, cap: 0.96))
        XCTAssertEqual(AgentOrbEngine.Look.of(.playing), .init(palette: DotMatrix.blue, cap: 1.04))
        let halfway = AgentOrbEngine.Look.of(.idle).mixed(to: .of(.playing), 0.5)
        XCTAssertEqual(halfway.cap, 0.95, accuracy: 1e-9)
        XCTAssertEqual(halfway.palette[3], (DotMatrix.grey[3] + DotMatrix.blue[3]) / 2)
    }

    /// The orb is same-size dots on the 5 pt grid; brightness only picks a step.
    func testOrbDotsSitOnTheGrid() {
        let size = AgentOrb.size
        let dots = AgentOrbEngine.grid(cap: 1.04, motion: .of(.playing), phase: 0, size: size)
        XCTAssertFalse(dots.isEmpty)
        let pitch = DotMatrix.pitch
        let originX = (size.width - CGFloat(Int(size.width / pitch) - 1) * pitch) / 2
        let originY = (size.height - CGFloat(Int(size.height / pitch) - 1) * pitch) / 2
        for dot in dots {
            XCTAssertTrue((1...7).contains(dot.step))
            XCTAssertEqual(((dot.x - originX) / pitch).rounded(), (dot.x - originX) / pitch, accuracy: 1e-6)
            XCTAssertEqual(((dot.y - originY) / pitch).rounded(), (dot.y - originY) / pitch, accuracy: 1e-6)
        }
        XCTAssertTrue(dots.contains { $0.step == 7 }, "a hot white core while speaking")
        let header = AgentOrbEngine.grid(cap: 0.86, motion: .of(.idle), phase: 9.2, size: AgentOrb.headerSize)
        XCTAssertFalse(header.isEmpty)
        XCTAssertLessThanOrEqual(header.count, 132, "the header's 12 x 11 cells")
    }

    func testDotMatrixStepsAndDither() {
        XCTAssertEqual(DotMatrix.pitch, SkeletonMetrics.dotPitch, "the notch glyph's grid")
        XCTAssertEqual(DotMatrix.diameter, SkeletonMetrics.dotDiameter)
        XCTAssertEqual(DotMatrix.step(0.05, ix: 0, iy: 0), 0, "off below .1")
        XCTAssertEqual(DotMatrix.step(-1, ix: 3, iy: 3), 0)
        XCTAssertEqual(DotMatrix.step(1, ix: 0, iy: 0), 7)
        // Bayer 0 pulls the level down by .047, Bayer 15 pushes it up by .047.
        XCTAssertEqual(DotMatrix.step(0.55, ix: 0, iy: 0), 3)
        XCTAssertEqual(DotMatrix.step(0.55, ix: 0, iy: 3), 4)
        for palette in [DotMatrix.blue, DotMatrix.warm, DotMatrix.grey] {
            XCTAssertEqual(palette.count, 8)
            XCTAssertEqual(palette[0], .zero)
            XCTAssertEqual(palette[7], SIMD3(repeating: 1))
        }
        XCTAssertEqual(DotMatrix.blue[3], SIMD3(0x2B, 0x11, 0xE8) / 255)
        XCTAssertEqual(DotMatrix.warm[3], SIMD3(0xF4, 0x15, 0x09) / 255)
    }

    /// The board's integer hash and value noise, value for value (from its JS).
    func testHashAndNoiseMatchTheBoard() {
        XCTAssertEqual(DotMatrix.hash(1, 2, 3), 0.39583425992168486, accuracy: 1e-12)
        XCTAssertEqual(DotMatrix.hash(-7, 40000, 5), 0.03341764979995787, accuracy: 1e-12)
        XCTAssertEqual(DotMatrix.hash(123456, -98765), 0.7660055821761489, accuracy: 1e-12)
        XCTAssertEqual(DotMatrix.noise(3.7, 1), 0.8798997646570206, accuracy: 1e-12)
        XCTAssertEqual(DotMatrix.noise(12.34, 9, 0.5), 0.2812929101249537, accuracy: 1e-12)
    }

    /// The beam lights the bottom edge, brightest at the bottom centre,
    /// empty at the side edges and out of the rounded corners.
    func testVoiceBeamHugsTheBottomEdge() {
        let w = 370.0, h = 180.0
        let dots = VoiceBeamEngine.dots(width: w, height: h, cornerRadius: 20, rise: 1, voice: 1, phase: 0)
        XCTAssertFalse(dots.isEmpty)
        XCTAssertTrue(dots.allSatisfy { h - Double($0.y) < 48 }, "no higher than maxRise")
        XCTAssertTrue(dots.allSatisfy { (1...7).contains($0.step) })
        let bottom = dots.map(\.y).max()!
        let centre = dots.filter { $0.y == bottom }.min { abs(Double($0.x) - w / 2) < abs(Double($1.x) - w / 2) }!
        XCTAssertEqual(centre.step, 7, "a white core at the bottom centre")
        // On the 5 pt grid the bottom row sits 2.5 pt from the edge, so its
        // white runs wider than on the old 8 pt grid (0.385 w, was 0.25 w).
        XCTAssertTrue(dots.filter { $0.step == 7 }.allSatisfy { abs(Double($0.x) - w / 2) < w * 0.4 },
                      "brightest around the centre")
        XCTAssertFalse(dots.contains { Double($0.x) < 8 && h - Double($0.y) < 8 }, "the corner stays dark")
        let square = VoiceBeamEngine.dots(width: w, height: h, cornerRadius: 0, rise: 1, voice: 1, phase: 0)
        XCTAssertFalse(square.contains { Double($0.x) < 12 || Double($0.x) > w - 12 }, "empty at the side edges")
        let quiet = VoiceBeamEngine.dots(width: w, height: h, cornerRadius: 20, rise: 1, voice: 0.16, phase: 0)
        XCTAssertLessThan(quiet.count, dots.count, "swells with the voice")
        XCTAssertTrue(VoiceBeamEngine.dots(width: w, height: h, cornerRadius: 20, rise: 0, voice: 1, phase: 0)
            .isEmpty, "gone at no rise")
    }

    /// As on the Mac, the beam's top breaks up into scattered dots: bright
    /// dots always stay, faint ones never do, and in between some do.
    func testVoiceBeamHasAFrayedTop() {
        XCTAssertTrue(VoiceBeamEngine.keepsDot(0.5, ix: 3, iy: 4))
        XCTAssertFalse(VoiceBeamEngine.keepsDot(0.05, ix: 3, iy: 4))
        let kept = (0..<400).filter { VoiceBeamEngine.keepsDot(0.25, ix: $0 % 20, iy: $0 / 20) }.count
        XCTAssertGreaterThan(kept, 20, "some dots in the fray stay")
        XCTAssertLessThan(kept, 380, "and some drop out")
    }

    /// The beam rises in and out over 0.6 s; listening is warm, playing blue,
    /// and a listening beam eases out before the playing one comes in.
    func testVoiceBeamRisesAndPicksItsPalette() {
        let engine = VoiceBeamEngine()
        let size = CGSize(width: 370, height: 180)
        func frame(_ state: AppGlowState, _ now: Double) -> VoiceBeamEngine.Frame {
            engine.frame(state: state, micLevel: 0.6, size: size, cornerRadius: 20, now: now, reduceMotion: false)
        }
        XCTAssertTrue(frame(.listening, 0).dots.isEmpty, "starts from nothing")
        var now = 0.0
        for _ in 0..<9 { now += 1.0 / 30; _ = frame(.listening, now) }
        XCTAssertEqual(engine.listening, 0.5, accuracy: 1e-9, "linear: halfway at 0.3 s")
        for _ in 0..<9 { now += 1.0 / 30; _ = frame(.listening, now) }
        XCTAssertEqual(engine.listening, 1, accuracy: 1e-9, "fully in at 0.6 s")
        XCTAssertEqual(frame(.listening, now).palette, DotMatrix.warm)
        now += 1.0 / 30
        XCTAssertEqual(frame(.playing, now).palette, DotMatrix.warm, "listening eases out first")
        while now < 1.4 { now += 1.0 / 30; _ = frame(.playing, now) }
        XCTAssertEqual(engine.listening, 0)
        let playing = frame(.playing, now)
        XCTAssertEqual(playing.palette, DotMatrix.blue)
        XCTAssertFalse(playing.dots.isEmpty)
        while now < 2.2 { now += 1.0 / 30; _ = frame(.none, now) }
        XCTAssertTrue(frame(.none, now).dots.isEmpty, "gone once eased out")
    }

    /// A reply that ends while the app is away (the canvas holds still) leaves
    /// no beam behind: the first frame after the gap draws it gone.
    func testVoiceBeamIsGoneAfterAHeldGap() {
        let engine = VoiceBeamEngine()
        let size = CGSize(width: 370, height: 180)
        var now = 0.0
        for _ in 0..<30 { now += 1.0 / 30; _ = engine.frame(state: .playing, micLevel: nil, size: size, cornerRadius: 0, now: now, reduceMotion: false) }
        XCTAssertEqual(engine.playing, 1, accuracy: 1e-9)
        now += 5
        let after = engine.frame(state: .none, micLevel: nil, size: size, cornerRadius: 0, now: now, reduceMotion: false)
        XCTAssertTrue(after.dots.isEmpty, "gone after the gap")
        XCTAssertEqual(engine.playing, 0)
    }

    /// While listening the beam follows the microphone, rising faster than
    /// it falls, and its ripple moves on.
    func testVoiceBeamFollowsTheMicrophone() {
        let engine = VoiceBeamEngine()
        let size = CGSize(width: 370, height: 180)
        var now = 0.0
        func frame(mic: Double) {
            now += 1.0 / 30
            _ = engine.frame(state: .listening, micLevel: mic, size: size, cornerRadius: 20, now: now,
                             reduceMotion: false)
        }
        frame(mic: 0)
        frame(mic: 1)
        let risen = engine.level
        XCTAssertEqual(risen, 1 - exp(-(1.0 / 30) / 0.05), accuracy: 1e-9, "mic attack")
        for _ in 0..<60 { frame(mic: 1) }
        let held = engine.level
        let phase = engine.phase
        frame(mic: 0)
        XCTAssertGreaterThan(risen, held - engine.level, "a syllable lands faster than it fades")
        XCTAssertGreaterThan(engine.phase, phase)
    }

    /// The synthetic voice stays within 0 to 0.85 and has gaps.
    func testSyntheticVoice() {
        let samples = stride(from: 0.0, to: 30, by: 0.05).map { VoiceBeamEngine.speech($0, seed: 9) }
        XCTAssertTrue(samples.allSatisfy { (0...0.85).contains($0) })
        XCTAssertTrue(samples.contains(0))
        XCTAssertTrue(samples.contains { $0 > 0.3 })
    }

    func testDotFieldStaysInItsCoverage() {
        let size = CGSize(width: 402, height: 874)
        for style in [DotFieldStyle.listening, .playback] {
            let dots = DotFieldCache.build(style: style, size: size)
            XCTAssertFalse(dots.isEmpty)
            let top = dots.map(\.y).min() ?? 0
            XCTAssertGreaterThanOrEqual(top, size.height * (1 - style.coverage) - DotFieldCache.spacing)
        }
        XCTAssertEqual(DotField.revealFactor(0, verticalT: 0), 0)
        XCTAssertEqual(DotField.revealFactor(1, verticalT: 1), 1)
        XCTAssertGreaterThan(DotField.revealFactor(0.4, verticalT: 0), DotField.revealFactor(0.4, verticalT: 0.6),
                             "the field rises from the bottom")
    }

    /// RR-560: the always-on drawings animate only on screen and unpaused,
    /// and still draw a frame while they hold still.
    @MainActor
    func testFrameCanvasAnimatesOnlyOnScreenAndUnpaused() throws {
        let view = FrameCanvasView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        var frames = 0
        view.drawFrame = { _, _, _ in frames += 1 }
        XCTAssertFalse(view.isAnimating, "off screen")

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        window.addSubview(view)
        XCTAssertTrue(view.isAnimating)

        view.paused = true
        XCTAssertFalse(view.isAnimating, "paused")
        view.setNeedsDisplay()
        view.layer.displayIfNeeded()
        XCTAssertEqual(frames, 1, "a paused canvas still draws the frame it holds")

        view.paused = false
        XCTAssertTrue(view.isAnimating)
        view.removeFromSuperview()
        XCTAssertFalse(view.isAnimating, "off screen again")
    }

    func testHeroCursorPulsesBetweenHalfAndFull() {
        let samples = stride(from: 0.0, to: 0.8, by: 0.01).map { HeroCursor.opacity(at: $0, reduceMotion: false) }
        XCTAssertEqual(samples.max() ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(samples.min() ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(HeroCursor.opacity(at: 0.1, reduceMotion: false),
                       HeroCursor.opacity(at: 0.9, reduceMotion: false), accuracy: 0.0001)
    }

    /// The hero's first line stays at y 300 however many lines follow it.
    @MainActor
    func testHeroFirstLineStaysPutAsTextGrows() throws {
        let tops = try (1...3).map { count -> Int in
            let lines = ["MMMMMMMM", "second line", "third line"].prefix(count).joined(separator: "\n")
            return try firstInkRow(of: OnboardingHeroLayout(hero: HeroText(lines)))
        }
        XCTAssertEqual(Set(tops).count, 1, "first-line tops \(tops)")
        XCTAssertTrue((300..<340).contains(tops[0]), "first-line top \(tops[0])")
    }

    /// Renders `view` in a 402 × 874 window and returns the first row, in
    /// points, with white ink in the left half of the screen. The hero's
    /// first line is centred, so its left half holds no cursor.
    @MainActor
    private func firstInkRow(of view: some View) throws -> Int {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            host.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        for row in 100..<600 {
            for column in 0..<(width / 2) where pixels[(row * width + column) * 4] > 128 {
                return row
            }
        }
        XCTFail("no hero ink found")
        return -1
    }
}

final class AppGlowStateTests: XCTestCase {
    func testStateToGlowMapping() {
        XCTAssertEqual(AppGlowState.resolve(listening: false, playing: false), .none)
        XCTAssertEqual(AppGlowState.resolve(listening: true, playing: false), .listening)
        XCTAssertEqual(AppGlowState.resolve(listening: false, playing: true), .playing)
        XCTAssertEqual(AppGlowState.resolve(listening: true, playing: true), .listening)
    }
}
