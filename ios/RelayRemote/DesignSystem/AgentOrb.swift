import SwiftUI
import UIKit

/// What the agent orb's palette and motion follow. The desktop's orb has
/// stopped, standing by, thinking, listening and responding; the phone's has
/// these three, and `idle` draws as standing by.
enum AgentOrbState: String, CaseIterable, Equatable {
    /// Standing by: the grey palette, resting motion.
    case idle
    /// The warm palette while the user talks.
    case listening
    /// The blue palette while a reply plays (responding, speaking).
    case playing
}

/// The agent's blob: a port of `buildOrbGrid` in the desktop's
/// `ParticleFieldRenderer`, three Gaussian lobes moving as one liquid volume,
/// drawn in the pixel dot matrix (`DotMatrix`, the branding board's
/// `agent-cards`): same-size dots on the 5 pt grid whose colour climbs with
/// the lobes' density to a small hot core, as bright as the state allows.
/// 168 × 112 pt, or the Agents header's 60 × 56 pt. It is never dimmed, and
/// it holds still with Reduce Motion on.
struct AgentOrb: View {
    let state: AgentOrbState
    /// Where in its cycle the orb starts, so neighbouring orbs do not move in step.
    var phase: Double = 0

    var frameSize = Self.size

    static let size = CGSize(width: 168, height: 112)
    /// The Agents header (Figma Final 21, 2026-11-28).
    static let headerSize = CGSize(width: 60, height: 56)

    /// Frames a second. At rest the orb drifts well under a pixel a frame,
    /// so it draws half as often as while it follows talking or playback
    /// (RR-560).
    static let restingFPS = 15
    static let activeFPS = 30

    @State private var engine = AgentOrbEngine()
    /// True while the colour and motion blend after the state changes.
    @State private var blending = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FrameCanvas(fps: state == .idle && !blending ? Self.restingFPS : Self.activeFPS,
                    paused: reduceMotion) { [engine, state, phase, reduceMotion] context, size, now in
            let frame = engine.frame(state: state, phase: phase, size: size, now: now, reduceMotion: reduceMotion)
            DotMatrix.draw(frame.dots, palette: frame.palette, in: context)
        }
        .frame(width: frameSize.width, height: frameSize.height)
        .accessibilityHidden(true)
        .task(id: state) {
            blending = true
            try? await Task.sleep(for: .seconds(AgentOrbEngine.motionBlendDuration))
            if !Task.isCancelled { blending = false }
        }
    }
}

/// The orb's maths and the state it carries between frames: the palette
/// crossfade and the motion blend when the state changes.
final class AgentOrbEngine {
    /// Multipliers on the orb's resting motion, from the desktop's `OrbActivity`.
    struct Motion: Equatable {
        var speed: Double
        var stretch: Double
        var wander: Double
        var spread: Double

        static func of(_ state: AgentOrbState) -> Motion {
            switch state {
            case .idle: return Motion(speed: 1.8, stretch: 1.2, wander: 1.2, spread: 1)
            case .listening: return Motion(speed: 2.4, stretch: 1.6, wander: 1.1, spread: 0.95)
            case .playing: return Motion(speed: 2.8, stretch: 2, wander: 1.5, spread: 1.05)
            }
        }
    }

    /// How far the volume's outer bounds (each lobe's 1.3 radii) overrun the
    /// frame. Only faint edge dots live out there, so the phone lets them
    /// run off the frame and draws the body at the size of the designs.
    static let overscale = 1.12
    static let colorBlendDuration: TimeInterval = 0.3
    static let motionBlendDuration: TimeInterval = 0.8

    private var state: AgentOrbState?
    private var previousLook: Look?
    private var displayedLook: Look?
    private var colorChangedAt: TimeInterval = 0
    private var motionFrom = Motion.of(.idle)
    private var motionChangedAt: TimeInterval = 0
    private var phaseAtChange: Double = 0

    /// A state's palette and the brightest level its orb reaches.
    struct Look: Equatable {
        var palette: DotMatrix.Palette
        var cap: Double

        static func of(_ state: AgentOrbState) -> Look {
            switch state {
            case .idle: return Look(palette: DotMatrix.grey, cap: 0.86)
            case .listening: return Look(palette: DotMatrix.warm, cap: 0.96)
            case .playing: return Look(palette: DotMatrix.blue, cap: 1.04)
            }
        }

        func mixed(to other: Look, _ amount: Double) -> Look {
            Look(palette: zip(palette, other.palette).map { $0 + ($1 - $0) * amount },
                 cap: cap + (other.cap - cap) * amount)
        }
    }

    /// One frame: the dots and the palette to draw them in.
    struct Frame {
        let dots: [DotMatrix.Dot]
        let palette: DotMatrix.Palette
    }

    /// The orb at `now`, in SwiftUI's y-down coordinates.
    func frame(state: AgentOrbState, phase initialPhase: Double, size: CGSize, now: TimeInterval,
               reduceMotion: Bool) -> Frame {
        if self.state == nil {
            self.state = state
            motionFrom = Motion.of(state)
            motionChangedAt = now
            phaseAtChange = initialPhase
            colorChangedAt = now
        } else if self.state != state {
            let shown = motion(at: now, reduceMotion: reduceMotion)
            motionFrom = shown.motion
            phaseAtChange = shown.phase
            motionChangedAt = now
            previousLook = displayedLook
            colorChangedAt = now
            self.state = state
        }

        // The palette crossfades over 0.3 s, as the old rim colour did.
        let target = Look.of(state)
        let progress = reduceMotion ? 1 : min(1, max(0, (now - colorChangedAt) / Self.colorBlendDuration))
        let look = (previousLook ?? target).mixed(to: target, RelayMotion.smoothstep(progress))
        displayedLook = look

        let (motion, phase) = self.motion(at: now, reduceMotion: reduceMotion)
        return Frame(dots: Self.grid(cap: look.cap, motion: motion, phase: phase, size: size), palette: look.palette)
    }

    /// The motion and phase at `now`. Speed ramps linearly over the blend, so
    /// the phase it integrates to never jumps.
    private func motion(at now: TimeInterval, reduceMotion: Bool) -> (motion: Motion, phase: Double) {
        let target = Motion.of(state ?? .idle)
        guard !reduceMotion else { return (target, phaseAtChange) }
        let duration = Self.motionBlendDuration
        let since = max(0, now - motionChangedAt)
        let ramp = min(since, duration)
        let progress = ramp / duration
        let ease = RelayMotion.smoothstep(progress)
        func mix(_ from: Double, _ to: Double, _ amount: Double) -> Double { from + (to - from) * amount }
        let phase = phaseAtChange + motionFrom.speed * ramp
            + (target.speed - motionFrom.speed) * ramp * ramp / (2 * duration)
            + target.speed * (since - ramp)
        return (Motion(speed: mix(motionFrom.speed, target.speed, progress),
                       stretch: mix(motionFrom.stretch, target.stretch, ease),
                       wander: mix(motionFrom.wander, target.wander, ease),
                       spread: mix(motionFrom.spread, target.spread, ease)), phase)
    }

    /// `buildOrbGrid`, sized for the phone, on the dot matrix's grid. The
    /// level climbs over the lobes' full density rather than the clamped
    /// body, so the hot core is a few dots that blend out through every step.
    static func grid(cap: Double, motion: Motion, phase: Double, size: CGSize) -> [DotMatrix.Dot] {
        let spread = motion.spread
        let stretch = sin(phase * 0.72) * 0.10 * motion.stretch
        let curl = sin(phase * 0.53) * 0.055 * motion.wander
        let lobes: [(x: Double, y: Double, rx: Double, ry: Double)] = [
            (-0.27 * spread + curl, -0.15 * spread + sin(phase * 0.61) * 0.055 * motion.wander,
             0.64 + stretch, 0.59 / (1 + stretch)),
            (0.26 * spread - curl, 0.28 * spread + sin(phase * 0.47) * 0.055 * motion.wander,
             0.54 - stretch * 0.4, 0.57 + sin(phase * 0.58) * 0.045 * motion.stretch),
            (0.20 * spread + sin(phase * 0.43) * 0.065 * motion.wander, -0.26 * spread - curl * 0.5,
             0.50 + sin(phase * 0.67) * 0.035 * motion.stretch, 0.47 + stretch * 0.4),
        ]
        let left = lobes.map { $0.x - $0.rx * 1.3 }.min()!
        let right = lobes.map { $0.x + $0.rx * 1.3 }.max()!
        let bottom = lobes.map { $0.y - $0.ry * 1.3 }.min()!
        let top = lobes.map { $0.y + $0.ry * 1.3 }.max()!
        let scale = min(max(1, Double(size.width)) / (right - left),
                        max(1, Double(size.height)) / (top - bottom)) * overscale
        let step = DotMatrix.pitch
        let cols = Int(size.width / step)
        let rows = Int(size.height / step)
        var result: [DotMatrix.Dot] = []
        result.reserveCapacity(cols * rows)
        for row in 0..<rows {
            for col in 0..<cols {
                // Desktop maths runs y-up; draw it flipped into y-down.
                let x = CGFloat(col) * step + (size.width - CGFloat(cols - 1) * step) / 2
                let y = CGFloat(row) * step + (size.height - CGFloat(rows - 1) * step) / 2
                let nx = Double(x - size.width / 2) / scale + (left + right) / 2
                let ny = Double(y - size.height / 2) / scale + (bottom + top) / 2
                var density = 0.0
                for lobe in lobes {
                    let dx = (nx - lobe.x) / lobe.rx
                    let dy = (ny - lobe.y) / lobe.ry
                    density += exp(-2 * (dx * dx + dy * dy))
                }
                let body = DotMatrix.clamp((density - 0.035) / 0.85)
                guard body > 0.001 else { continue }
                let level = 0.12 + (cap - 0.12) * pow(DotMatrix.clamp((density - 0.035) / 1.75), 1.1)
                let drawnRow = rows - 1 - row
                let index = DotMatrix.step(level, ix: col, iy: drawnRow)
                guard index > 0 else { continue }
                result.append(DotMatrix.Dot(x: x, y: size.height - y, step: index))
            }
        }
        return result
    }
}
