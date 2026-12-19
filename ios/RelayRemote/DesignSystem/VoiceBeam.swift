import SwiftUI

/// The voice beam: a band of same-size dots along a panel's bottom edge,
/// a white core at the bottom centre, swelling with the voice and rippling
/// sideways. Relay's own field, the same on the Mac, in the pixel dot
/// matrix (`DotMatrix`): the warm palette while the user talks, blue while
/// a reply plays. It fills its frame, along the base of the whole app as on
/// the Mac's screen (`fullView`), rising a share of the view's height. It
/// rises in from the bottom edge and sinks back into it over 0.6 s and stops
/// drawing once it has gone. With Reduce Motion it holds still.
///
/// While listening its level is the microphone's (`MicLevelMeter`). The
/// phone has no playback level, so while playing (and while listening with
/// no microphone, as in the debug samples) it follows a synthetic voice.
struct VoiceBeam: View {
    let state: AppGlowState
    /// The panel's corner radius: dots in the corners outside it are left out.
    let cornerRadius: CGFloat
    /// Along the base of the whole app: it may rise as far, in its share of
    /// the view, as the Mac's field does up the screen.
    var fullView = false

    static let fps = 30

    @State private var engine = VoiceBeamEngine()
    /// True while the beam eases out after its state goes to `.none`.
    @State private var fading = false
    @Environment(\.micLevel) private var meter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        FrameCanvas(fps: Self.fps, paused: reduceMotion || (state == .none && !fading)) {
            [engine, state, meter, cornerRadius, fullView, reduceMotion] context, size, now in
            let mic = state == .listening ? meter.map { $0.level(at: now) } : nil
            let frame = engine.frame(state: state, micLevel: mic, size: size, cornerRadius: cornerRadius,
                                     fullView: fullView, now: now, reduceMotion: reduceMotion)
            DotMatrix.draw(frame.dots, palette: frame.palette, in: context)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The canvas holds still while the app is inactive, so a reply that ends
        // meanwhile has not eased out yet: coming back restarts the fade.
        .task(id: FadeKey(state: state, active: scenePhase == .active)) {
            guard state == .none, scenePhase == .active else { return }
            fading = true
            try? await Task.sleep(for: .seconds(VoiceBeamEngine.fadeDuration + 0.3))
            if !Task.isCancelled { fading = false }
        }
    }

    private struct FadeKey: Equatable {
        let state: AppGlowState
        let active: Bool
    }
}

/// The beam's maths and what it carries between frames: how far each
/// palette's beam has risen, the smoothed level and the ripple's phase.
final class VoiceBeamEngine {
    static let fadeDuration: TimeInterval = 0.6
    /// A pause between frames this long means the drawing was held, not slow.
    static let gapReset: TimeInterval = 0.5

    struct Frame {
        let dots: [DotMatrix.Dot]
        let palette: DotMatrix.Palette
    }

    /// 0 gone, 1 fully in (`A`): the listening beam and the playing beam.
    private(set) var listening = 0.0
    private(set) var playing = 0.0
    /// The smoothed level, `L`.
    private(set) var level = 0.0
    /// The ripple's phase in radians, `phi`.
    private(set) var phase = 0.0
    private var start: TimeInterval?
    private var last: TimeInterval?

    /// The beam at `now`. A beam leaving eases out before the other comes
    /// in: listening wins while it is still showing.
    func frame(state: AppGlowState, micLevel: Double?, size: CGSize, cornerRadius: CGFloat,
               fullView: Bool = false, now: TimeInterval, reduceMotion: Bool) -> Frame {
        let start = self.start ?? now
        self.start = start
        let elapsed = last.map { max(0, now - $0) } ?? 0
        last = now
        // After a gap (the canvas held still while the app was away) the beam
        // is where its state says, rather than easing from a stale frame.
        let ease = reduceMotion || elapsed > Self.gapReset ? 1 : min(0.1, elapsed) / Self.fadeDuration
        listening = DotMatrix.clamp(listening + (state == .listening ? ease : -ease))
        playing = DotMatrix.clamp(playing + (state == .playing ? ease : -ease))
        let t = now - start
        let rise: Double, palette: DotMatrix.Palette, raw: Double, smoothing: VoiceSmoothing
        if listening > 0 {
            (rise, palette) = (listening, DotMatrix.warm)
            (raw, smoothing) = micLevel.map { ($0, .mic) } ?? (Self.speech(t, seed: 1), .synthetic)
        } else if playing > 0 {
            (rise, palette) = (playing, DotMatrix.blue)
            (raw, smoothing) = (Self.speech(t, seed: 9), .synthetic)
        } else {
            return Frame(dots: [], palette: DotMatrix.blue)
        }
        let dt = min(0.05, elapsed)
        level = smoothing.step(level, toward: raw, dt: dt)
        let sway = reduceMotion ? 0 : 0.05 * sin(2 * .pi * t / 4.6)
        let voice = DotMatrix.clamp(0.16 + 0.84 * level + sway)
        if !reduceMotion { phase += dt * (1.4 + 2.6 * voice) }
        let share = palette == DotMatrix.warm ? Self.listeningShare : Self.playingShare
        return Frame(dots: Self.dots(width: Double(size.width), height: Double(size.height),
                                     cornerRadius: Double(cornerRadius), rise: DotMatrix.smooth(rise),
                                     voice: voice, phase: phase,
                                     maxRise: fullView ? Double(size.height) * share : nil),
                     palette: palette)
    }

    /// How much of the app's height a full-view beam may rise: the Mac's
    /// field heights (32% listening, 44% playing) at its 0.54 share.
    static let listeningShare = 0.32 * 0.54
    static let playingShare = 0.44 * 0.54

    /// A synthetic voice, where there is no real level: bursts of
    /// syllables with gaps between.
    static func speech(_ t: Double, seed: Double) -> Double {
        let gate = DotMatrix.noise(t * 0.9, seed) > 0.4 ? 1.0 : 0
        let syllable = DotMatrix.clamp((DotMatrix.noise(t * 4.3, seed + 5) - 0.2) * 1.6)
        return gate * syllable * 0.85
    }

    /// The frayed top edge, as on the Mac's screen field: every dot at or
    /// above `solid` is drawn, none at or below `gone`, and in between each
    /// survives on a fixed per-dot chance that falls toward the outside, so
    /// the beam breaks up into scattered dots instead of ending on a line.
    static let fray = (gone: 0.05, solid: 0.5)

    static func keepsDot(_ value: Double, ix: Int, iy: Int) -> Bool {
        if value >= fray.solid { return true }
        if value <= fray.gone { return false }
        let t = (value - fray.gone) / (fray.solid - fray.gone)
        let chance = t * t * (3 - 2 * t)
        return DotMatrix.hash(ix, iy, 11) < chance * chance
    }

    /// The beam's dots for one frame: `rise` is the eased rise (`e`),
    /// `voice` the voice (`V`), `phase` the ripple's phase (`phi`).
    static func dots(width w: Double, height h: Double, cornerRadius r: Double,
                     rise e: Double, voice: Double, phase: Double,
                     maxRise: Double? = nil) -> [DotMatrix.Dot] {
        let p = Double(DotMatrix.pitch)
        let cols = Int(w / p), rows = Int(h / p)
        guard cols > 0, rows > 0 else { return [] }
        let ox = (w - Double(cols - 1) * p) / 2, oy = (h - Double(rows - 1) * p) / 2
        let maxRise = maxRise ?? min(48, 0.62 * h)
        let reach = e * (0.2 + 0.8 * voice) * maxRise
        let glow = 0.5 + 0.5 * voice
        let edge = e * (0.3 + 0.45 * voice)
        // The edge line fades out below `fray.gone` this far up.
        let lineTop = edge > fray.gone ? 4.5 * log(edge / fray.gone) : 0
        var result: [DotMatrix.Dot] = []
        for j in 0..<rows {
            let y = Double(j) * p + oy, up = h - y
            // Nothing lights above `maxRise` or the edge line's top.
            guard up < max(maxRise, lineTop) else { continue }
            let line = edge * exp(-up / 4.5)
            for i in 0..<cols {
                let x = Double(i) * p + ox
                let ex = max(r, min(w - r, x)), ey = max(r, min(h - r, y))
                if r > 0, hypot(x - ex, y - ey) > r - p * 0.36 { continue }
                let u = (x - w / 2) / (w / 2), uu = u * u
                let envelope = abs(u) < 1 ? (1 - uu) * (1 - uu) : 0
                let ripple = 0.6 + 0.25 * sin(4.7 * u - phase) + 0.15 * sin(8.3 * u + 0.6 * phase + 1.3)
                let height = envelope * ripple * reach
                let body = height > 0 ? max(0, 1 - (up / height) * (up / height)) : 0
                let v = max(body * glow, line * pow(max(0, 1 - uu), 0.7))
                guard keepsDot(v, ix: i, iy: j) else { continue }
                let step = DotMatrix.step(0.04 + 0.96 * v, ix: i, iy: j)
                guard step > 0 else { continue }
                result.append(DotMatrix.Dot(x: CGFloat(x), y: CGFloat(y), step: step))
            }
        }
        return result
    }
}
