import SwiftUI

/// A glow round the reply the dock's Play will play, ported from
/// Libraries.dev's Border Beam (`ReplyGlow.metal`): its `md` beam's crisp
/// 1 pt stroke in soft purple colour blobs under a white highlight, a
/// blurred bloom ring, and an inner glow fading in from the edge with an
/// inset white shadow (user, 2026-12-14). Where Border Beam turns one
/// window round the border, this glow undulates like the Mac's Relay Vision
/// glow: slow swells travel round in opposite directions, so some stretches
/// burn brighter while others ebb, but the whole border always shows. The
/// dock's buttons have no glow.
enum PlaybackBeam {
    /// Seconds for the slowest swell to go once round.
    static let lap: Double = 6.4
    /// The whole glow's strength against Border Beam's own. Its own layers
    /// are already subtler than the glow they replaced (user, 2026-12-14).
    static let strength: Double = 1
    /// The swell is sampled this many times round the border each frame.
    static let samples = 64
    /// The glow moves slowly, so 30 frames a second is smooth enough.
    static let fps: Double = 30
    static let fade = Animation.easeInOut(duration: 0.4)

    /// Border Beam's `md` dark-theme layers. The inner glow fades out
    /// `innerFade` points in, nearer the edge than Border Beam's 10.
    static let borderWidth: Float = 1
    static let strokeOpacity = 0.26
    static let innerOpacity = 0.42
    static let bloomOpacity = 0.24
    static let bloomBlur: CGFloat = 8
    static let innerFade: Float = 6
    static let innerShadow: (alpha: Float, blur: Float) = (0.27, 6)
    /// The white highlight's alpha on the stroke and the bloom ring at the
    /// swell's height (Border Beam's conic stops peak at 0.75 and 0.85).
    static let strokeHighlight: Float = 0.75
    static let bloomHighlight: Float = 0.85
    /// Where the swell ebbs, the layers keep this much of their opacity.
    static let windowFloor: Float = 0.3

    /// One of Border Beam's colour blobs: radii in points, centre as a
    /// share of the view's size.
    struct Blob {
        let rx: Float, ry: Float, cx: Float, cy: Float
        let rgb: UInt32

        init(_ rx: Float, _ ry: Float, _ cx: Float, _ cy: Float, _ rgb: UInt32) {
            (self.rx, self.ry, self.cx, self.cy, self.rgb) = (rx, ry, cx, cy, rgb)
        }

        func floats(scale: Float = 1, alpha: Float = 1) -> [Float] {
            let r = Float((rgb >> 16) & 0xff) / 255, g = Float((rgb >> 8) & 0xff) / 255, b = Float(rgb & 0xff) / 255
            let sx = scale == 1 ? rx : (rx * scale).rounded(), sy = scale == 1 ? ry : (ry * scale).rounded()
            return [sx, sy, cx, cy, r, g, b, alpha]
        }
    }

    /// Border Beam's playback palette: the blue-violets round its border.
    static let blobs: [Blob] = [
        Blob(70, 40, 0.33, -0.074, 0x5342DC),
        Blob(60, 35, 0.12, -0.05, 0x3C52FF),
        Blob(40, 70, 0.021, 0.683, 0x3C42C8),
        Blob(20, 35, 0.021, 0.683, 0x324DDC),
        Blob(180, 32, 0.744, 1, 0x684DFF),
        Blob(85, 26, 0.55, 1, 0x465DFF),
        Blob(74, 32, 0.939, 0, 0x6748F0),
        Blob(26, 42, 1, 0.271, 0x454AE6),
        Blob(52, 48, 1, 0.271, 0x6B46FF),
    ]
    static let strokeBlobs = blobs.flatMap { $0.floats() }
    /// Border Beam derives the inner glow's blobs from the border's: 0.9 the
    /// size at 0.45 alpha.
    static let innerBlobs = blobs.flatMap { $0.floats(scale: 0.9, alpha: 0.45) }

    enum Mode: Equatable {
        /// Nothing drawn and no timeline running.
        case hidden
        /// Reduce Motion: the glow holds still.
        case still
        /// The glow undulates.
        case moving
    }

    static func mode(active: Bool, reduceMotion: Bool) -> Mode {
        guard active else { return .hidden }
        return reduceMotion ? .still : .moving
    }

    /// How strongly the glow swells at `position` round the border (0 to 1)
    /// at `time`, from 0 to 1: two slow swells travelling round in opposite
    /// directions and a shorter ripple, as in the Mac's Relay Vision glow.
    static func swell(at position: Double, time: Double) -> Double {
        let angle = 2 * Double.pi * position
        let phase = 2 * Double.pi * time / lap
        let wave = 0.55 * sin(angle - phase)
            + 0.3 * sin(2 * angle + 0.62 * phase + 1.3)
            + 0.15 * sin(5 * angle - 1.7 * phase + 0.4)
        let t = min(1, max(0, (wave + 0.85) / 1.7))
        return t * t * (3 - 2 * t)
    }

    /// The swell at each of `samples` points round the border, for the shader.
    static func swells(at time: Double) -> [Float] {
        (0..<samples).map { Float(swell(at: (Double($0) + 0.5) / Double(samples), time: time)) }
    }

    /// A layer's opacity where the swell is `swell`: never below the floor,
    /// so the whole border always shows.
    static func window(swell: Double) -> Double {
        Double(windowFloor) + (1 - Double(windowFloor)) * swell
    }
}

extension View {
    /// The glow round this view's rounded border while `active`, fading in
    /// and out.
    func playbackBeam(active: Bool, cornerRadius: CGFloat) -> some View {
        modifier(EdgeGlow(active: active, cornerRadius: cornerRadius))
    }
}

/// Draws the glow over the view while `active`; fades it in and out. Only
/// the moving glow runs a timeline, and only while it shows.
private struct EdgeGlow: ViewModifier {
    let active: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                switch PlaybackBeam.mode(active: active, reduceMotion: reduceMotion) {
                case .hidden:
                    EmptyView()
                case .still:
                    ReplyGlowLayers(cornerRadius: cornerRadius, swells: PlaybackBeam.swells(at: 0))
                        .transition(.opacity)
                case .moving:
                    TimelineView(.animation(minimumInterval: 1 / PlaybackBeam.fps)) { timeline in
                        ReplyGlowLayers(cornerRadius: cornerRadius,
                                        swells: PlaybackBeam.swells(at: timeline.date.timeIntervalSinceReferenceDate))
                    }
                    .transition(.opacity)
                }
            }
            .opacity(PlaybackBeam.strength)
            .animation(PlaybackBeam.fade, value: active)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Border Beam's three layers in its order: inner glow, stroke, then the
/// blurred bloom on top.
private struct ReplyGlowLayers: View {
    let cornerRadius: CGFloat
    let swells: [Float]

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                layer(size: proxy.size, kind: 1, blobs: PlaybackBeam.innerBlobs, highlight: 0,
                      opacity: PlaybackBeam.innerOpacity,
                      shadow: PlaybackBeam.innerShadow)
                layer(size: proxy.size, kind: 0, blobs: PlaybackBeam.strokeBlobs,
                      highlight: PlaybackBeam.strokeHighlight, opacity: PlaybackBeam.strokeOpacity)
                layer(size: proxy.size, kind: 2, blobs: [], highlight: PlaybackBeam.bloomHighlight,
                      opacity: PlaybackBeam.bloomOpacity)
                    .blur(radius: PlaybackBeam.bloomBlur)
            }
        }
    }

    private func layer(size: CGSize, kind: Float, blobs: [Float], highlight: Float, opacity: Double,
                       shadow: (alpha: Float, blur: Float) = (0, 0)) -> some View {
        let shader = ShaderLibrary.default.replyGlowLayer(
            .float2(size),
            .float(cornerRadius),
            .float(PlaybackBeam.borderWidth),
            .float(kind),
            .float(PlaybackBeam.innerFade),
            .floatArray(blobs),
            .floatArray(swells),
            .float(PlaybackBeam.windowFloor),
            .float(highlight),
            .float(opacity),
            .float(shadow.alpha),
            .float(shadow.blur)
        )
        return Rectangle().fill(Color.white).colorEffect(shader)
    }
}
