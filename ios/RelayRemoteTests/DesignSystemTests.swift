import RelayAgentOrb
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

    /// RR-649: the Mac's palettes per state, from the shared orb.
    func testOrbPalettesFollowTheSharedStates() {
        XCTAssertEqual(AgentOrbEngine.palette(.grey), DotMatrix.grey)
        XCTAssertEqual(AgentOrbEngine.palette(.warm), DotMatrix.warm)
        XCTAssertEqual(AgentOrbEngine.palette(.blue), DotMatrix.blue)
        let engine = AgentOrbEngine(phase: 2.3)
        let size = AgentOrb.size
        XCTAssertEqual(engine.frame(cue: AgentOrbCue(state: .idle), level: 0, size: size, now: 0, reduceMotion: false)
            .palette, DotMatrix.grey, "standing by")
        _ = engine.frame(cue: AgentOrbCue(state: .listening), level: 0, size: size, now: 1, reduceMotion: false)
        let mid = engine.frame(cue: AgentOrbCue(state: .listening), level: 0, size: size, now: 1.15, reduceMotion: false)
        XCTAssertNotEqual(mid.palette, DotMatrix.warm, "the palette crossfades over 0.3 s, as on the Mac")
        let settled = engine.frame(cue: AgentOrbCue(state: .listening), level: 0, size: size, now: 1.4,
                                   reduceMotion: false)
        XCTAssertEqual(settled.palette, DotMatrix.warm)
    }

    /// The orb is same-size dots on the 5 pt grid; brightness only picks a step.
    func testOrbDotsSitOnTheGrid() {
        let size = AgentOrb.size
        let engine = AgentOrbEngine()
        var dots: [DotMatrix.Dot] = []
        for frame in 0...60 {
            dots = engine.frame(cue: AgentOrbCue(state: .responding), level: 0.6, size: size,
                                now: Double(frame) / 30, reduceMotion: false).dots
        }
        XCTAssertFalse(dots.isEmpty)
        let pitch = DotMatrix.pitch
        let grid = AgentOrbEngine.grid(size: size)
        for dot in dots {
            XCTAssertTrue((1...7).contains(dot.step))
            XCTAssertEqual(((dot.x - grid.originX) / pitch).rounded(), (dot.x - grid.originX) / pitch, accuracy: 1e-6)
            // Rows count up from the bottom, as on the Mac.
            let up = size.height - dot.y - grid.originY
            XCTAssertEqual((up / pitch).rounded(), up / pitch, accuracy: 1e-6)
        }
        XCTAssertTrue(dots.contains { $0.step == 7 }, "a white face while speaking")
        let header = AgentOrbEngine().frame(cue: AgentOrbCue(state: .idle), level: 0, size: AgentOrb.headerSize,
                                            now: 0, reduceMotion: false).dots
        XCTAssertFalse(header.isEmpty)
        XCTAssertLessThanOrEqual(header.count, 132, "the header's 12 x 11 cells")
    }

    /// RR-649: the phone draws what the Mac's renderer marches for the same
    /// frame: the shared body, no copy of its maths.
    func testOrbDrawsTheSharedBody() {
        let frame = AgentOrbFrame(pose: AgentOrbPose(yaw: 0.6, pitch: -0.2, focus: 0.5), motion: AgentOrbState.working.motion,
                                  phase: 4.2)
        var lit: [AgentOrbDot] = []
        let grid = AgentOrbEngine.grid(size: AgentOrb.size)
        AgentOrbBody.render(frame, grid: grid, into: &lit)
        let dots = AgentOrbEngine.dots(frame, size: AgentOrb.size)
        XCTAssertEqual(dots.map(\.step), lit.map(\.step))
        XCTAssertEqual(dots.first?.x, CGFloat(grid.originX + Double(lit[0].column) * grid.pitch))
        XCTAssertEqual(dots.first?.y, AgentOrb.size.height - CGFloat(grid.originY + Double(lit[0].row) * grid.pitch),
                       "rows count up the screen")
    }

    /// RR-649: the orb plays its cue's held and one-shot moments.
    func testOrbPlaysItsCuesMoments() {
        let engine = AgentOrbEngine(phase: 2.3)
        let size = AgentOrb.headerSize
        var cue = AgentOrbCue(state: .working)
        cue.post(.done)
        _ = engine.frame(cue: cue, level: 0, size: size, now: 0, reduceMotion: false)
        XCTAssertNil(engine.activeMoment, "a pulse from before the orb showed does not play")
        cue.hold = .command
        _ = engine.frame(cue: cue, level: 0, size: size, now: 0.1, reduceMotion: false)
        XCTAssertEqual(engine.activeMoment, .command)
        cue.hold = nil
        cue.post(.failed)
        _ = engine.frame(cue: cue, level: 0, size: size, now: 0.2, reduceMotion: false)
        XCTAssertEqual(engine.activeMoment, .failed)
        for step in 1...60 {
            _ = engine.frame(cue: cue, level: 0, size: size, now: 0.2 + Double(step) / 30, reduceMotion: false)
        }
        XCTAssertNil(engine.activeMoment, "both have eased out")
        XCTAssertEqual(engine.currentState, .working)
    }

    /// RR-649: Reduce Motion gives a still, front-facing orb that ignores gestures.
    func testOrbIsStillWithReduceMotion() {
        let engine = AgentOrbEngine(phase: 2.3)
        var cue = AgentOrbCue(state: .responding, hold: .dispatch)
        let first = engine.frame(cue: cue, level: 1, size: AgentOrb.size, now: 0, reduceMotion: true)
        cue.post(.shake)
        let later = engine.frame(cue: cue, level: 1, size: AgentOrb.size, now: 3.7, reduceMotion: true)
        XCTAssertEqual(first.dots, later.dots)
        XCTAssertEqual(later.palette, DotMatrix.blue)
        XCTAssertNil(engine.activeMoment)
        XCTAssertEqual(AgentOrbEngine.dots(AgentOrbFrame(pose: .rest, motion: AgentOrbState.responding.motion,
                                                         phase: 2.3), size: AgentOrb.size), later.dots)
    }

    /// RR-649: standing by with nothing playing it draws at the resting rate;
    /// anything that moves it, at most the Mac's 30 fps.
    func testOrbFrameRates() {
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .idle), voice: .none, busy: false), 15)
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .stopped), voice: .none, busy: false), 15)
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .idle), voice: .none, busy: true), 30)
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .idle, hold: .permission), voice: .none, busy: false), 30)
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .thinking), voice: .none, busy: false), 30)
        XCTAssertEqual(AgentOrb.fps(cue: AgentOrbCue(state: .listening), voice: .microphone, busy: false), 30)
        var cue = AgentOrbCue(state: .idle)
        cue.post(.dispatch)
        XCTAssertEqual(AgentOrbEngine.busyAfter(cue), AgentOrbMoment.dispatch.duration + AgentOrbMoment.easeOut)
    }

    /// RR-649: the time one orb frame takes to march and lay out its dots,
    /// for the Agents header and the gallery's orb. Reported, and held
    /// under a 30 fps frame even in an unoptimised Debug build.
    func testOrbFrameTime() {
        for (name, size) in [("header", AgentOrb.headerSize), ("gallery", AgentOrb.size)] {
            let engine = AgentOrbEngine(phase: 2.3)
            var cue = AgentOrbCue(state: .working, hold: .search)
            _ = engine.frame(cue: cue, level: 0, size: size, now: 0, reduceMotion: false)
            cue.post(.dispatch)
            let frames = 300
            let start = CFAbsoluteTimeGetCurrent()
            for frame in 1...frames {
                _ = engine.frame(cue: cue, level: 0.5, size: size, now: Double(frame) / 30, reduceMotion: false)
            }
            let milliseconds = (CFAbsoluteTimeGetCurrent() - start) / Double(frames) * 1000
            print("RR-649 orb frame time, \(name) \(Int(size.width))x\(Int(size.height)) pt: "
                  + String(format: "%.3f ms", milliseconds))
            XCTAssertLessThan(milliseconds, 1000.0 / 30, name)
        }
    }

    /// RR-649: the stills the Mac's `testWriteStillsWhenAsked` draws, on the
    /// phone, for comparing the two apps side by side. Set
    /// `TEST_RUNNER_RELAY_ORB_STILLS_PNG` to write them.
    func testWriteOrbStillsWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["RELAY_ORB_STILLS_PNG"] else {
            throw XCTSkip("set RELAY_ORB_STILLS_PNG to write the stills")
        }
        typealias Still = (label: String, state: AgentOrbState, moment: AgentOrbMoment?, hold: Bool, at: Double,
                           reduceMotion: Bool)
        let stills: [Still] = [
            ("stopped", .stopped, nil, false, 2, false), ("idle", .idle, nil, false, 2.2, false),
            ("listening", .listening, nil, false, 2, false), ("thinking", .thinking, nil, false, 2, false),
            ("working", .working, nil, false, 2, false), ("responding", .responding, nil, false, 2.4, false),
            ("heard", .listening, .heard, false, 0.3, false), ("question", .idle, .question, false, 1.2, false),
            ("permission", .working, .permission, true, 1.5, false), ("done", .idle, .done, false, 0.5, false),
            ("command", .working, .command, true, 1.2, false), ("read", .working, .read, true, 1.0, false),
            ("edit", .working, .edit, true, 1.0, false), ("search", .working, .search, true, 1.0, false),
            ("web", .working, .web, true, 1.6, false), ("fetch", .working, .fetch, true, 1.2, false),
            ("agent", .working, .agent, true, 1.4, false), ("compact", .working, .compact, false, 1.3, false),
            ("ticket", .working, .ticket, false, 0.6, false), ("dispatch", .working, .dispatch, false, 1.1, false),
            ("failed", .working, .failed, false, 0.35, false),
            ("reduce motion", .responding, .dispatch, false, 1.1, true),
        ]
        let tile = CGSize(width: 180, height: 180), label: CGFloat = 22, columns = 6
        let rows = (stills.count + columns - 1) / columns
        let sheet = CGSize(width: tile.width * CGFloat(columns), height: (tile.height + label) * CGFloat(rows))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: sheet, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: sheet))
            for (index, still) in stills.enumerated() {
                let engine = AgentOrbEngine(phase: 2.3)
                var cue = AgentOrbCue(state: still.state)
                var frame = engine.frame(cue: cue, level: 0.55, size: tile, now: 0, reduceMotion: still.reduceMotion)
                if let moment = still.moment {
                    if still.hold { cue.hold = moment } else { cue.post(moment) }
                }
                var time = 0.0
                while time < still.at {
                    time += 1.0 / 30
                    frame = engine.frame(cue: cue, level: 0.55, size: tile, now: time, reduceMotion: still.reduceMotion)
                }
                let x = CGFloat(index % columns) * tile.width
                let y = CGFloat(index / columns) * (tile.height + label)
                context.cgContext.saveGState()
                context.cgContext.translateBy(x: x, y: y)
                DotMatrix.draw(frame.dots, palette: frame.palette, in: context.cgContext)
                context.cgContext.restoreGState()
                (still.label as NSString).draw(at: CGPoint(x: x + 8, y: y + tile.height + 4), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor(white: 0.6, alpha: 1),
                ])
            }
        }
        try XCTUnwrap(image.pngData()).write(to: URL(fileURLWithPath: path))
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
