import RelayAgentOrb
import RelayRemoteKit
import SwiftUI
import UIKit

/// RR-649: the voice an orb follows while it listens or responds.
enum AgentOrbVoice: Equatable {
    /// Nothing on the phone: the Mac is the voice, and its level stays there.
    case none
    /// The phone is the voice input: the microphone's level.
    case microphone
    /// The phone plays the reply. It has no playback level, so the orb
    /// follows the voice beam's synthetic voice (`VoiceBeamEngine.speech`).
    case speech
}

/// The agent's orb: RR-648's 3D body and behaviour, shared with the Mac
/// (`RelayAgentOrb`), on the phone's pixel dot matrix (`DotMatrix`). It looks
/// around, plays its agent's tools and moments from the Mac's cue
/// (`AgentOrbStatus`), and follows the phone's own voice. 168 × 112 pt, or
/// the Agents header's 60 × 56 pt. It never shows the cursor and nothing
/// pulls out of it; with Reduce Motion it holds a still, front-facing orb.
struct AgentOrb: View {
    let cue: AgentOrbCue
    var voice: AgentOrbVoice = .none
    /// Where in its cycle the orb starts, so neighbouring orbs do not move in
    /// step; it also seeds its glances, as on the Mac (`setOrbPhase`).
    var phase: Double = 0

    var frameSize = Self.size

    static let size = CGSize(width: 168, height: 112)
    /// The Agents header (Figma Final 21, 2026-11-28).
    static let headerSize = CGSize(width: 60, height: 56)

    /// Frames a second. Standing by with nothing playing, the orb draws half
    /// as often as while it moves with a state, a moment or a voice (RR-560);
    /// it never draws faster than the Mac's 30.
    static let restingFPS = 15
    static let activeFPS = 30

    @State private var engine: AgentOrbEngine
    /// True while a state's motion blends in or a moment plays.
    @State private var busy = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.micLevel) private var meter

    init(cue: AgentOrbCue, voice: AgentOrbVoice = .none, phase: Double = 0, frameSize: CGSize = Self.size) {
        self.cue = cue
        self.voice = voice
        self.phase = phase
        self.frameSize = frameSize
        _engine = State(initialValue: AgentOrbEngine(phase: phase))
    }

    /// A cue that only holds `state`.
    init(state: AgentOrbState, phase: Double = 0, frameSize: CGSize = Self.size) {
        self.init(cue: AgentOrbCue(state: state), phase: phase, frameSize: frameSize)
    }

    static func fps(cue: AgentOrbCue, voice: AgentOrbVoice, busy: Bool) -> Int {
        let state = cue.state ?? .idle
        let resting = (state == .idle || state == .stopped) && cue.hold == nil && voice == .none && !busy
        return resting ? restingFPS : activeFPS
    }

    var body: some View {
        FrameCanvas(fps: Self.fps(cue: cue, voice: voice, busy: busy), paused: reduceMotion) {
            [engine, cue, voice, meter, reduceMotion] context, size, now in
            let level: Double
            switch voice {
            case .none: level = 0
            case .microphone: level = meter?.level(at: now) ?? 0
            case .speech: level = VoiceBeamEngine.speech(now, seed: 3)
            }
            let frame = RelayPerf.measure("AgentOrbFrame") {
                engine.frame(cue: cue, level: level, size: size, now: now, reduceMotion: reduceMotion)
            }
            DotMatrix.draw(frame.dots, palette: frame.palette, in: context)
        }
        .frame(width: frameSize.width, height: frameSize.height)
        .accessibilityHidden(true)
        .task(id: cue) {
            busy = true
            try? await Task.sleep(for: .seconds(AgentOrbEngine.busyAfter(cue)))
            if !Task.isCancelled { busy = false }
        }
    }
}

/// The orb's behaviour and what it carries between frames: RR-648's
/// `AgentOrbBehaviour` stepped to each frame, the body marched on the dot
/// grid (`AgentOrbBody`), and the palette's crossfade.
final class AgentOrbEngine {
    /// The Mac's palette crossfade (`orbPaletteCrossfadeDuration`).
    static let colorBlendDuration: TimeInterval = 0.3
    /// How long a new state's motion takes to settle at the resting rate.
    static let motionBlendDuration: TimeInterval = 0.8

    private var behaviour: AgentOrbBehaviour
    private let restPhase: Double
    private var state: AgentOrbState?
    private var colorsFrom: DotMatrix.Palette?
    private var colorChangedAt: TimeInterval = 0
    private var shownColors: DotMatrix.Palette?

    init(phase: Double = 0) {
        restPhase = phase
        behaviour = AgentOrbBehaviour(state: .idle, phase: phase,
                                      seed: UInt64(bitPattern: Int64((phase * 1000).rounded())))
    }

    /// One frame: the dots and the palette to draw them in.
    struct Frame {
        let dots: [DotMatrix.Dot]
        let palette: DotMatrix.Palette
    }

    /// The state the orb shows now, and the moment it plays.
    var currentState: AgentOrbState { state ?? .idle }
    var activeMoment: AgentOrbMoment? { behaviour.activeMoment }
    var pose: AgentOrbPose { behaviour.pose }

    /// How long after a cue changes the orb keeps the active frame rate:
    /// the motion blend, or the newest moment's length and ease out.
    static func busyAfter(_ cue: AgentOrbCue) -> TimeInterval {
        let moment = cue.pulses.last.map { $0.moment.duration + AgentOrbMoment.easeOut } ?? 0
        return max(motionBlendDuration, moment)
    }

    /// The orb at `now` (seconds on any steady clock), in SwiftUI's y-down
    /// coordinates. `level` is the voice it follows, 0...1.
    func frame(cue: AgentOrbCue, level: Double, size: CGSize, now: TimeInterval, reduceMotion: Bool) -> Frame {
        let next = cue.state ?? state ?? .idle
        if next != state {
            if let state, state.motion.palette != next.motion.palette, !reduceMotion {
                colorsFrom = shownColors
                colorChangedAt = now
            }
            state = next
        }
        behaviour.setState(next, now: now)
        let body: AgentOrbFrame
        if reduceMotion {
            // A still, front-facing orb: no glances, no gestures.
            colorsFrom = nil
            body = AgentOrbFrame(pose: .rest, motion: next.motion, phase: restPhase)
        } else {
            behaviour.apply(cue, now: now)
            behaviour.level = next.followsVoice ? level : 0
            behaviour.advance(to: now)
            body = behaviour.frame
        }
        let colors = colors(at: now)
        shownColors = colors
        return Frame(dots: Self.dots(body, size: size), palette: colors)
    }

    /// The palette at `now`, mid-crossfade or settled.
    private func colors(at now: TimeInterval) -> DotMatrix.Palette {
        let target = Self.palette(currentState.motion.palette)
        guard let from = colorsFrom else { return target }
        let progress = min(1, max(0, (now - colorChangedAt) / Self.colorBlendDuration))
        guard progress < 1 else {
            colorsFrom = nil
            return target
        }
        let amount = RelayMotion.smoothstep(progress)
        return zip(from, target).map { $0 + ($1 - $0) * amount }
    }

    static func palette(_ palette: AgentOrbPalette) -> DotMatrix.Palette {
        switch palette {
        case .grey: return DotMatrix.grey
        case .warm: return DotMatrix.warm
        case .blue: return DotMatrix.blue
        }
    }

    /// The body fitted into `size` as the Mac's working-row orb is
    /// (`OrbFit.preview`: no reserve, `AgentOrbBody.fitSpan` across the
    /// shorter side), on the 5 pt dot grid with each dot on a whole point,
    /// as `ParticleFieldRenderer.orbCellGrid` places them.
    static func grid(size: CGSize) -> AgentOrbGrid {
        let side = max(1, min(Double(size.width), Double(size.height)))
        var grid = AgentOrbGrid.centred(width: Double(size.width), height: Double(size.height),
                                        pitch: Double(DotMatrix.pitch), scale: side / AgentOrbBody.fitSpan)
        grid.originX = grid.originX.rounded()
        grid.originY = grid.originY.rounded()
        return grid
    }

    /// One frame's lit dots. The body's rows count up the screen; SwiftUI's down.
    static func dots(_ frame: AgentOrbFrame, size: CGSize) -> [DotMatrix.Dot] {
        let grid = grid(size: size)
        var lit: [AgentOrbDot] = []
        lit.reserveCapacity(grid.columns * grid.rows / 2)
        AgentOrbBody.render(frame, grid: grid, into: &lit)
        let height = Double(size.height)
        return lit.map {
            DotMatrix.Dot(x: CGFloat(grid.originX + Double($0.column) * grid.pitch),
                          y: CGFloat(height - (grid.originY + Double($0.row) * grid.pitch)),
                          step: $0.step)
        }
    }
}
