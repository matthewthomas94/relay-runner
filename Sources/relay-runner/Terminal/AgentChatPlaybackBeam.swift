import SwiftUI

/// RR-634: the glow round the reply the chat's Play will play, ported from
/// Relay Remote's `PlaybackBeam` (`ios/RelayRemote/DesignSystem/PlaybackBeam.swift`
/// and `ReplyGlow.metal`): Border Beam's `md` dark-theme layers, its
/// blue-violet colour blobs under a white highlight on a 1 pt stroke, a
/// blurred bloom ring, and an inner glow fading in from the edge with an inset
/// white shadow. Slow swells travel round in opposite directions, so some
/// stretches burn brighter while the whole border always shows; it holds
/// still under Reduce Motion. The constants are the iPhone's.
///
/// The iPhone draws it with a Metal shader; the Mac app is built with SwiftPM,
/// which compiles no Metal, so each layer is drawn here with the shader's own
/// maths in a `Canvas`: the blobs as elliptical radial gradients, the swell
/// sampled along the border in thin strips, the edge fades as concentric
/// one-point rings.
enum AgentChatPlaybackBeam {
    /// Seconds for the slowest swell to go once round.
    static let lap: Double = 6.4
    static let fps: Double = 30
    static let fade = Animation.easeInOut(duration: 0.4)

    static let borderWidth: CGFloat = 1
    static let strokeOpacity = 0.26
    static let innerOpacity = 0.42
    static let bloomOpacity = 0.24
    static let bloomBlur: CGFloat = 8
    static let innerFade: CGFloat = 6
    static let innerShadow: (alpha: Double, blur: CGFloat) = (0.27, 6)
    static let strokeHighlight = 0.75
    static let bloomHighlight = 0.85
    /// Where the swell ebbs, the layers keep this much of their opacity.
    static let windowFloor = 0.3

    /// One of Border Beam's colour blobs: radii in points, centre as a share
    /// of the view's size.
    struct Blob: Equatable {
        let rx: CGFloat, ry: CGFloat, cx: CGFloat, cy: CGFloat
        let rgb: UInt32

        init(_ rx: CGFloat, _ ry: CGFloat, _ cx: CGFloat, _ cy: CGFloat, _ rgb: UInt32) {
            (self.rx, self.ry, self.cx, self.cy, self.rgb) = (rx, ry, cx, cy, rgb)
        }

        var color: Color {
            Color(.sRGB, red: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255,
                  blue: Double(rgb & 0xff) / 255)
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
    /// Border Beam derives the inner glow's blobs from the border's: 0.9 the
    /// size at 0.45 alpha.
    static let innerScale: CGFloat = 0.9
    static let innerAlpha = 0.45
    /// About the widest reply bubble on the iPhone. Border Beam sizes its
    /// blobs in points, so on a Mac reply several times wider they covered
    /// little of the border and it read as a plain grey outline; wider than
    /// this, the blobs stretch sideways with the bubble. At or below it the
    /// beam is the iPhone's exactly.
    static let referenceWidth: CGFloat = 320

    /// How far the blobs stretch sideways on a bubble `width` wide.
    static func horizontalStretch(width: CGFloat) -> CGFloat {
        max(1, width / referenceWidth)
    }

    enum Mode: Equatable {
        case hidden, still, moving
    }

    static func mode(active: Bool, reduceMotion: Bool) -> Mode {
        guard active else { return .hidden }
        return reduceMotion ? .still : .moving
    }

    /// How strongly the glow swells at `position` round the border (0 to 1)
    /// at `time`, from 0 to 1: the iPhone's two opposite swells and a ripple.
    static func swell(at position: Double, time: Double) -> Double {
        let angle = 2 * Double.pi * position
        let phase = 2 * Double.pi * time / lap
        let wave = 0.55 * sin(angle - phase)
            + 0.3 * sin(2 * angle + 0.62 * phase + 1.3)
            + 0.15 * sin(5 * angle - 1.7 * phase + 0.4)
        let t = min(1, max(0, (wave + 0.85) / 1.7))
        return t * t * (3 - 2 * t)
    }

    /// A layer's opacity where the swell is `swell`: never below the floor.
    static func window(swell: Double) -> Double {
        windowFloor + (1 - windowFloor) * swell
    }
}

extension View {
    /// The playback beam round this view's rounded border while `active`,
    /// fading in and out. Only the moving beam runs a timeline.
    func agentChatPlaybackBeam(active: Bool, cornerRadius: CGFloat) -> some View {
        modifier(AgentChatPlaybackBeamModifier(active: active, cornerRadius: cornerRadius))
    }
}

private struct AgentChatPlaybackBeamModifier: ViewModifier {
    let active: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                switch AgentChatPlaybackBeam.mode(active: active, reduceMotion: reduceMotion) {
                case .hidden:
                    EmptyView()
                case .still:
                    AgentChatBeamLayers(cornerRadius: cornerRadius, time: 0)
                        .transition(.opacity)
                case .moving:
                    TimelineView(.animation(minimumInterval: 1 / AgentChatPlaybackBeam.fps)) { timeline in
                        AgentChatBeamLayers(cornerRadius: cornerRadius,
                                            time: timeline.date.timeIntervalSinceReferenceDate)
                    }
                    .transition(.opacity)
                }
            }
            .animation(AgentChatPlaybackBeam.fade, value: active)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Border Beam's three layers in its order: inner glow, stroke, then the
/// blurred bloom on top.
private struct AgentChatBeamLayers: View {
    typealias Beam = AgentChatPlaybackBeam
    let cornerRadius: CGFloat
    let time: Double

    var body: some View {
        ZStack {
            Canvas { context, size in inner(&context, size: size) }
            Canvas { context, size in stroke(&context, size: size) }
            Canvas { context, size in bloom(&context, size: size) }
                .blur(radius: Beam.bloomBlur)
        }
    }

    // MARK: Layers

    /// The inner glow: the whole rounded rect, its blobs and inset white
    /// shadow fading out `innerFade` points in from the edge.
    private func inner(_ context: inout GraphicsContext, size: CGSize) {
        context.opacity = Beam.innerOpacity
        context.clip(to: rounded(CGRect(origin: .zero, size: size), radius: cornerRadius))
        context.clipToLayer { mask in swellStrips(&mask, size: size) { Beam.window(swell: $0) } }
        context.clipToLayer { mask in
            rings(&mask, size: size, depth: Beam.innerFade) { Double(1 - $0 / Beam.innerFade) }
        }
        blobs(&context, size: size, scale: Beam.innerScale, alpha: Beam.innerAlpha)
        // The inset white shadow, strongest at the border.
        rings(&context, size: size, depth: Beam.innerShadow.blur + 1) { inside in
            let fall = Double(max(0, 1 - inside / (Beam.innerShadow.blur + 1)))
            return Beam.innerShadow.alpha * fall * fall
        }
    }

    /// The 1 pt stroke: the blobs under a white highlight at the swell's height.
    private func stroke(_ context: inout GraphicsContext, size: CGSize) {
        context.opacity = Beam.strokeOpacity
        context.clip(to: ring(size), style: FillStyle(eoFill: true))
        context.clipToLayer { mask in swellStrips(&mask, size: size) { Beam.window(swell: $0) } }
        blobs(&context, size: size, scale: 1, alpha: 1)
        swellStrips(&context, size: size) { Beam.strokeHighlight * $0 * $0 }
    }

    /// The bloom ring: the white highlight alone, blurred by the view.
    private func bloom(_ context: inout GraphicsContext, size: CGSize) {
        context.opacity = Beam.bloomOpacity
        context.clip(to: ring(size), style: FillStyle(eoFill: true))
        swellStrips(&context, size: size) { Beam.bloomHighlight * $0 * $0 * Beam.window(swell: $0) }
    }

    // MARK: Drawing

    private func rounded(_ rect: CGRect, radius: CGFloat) -> Path {
        Path(roundedRect: rect, cornerRadius: max(0, radius), style: .continuous)
    }

    private func ring(_ size: CGSize) -> Path {
        let rect = CGRect(origin: .zero, size: size)
        var path = rounded(rect, radius: cornerRadius)
        path.addPath(rounded(rect.insetBy(dx: Beam.borderWidth, dy: Beam.borderWidth),
                             radius: cornerRadius - Beam.borderWidth))
        return path
    }

    /// The colour blobs, the first on top: each an ellipse whose alpha falls
    /// linearly from its centre to its edge, as the shader's.
    private func blobs(_ context: inout GraphicsContext, size: CGSize, scale: CGFloat, alpha: Double) {
        let stretch = Beam.horizontalStretch(width: size.width)
        for blob in Beam.blobs.reversed() {
            let rx = (scale == 1 ? blob.rx : (blob.rx * scale).rounded()) * stretch
            let ry = scale == 1 ? blob.ry : (blob.ry * scale).rounded()
            var layer = context
            layer.translateBy(x: blob.cx * size.width, y: blob.cy * size.height)
            layer.scaleBy(x: max(rx, 0.001), y: max(ry, 0.001))
            layer.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                       with: .radialGradient(Gradient(colors: [blob.color.opacity(alpha), blob.color.opacity(0)]),
                                             center: .zero, startRadius: 0, endRadius: 1))
        }
    }

    /// Concentric one-point rings from the edge inward, `depth` deep, each
    /// filled white at `alpha(distance in)`.
    private func rings(_ context: inout GraphicsContext, size: CGSize, depth: CGFloat,
                       alpha: (CGFloat) -> Double) {
        let rect = CGRect(origin: .zero, size: size)
        var inset: CGFloat = 0
        while inset < depth, inset * 2 < min(size.width, size.height) {
            var band = rounded(rect.insetBy(dx: inset, dy: inset), radius: cornerRadius - inset)
            band.addPath(rounded(rect.insetBy(dx: inset + 1, dy: inset + 1), radius: cornerRadius - inset - 1))
            let value = alpha(inset + 0.5)
            if value > 0 {
                context.fill(band, with: .color(.white.opacity(min(1, value))), style: FillStyle(eoFill: true))
            }
            inset += 1
        }
    }

    /// Thin strips along the border, each filled white at `alpha(swell)` for
    /// the swell at its place round the border. Each edge owns the points
    /// nearest it, so the corners split on their diagonals, as the shader's
    /// `borderPosition` does.
    private func swellStrips(_ context: inout GraphicsContext, size: CGSize, alpha: (Double) -> Double) {
        let w = size.width, h = size.height
        guard w > 0, h > 0 else { return }
        let perimeter = Double(2 * (w + h))
        let depth = min(Self.stripDepth, w / 2, h / 2)
        let step = Self.stripStep
        func strips(along length: CGFloat, zone: Path, strip: (CGFloat, CGFloat) -> CGRect,
                    position: (CGFloat) -> CGFloat) {
            var edge = context
            edge.clip(to: zone)
            var start: CGFloat = 0
            while start < length {
                let end = min(length, start + step)
                let value = alpha(Beam.swell(at: Double(position((start + end) / 2)) / perimeter, time: time))
                if value > 0 { edge.fill(Path(strip(start, end)), with: .color(.white.opacity(min(1, value)))) }
                start = end
            }
        }
        func zone(_ points: [CGPoint]) -> Path {
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return path
        }
        // Clockwise from the top-left corner: top, right, bottom, left.
        strips(along: w, zone: zone([.zero, CGPoint(x: w, y: 0), CGPoint(x: w - depth, y: depth), CGPoint(x: depth, y: depth)]),
               strip: { CGRect(x: $0, y: 0, width: $1 - $0, height: depth) }, position: { $0 })
        strips(along: h, zone: zone([CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: w - depth, y: h - depth),
                                     CGPoint(x: w - depth, y: depth)]),
               strip: { CGRect(x: w - depth, y: $0, width: depth, height: $1 - $0) }, position: { w + $0 })
        strips(along: w, zone: zone([CGPoint(x: w, y: h), CGPoint(x: 0, y: h), CGPoint(x: depth, y: h - depth),
                                     CGPoint(x: w - depth, y: h - depth)]),
               strip: { CGRect(x: w - $1, y: h - depth, width: $1 - $0, height: depth) }, position: { w + h + $0 })
        strips(along: h, zone: zone([CGPoint(x: 0, y: h), .zero, CGPoint(x: depth, y: depth), CGPoint(x: depth, y: h - depth)]),
               strip: { CGRect(x: 0, y: h - $1, width: depth, height: $1 - $0) }, position: { 2 * w + h + $0 })
    }

    /// The strips reach past the inner glow's fade and shadow.
    static let stripDepth: CGFloat = 10
    /// Whole points, so neighbouring strips meet without seams.
    static let stripStep: CGFloat = 4
}
