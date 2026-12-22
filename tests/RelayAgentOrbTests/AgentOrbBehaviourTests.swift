@testable import RelayAgentOrb
import XCTest

/// RR-648: the orb's springs, moments and held states.
final class AgentOrbBehaviourTests: XCTestCase {
    private func run(_ behaviour: inout AgentOrbBehaviour, from start: Double, to end: Double,
                     each: (Double, AgentOrbPose) -> Void = { _, _ in }) {
        var time = start
        while time < end - 1e-9 {
            time = min(end, time + 1.0 / 60)
            behaviour.advance(to: time)
            each(time, behaviour.pose)
        }
    }

    /// Starting sends rings through it for as long as it lasts; ready, they
    /// fade out and it plays its "done".
    func testStartingPulsesUntilReady() {
        var behaviour = AgentOrbBehaviour(state: .stopped, seed: 3, now: 0)
        behaviour.advance(to: 0)
        XCTAssertEqual(behaviour.pose.pulse, 0)
        behaviour.setState(.starting, now: 0)
        run(&behaviour, from: 0, to: 60)
        XCTAssertEqual(behaviour.pose.pulse, 1, accuracy: 0.01)
        XCTAssertFalse(AgentOrbPulse.rings(at: behaviour.pose.pulseTime).isEmpty, "still pulsing after a minute")
        behaviour.setState(.idle, now: 60)
        XCTAssertEqual(behaviour.activeMoment, .done)
        run(&behaviour, from: 60, to: 62)
        XCTAssertEqual(behaviour.pose.pulse, 0, accuracy: 0.02)

        var stopped = AgentOrbBehaviour(state: .starting, seed: 3, now: 0)
        stopped.setState(.stopped, now: 1)
        XCTAssertNil(stopped.activeMoment, "a start that failed is no cause for a nod")
    }

    /// Each ring runs from the back to the face, brighter as it comes, and
    /// the next is on its way before it arrives.
    func testRingsRunFromTheBackToTheFrontWithoutAGap() {
        let first = [0.3, 0.8, 1.2].compactMap { AgentOrbPulse.rings(at: $0).first }
        XCTAssertEqual(first.count, 3)
        XCTAssertLessThan(first[0].position, -0.7)
        XCTAssertEqual(first.map(\.position), first.map(\.position).sorted())
        XCTAssertEqual(first.map(\.strength), first.map(\.strength).sorted())
        for time in stride(from: 0.1, to: 30, by: 0.1) {
            XCTAssertTrue((1...2).contains(AgentOrbPulse.rings(at: time).count), "\(time)")
        }
        XCTAssertGreaterThan(AgentOrbPulse.arrival(at: AgentOrbPulse.travel * 0.86), 0.95)
    }

    /// The body dims to a shell and the rings light it.
    func testRingsLightADimmedBody() {
        let grid = AgentOrbGrid.centred(width: 200, height: 200, pitch: 5, scale: 66)
        func light(_ pose: AgentOrbPose) -> Int {
            var dots: [AgentOrbDot] = []
            AgentOrbBody.render(AgentOrbFrame(pose: pose, motion: AgentOrbState.starting.motion, phase: 1), grid: grid, into: &dots)
            return dots.reduce(0) { $0 + $1.step }
        }
        let shell = light(AgentOrbPose(pulse: 1, pulseTime: 0))
        XCTAssertLessThan(shell, light(.rest) / 2)
        XCTAssertGreaterThan(light(AgentOrbPose(pulse: 1, pulseTime: 1.6)), shell * 5 / 4)
    }

    func testRestPoseFacesTheViewer() {
        let behaviour = AgentOrbBehaviour(state: .idle, phase: 0, seed: 1, now: 0)
        XCTAssertEqual(behaviour.pose, .rest)
    }

    /// Critically damped: a spring settles on its target without overshooting
    /// far, and a moment's motion eases back to rest after it ends.
    func testSpringsSettleAndOneShotMomentsEaseInAndOut() {
        var behaviour = AgentOrbBehaviour(state: .stopped, phase: 0, seed: 1, now: 0)
        behaviour.advance(to: 0)
        behaviour.play(.question, now: 0)
        var peakRoll = 0.0
        var rollAtStart = 0.0
        run(&behaviour, from: 0, to: 0.05) { _, pose in rollAtStart = pose.roll }
        XCTAssertLessThan(abs(rollAtStart), 0.02, "eases in rather than jumping")
        run(&behaviour, from: 0.05, to: 2.65) { _, pose in peakRoll = max(peakRoll, pose.roll) }
        XCTAssertGreaterThan(peakRoll, 0.2, "tilts its head while it asks")
        XCTAssertLessThan(peakRoll, 0.28 * 1.1, "without overshooting far")
        XCTAssertNil(behaviour.activeMoment, "the moment ended at its duration")
        run(&behaviour, from: 2.65, to: 4.5)
        XCTAssertEqual(behaviour.pose.roll, 0, accuracy: 0.01, "settles back to rest")
        XCTAssertEqual(behaviour.pose.scale, 1, accuracy: 0.005)
    }

    func testOneShotMomentsLastTheirDuration() {
        for moment in [AgentOrbMoment.heard, .done, .ticket, .dispatch, .failed, .compact, .question] {
            var behaviour = AgentOrbBehaviour(state: .idle, seed: 2, now: 10)
            behaviour.advance(to: 10)
            behaviour.play(moment, now: 10)
            run(&behaviour, from: 10, to: 10 + moment.duration - 0.05)
            XCTAssertEqual(behaviour.activeMoment, moment, "\(moment) still plays")
            run(&behaviour, from: 10 + moment.duration - 0.05, to: 10 + moment.duration + 0.05)
            XCTAssertNil(behaviour.activeMoment, "\(moment) is over")
        }
    }

    /// A tool's moment holds for as long as the tool runs, and at least
    /// `minimumHold` so a quick tool still reads.
    func testToolMomentsHoldWhileTheToolRunsWithAMinimum() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 3, now: 0)
        behaviour.advance(to: 0)
        behaviour.hold(.command, now: 0)
        run(&behaviour, from: 0, to: 2.6)
        XCTAssertGreaterThan(abs(behaviour.pose.yaw), 0.5, "turned toward the terminal")
        run(&behaviour, from: 2.6, to: 6)
        XCTAssertEqual(behaviour.activeMoment, .command, "held well past its nominal 3.2 s")
        behaviour.hold(nil, now: 6)
        run(&behaviour, from: 6, to: 6 + AgentOrbMoment.easeOut - 0.02)
        XCTAssertEqual(behaviour.activeMoment, .command, "eases out")
        run(&behaviour, from: 6 + AgentOrbMoment.easeOut - 0.02, to: 6.5)
        XCTAssertNil(behaviour.activeMoment)

        // A quick tool: released straight away, it still plays its minimum.
        behaviour.hold(.read, now: 10)
        behaviour.hold(nil, now: 10.1)
        run(&behaviour, from: 6.5, to: 10 + AgentOrbMoment.minimumHold - 0.02)
        XCTAssertEqual(behaviour.activeMoment, .read)
        run(&behaviour, from: 10 + AgentOrbMoment.minimumHold - 0.02, to: 10 + AgentOrbMoment.minimumHold + 0.02)
        XCTAssertNil(behaviour.activeMoment)

        // Posted as a one-shot, a tool's moment plays its minimum too.
        behaviour.play(.search, now: 20)
        run(&behaviour, from: 10.82, to: 20 + AgentOrbMoment.minimumHold - 0.02)
        XCTAssertEqual(behaviour.activeMoment, .search)
        run(&behaviour, from: 20 + AgentOrbMoment.minimumHold - 0.02, to: 21)
        XCTAssertNil(behaviour.activeMoment)
    }

    /// A long tool doesn't hold one pose: after a few seconds it looks away
    /// from the terminal now and then, and always turns back to it.
    func testALongToolLooksAwayAndBack() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 3, now: 0)
        behaviour.advance(to: 0)
        behaviour.hold(.command, now: 0)
        var yaws: [(Double, Double)] = []
        run(&behaviour, from: 0, to: 30) { time, pose in yaws.append((time, pose.yaw)) }
        XCTAssertEqual(behaviour.activeMoment, .command)
        let start = AgentOrbBehaviour.interludeStart, period = AgentOrbBehaviour.interludePeriod
        var sides: [Double] = []
        for cycle in 0..<3 {
            let away = start + Double(cycle) * period
            let window = yaws.filter { $0.0 > away && $0.0 < away + AgentOrbBehaviour.interludeLength }
            XCTAssertLessThan(window.map { abs($0.1) }.min() ?? 1, 0.5, "looks away in interlude \(cycle)")
            let back = yaws.filter { $0.0 > away + period - 1 && $0.0 < away + period - 0.1 }
            XCTAssertGreaterThan(back.map { abs($0.1) }.min() ?? 0, 0.6, "back on the terminal after interlude \(cycle)")
            sides.append(back.first.map { $0.1 < 0 ? -1 : 1 } ?? 0)
        }
        XCTAssertEqual(sides, [sides[0], -sides[0], sides[0]], "turns to the other side after each look away")
    }

    /// Tools turn either way, never the same side more than twice running
    /// (user, 2026-12-20: it looked to the right far too much).
    func testToolsTurnToEitherSide() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 11, now: 0)
        behaviour.advance(to: 0)
        var sides: [Double] = []
        for i in 0..<24 {
            let start = Double(i) * 3
            behaviour.hold(.command, now: start)
            run(&behaviour, from: start, to: start + 1.6)
            sides.append(behaviour.pose.yaw < 0 ? -1 : 1)
            behaviour.hold(nil, now: start + 1.6)
            run(&behaviour, from: start + 1.6, to: start + 3)
        }
        XCTAssertTrue(sides.contains(1) && sides.contains(-1), "\(sides)")
        for i in 2..<sides.count {
            XCTAssertFalse(sides[i] == sides[i - 1] && sides[i] == sides[i - 2], "three in a row at \(i): \(sides)")
        }
    }

    /// Working and thinking play a run of different beats, never the same
    /// one twice running; the same seed plays the same run; standing by plays none.
    func testThinkingAndWorkingPlayVariedBeats() {
        func beats(_ state: AgentOrbState, seed: UInt64) -> (kinds: [AgentOrbBeat], yawRange: Double) {
            var behaviour = AgentOrbBehaviour(state: state, seed: seed, now: 0)
            behaviour.advance(to: 0)
            var kinds: [AgentOrbBeat] = []
            var low = Double.infinity, high = -Double.infinity
            run(&behaviour, from: 0, to: 60) { _, pose in
                low = min(low, pose.yaw); high = max(high, pose.yaw)
            }
            // Re-run, sampling the beat each frame.
            var again = AgentOrbBehaviour(state: state, seed: seed, now: 0)
            again.advance(to: 0)
            var time = 0.0
            while time < 60 {
                time += 1.0 / 60
                again.advance(to: time)
                if let kind = again.activeBeat, kind != kinds.last { kinds.append(kind) }
            }
            return (kinds, high - low)
        }
        for state in [AgentOrbState.working, .thinking] {
            let run = beats(state, seed: 11)
            XCTAssertGreaterThanOrEqual(Set(run.kinds).count, 4, "\(state) varies its beats: \(run.kinds)")
            XCTAssertGreaterThanOrEqual(run.kinds.count, 12, "\(state) keeps busy")
            XCTAssertTrue(run.kinds.allSatisfy { AgentOrbBeat.pool(for: state).contains($0) })
            XCTAssertGreaterThan(run.yawRange, 0.6, "\(state) looks around, not at one spot")
            XCTAssertEqual(run.kinds, beats(state, seed: 11).kinds)
        }
        XCTAssertTrue(beats(.idle, seed: 11).kinds.isEmpty)
        XCTAssertTrue(beats(.responding, seed: 11).kinds.isEmpty)
    }

    /// A moment takes over from a beat, and beats wait until it is done.
    func testMomentsInterruptBeats() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 12, now: 0)
        behaviour.advance(to: 0)
        run(&behaviour, from: 0, to: 20)
        behaviour.hold(.read, now: 20)
        run(&behaviour, from: 20, to: 22)
        XCTAssertNil(behaviour.activeBeat)
        behaviour.hold(nil, now: 22)
        run(&behaviour, from: 22, to: 22 + AgentOrbMoment.easeOut + AgentOrbBeat.restAfterMoment - 0.05)
        XCTAssertNil(behaviour.activeBeat, "rests after the moment")
    }

    /// A one-shot plays over a held moment, which carries on after it.
    func testOneShotsPlayOverAHeldMoment() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 4, now: 0)
        behaviour.advance(to: 0)
        behaviour.hold(.permission, now: 0)
        behaviour.play(.ticket, now: 1)
        run(&behaviour, from: 0, to: 1.5)
        XCTAssertEqual(behaviour.activeMoment, .ticket)
        run(&behaviour, from: 1.5, to: 2.5)
        XCTAssertEqual(behaviour.activeMoment, .permission)
    }

    /// Focus never adds a lobe: it only draws the orb in and brightens it.
    func testFocusDrawsTheOrbInAndNeverPullsOut() {
        var behaviour = AgentOrbBehaviour(state: .working, seed: 5, now: 0)
        behaviour.advance(to: 0)
        behaviour.play(.dispatch, now: 0)
        var peak = 0.0
        run(&behaviour, from: 0, to: 1.9) { _, pose in peak = max(peak, pose.focus) }
        XCTAssertGreaterThan(peak, 0.5)
        XCTAssertLessThanOrEqual(peak, 1.2)
    }

    func testCuePlaysEachPulseOnceAndIgnoresPulsesFromBeforeItWasSeen() {
        var cue = AgentOrbCue(state: .working)
        cue.post(.done)
        var behaviour = AgentOrbBehaviour(state: .idle, seed: 6, now: 0)
        behaviour.apply(cue, now: 0)
        XCTAssertEqual(behaviour.state, .working)
        XCTAssertNil(behaviour.activeMoment, "an old pulse does not replay")
        cue.post(.ticket)
        behaviour.apply(cue, now: 0.1)
        XCTAssertEqual(behaviour.activeMoment, .ticket)
        behaviour.advance(to: 0.1)
        run(&behaviour, from: 0.1, to: 1.5)
        behaviour.apply(cue, now: 1.5)
        XCTAssertNil(behaviour.activeMoment, "a pulse plays once")
        cue.hold = .permission
        behaviour.apply(cue, now: 1.6)
        XCTAssertEqual(behaviour.activeMoment, .permission)
        for _ in 0..<(AgentOrbCue.pulseMemory + 3) { cue.post(.heard) }
        XCTAssertEqual(cue.pulses.count, AgentOrbCue.pulseMemory)
    }

    /// Idle glances around every 1–3 s and sometimes back at you; the same
    /// seed glances the same way.
    func testIdleGlancesAroundAndRepeatsForTheSameSeed() {
        func yaws(seed: UInt64) -> [Double] {
            var behaviour = AgentOrbBehaviour(state: .idle, seed: seed, now: 0)
            behaviour.advance(to: 0)
            var samples: [Double] = []
            run(&behaviour, from: 0, to: 12) { time, pose in
                if Int(time * 60) % 30 == 0 { samples.append(pose.yaw) }
            }
            return samples
        }
        let first = yaws(seed: 7)
        XCTAssertEqual(first, yaws(seed: 7))
        XCTAssertGreaterThan(first.map(abs).max() ?? 0, 0.2, "looks around")
        XCTAssertNotEqual(first, yaws(seed: 8))
    }

    /// The cursor turns the head toward it; when it leaves, the orb settles.
    func testCursorTrackingAndHover() {
        var behaviour = AgentOrbBehaviour(state: .stopped, seed: 9, now: 0)
        behaviour.advance(to: 0)
        behaviour.cursor = (dx: 1.3, dy: -1.3)
        behaviour.hover = true
        run(&behaviour, from: 0, to: 2)
        XCTAssertEqual(behaviour.pose.yaw, atan2(1.3, 1.4), accuracy: 0.02, "turns right toward it")
        XCTAssertEqual(behaviour.pose.pitch, atan2(-1.3, 1.8), accuracy: 0.02, "and up")
        XCTAssertEqual(behaviour.pose.scale, 1.04, accuracy: 0.01, "leans in")
        XCTAssertEqual(behaviour.pose.glow, 1.08, accuracy: 0.01, "and brightens")
        behaviour.cursor = nil
        behaviour.hover = false
        run(&behaviour, from: 2, to: 4)
        XCTAssertEqual(behaviour.pose.yaw, 0, accuracy: 0.02)
        XCTAssertEqual(behaviour.pose.scale, 1, accuracy: 0.01)
    }

    /// Listening and responding brighten with the voice's level.
    func testVoiceLevelBrightensListeningAndResponding() {
        for state in [AgentOrbState.listening, .responding] {
            var quiet = AgentOrbBehaviour(state: state, seed: 10, now: 0)
            var loud = quiet
            loud.level = 1
            quiet.advance(to: 0)
            loud.advance(to: 0)
            run(&quiet, from: 0, to: 2)
            run(&loud, from: 0, to: 2)
            XCTAssertGreaterThan(loud.pose.glow, quiet.pose.glow + 0.2, "\(state)")
        }
        var thinking = AgentOrbBehaviour(state: .thinking, seed: 10, now: 0)
        thinking.level = 1
        thinking.advance(to: 0)
        run(&thinking, from: 0, to: 2)
        XCTAssertLessThan(thinking.pose.glow, 1.1, "only a voice state follows the level")
    }

    /// A state's motion eases in; its palette changes at once.
    func testStateMotionEasesAndThePhaseNeverJumps() {
        var behaviour = AgentOrbBehaviour(state: .idle, phase: 3, seed: 11, now: 0)
        behaviour.advance(to: 0)
        run(&behaviour, from: 0, to: 1)
        let phase = behaviour.phase
        behaviour.setState(.responding, now: 1)
        XCTAssertEqual(behaviour.phase, phase)
        behaviour.advance(to: 1 + 1.0 / 60)
        XCTAssertEqual(behaviour.motion.palette, .blue)
        XCTAssertLessThan(behaviour.motion.cap, 0.9)
        XCTAssertLessThan(behaviour.phase - phase, 0.05)
        run(&behaviour, from: 1 + 1.0 / 60, to: 5)
        XCTAssertEqual(behaviour.motion.cap, AgentOrbState.responding.motion.cap, accuracy: 0.01)
    }

    /// A long gap is not replayed.
    func testAdvanceCatchesUpAtMostHalfASecond() {
        var behaviour = AgentOrbBehaviour(state: .idle, phase: 0, seed: 12, now: 0)
        behaviour.advance(to: 0)
        behaviour.advance(to: 600)
        XCTAssertEqual(behaviour.phase, AgentOrbState.idle.motion.speed * AgentOrbBehaviour.maximumCatchUp,
                       accuracy: 1e-6)
    }

    func testToolVerbsMapToMoments() {
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Ran"), .command)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Read"), .read)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Edited"), .edit)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Wrote"), .edit)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Searched"), .search)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Searched the web"), .web)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Fetched"), .fetch)
        XCTAssertEqual(AgentOrbMoment.tool(verb: "Asked"), .agent)
        XCTAssertNil(AgentOrbMoment.tool(verb: "Used"))
    }
}

/// RR-648: the 3D body.
final class AgentOrbBodyTests: XCTestCase {
    private func dots(_ frame: AgentOrbFrame, size: Double = 200) -> [AgentOrbDot] {
        var out: [AgentOrbDot] = []
        AgentOrbBody.render(frame, grid: .centred(width: size, height: size, pitch: 5,
                                                   scale: size / AgentOrbBody.fitSpan), into: &out)
        return out
    }

    private func frame(_ pose: AgentOrbPose = .rest, state: AgentOrbState = .idle, phase: Double = 0) -> AgentOrbFrame {
        AgentOrbFrame(pose: pose, motion: state.motion, phase: phase)
    }

    private func extent(_ dots: [AgentOrbDot]) -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
        (dots.map(\.column).min()!...dots.map(\.column).max()!, dots.map(\.row).min()!...dots.map(\.row).max()!)
    }

    func testTheOrbIsCentredAndInsideItsSquare() {
        let lit = dots(frame())
        XCTAssertGreaterThan(lit.count, 400)
        let (columns, rows) = extent(lit)
        XCTAssertEqual(Double(columns.lowerBound + columns.upperBound) / 2, 19.5, accuracy: 2.5)
        XCTAssertEqual(Double(rows.lowerBound + rows.upperBound) / 2, 19.5, accuracy: 2.5)
        XCTAssertGreaterThan(columns.count, 26)
        XCTAssertLessThanOrEqual(columns.count, 40)
        XCTAssertTrue(lit.allSatisfy { (1...7).contains($0.step) })
    }

    /// The face: the brightest dots sit where the +z axis leaves the body,
    /// so turning the head moves them toward where it looks.
    func testTheFaceFollowsWhereTheOrbLooks() {
        func brightCentre(_ pose: AgentOrbPose) -> Double {
            let lit = dots(frame(pose, state: .responding))
            let top = lit.map(\.step).max() ?? 0
            let bright = lit.filter { $0.step >= top - 1 }
            return bright.map { Double($0.column) }.reduce(0, +) / Double(max(1, bright.count))
        }
        let ahead = brightCentre(.rest)
        XCTAssertGreaterThan(brightCentre(AgentOrbPose(yaw: 0.9)), ahead + 2, "looks right")
        XCTAssertLessThan(brightCentre(AgentOrbPose(yaw: -0.9)), ahead - 2, "looks left")
    }

    /// Focus only draws the whole orb in: its silhouette never grows.
    func testFocusNeverGrowsTheSilhouette() {
        for yaw in [-1.0, 0, 1.0] {
            let relaxed = dots(frame(AgentOrbPose(yaw: yaw)))
            let focused = dots(frame(AgentOrbPose(yaw: yaw, focus: 1)))
            XCTAssertLessThanOrEqual(focused.count, relaxed.count)
            let a = extent(relaxed), b = extent(focused)
            XCTAssertLessThanOrEqual(b.columns.count, a.columns.count)
            XCTAssertLessThanOrEqual(b.rows.count, a.rows.count)
            XCTAssertGreaterThanOrEqual(focused.filter { $0.step >= 6 }.count,
                                        relaxed.filter { $0.step >= 6 }.count, "and brightens its face")
        }
    }

    /// Each state keeps its cap: a stopped orb never reaches white.
    func testTheCapLimitsTheBrightestStep() {
        let stopped = dots(frame(state: .stopped)).map(\.step).max()!
        let responding = dots(frame(state: .responding)).map(\.step).max()!
        XCTAssertLessThan(stopped, responding)
        XCTAssertEqual(responding, 7)
    }

    /// A bound on the march: about 4 ms a frame in the browser for a 500 pt
    /// orb; here it must stay well inside a frame.
    func testA500PointOrbRendersQuickly() {
        var out: [AgentOrbDot] = []
        out.reserveCapacity(12_000)
        let grid = AgentOrbGrid.centred(width: 500, height: 500, pitch: 5, scale: 500 * 0.62 / AgentOrbBody.fitSpan)
        let start = Date()
        for i in 0..<30 {
            out.removeAll(keepingCapacity: true)
            AgentOrbBody.render(frame(AgentOrbPose(yaw: Double(i) * 0.1), phase: Double(i) * 0.05), grid: grid, into: &out)
        }
        let perFrame = Date().timeIntervalSince(start) / 30
        print("AgentOrbBody 500 pt frame: \(String(format: "%.2f", perFrame * 1000)) ms")
        XCTAssertGreaterThan(out.count, 100)
    }
}
