import SwiftUI

/// The beams creep round slowly, each at its own pace, so no two move in
/// step (user, 2026-11-28). The glow reaches only about 10 pt in from the
/// edge.
enum PlaybackBeam {
    /// Seconds a lap: Play's, the reply's and the talk button's.
    static let playLap: Double = 4.6
    static let replyLap: Double = 6.4
    static let talkLap: Double = 5.4
    /// On the dock's small buttons the beam read stronger than round the
    /// reply, so there it runs at half strength (user, 2026-11-28).
    static let buttonStrength: Double = 0.5

    /// How far in from the edge the light may reach, in points.
    static let reach: CGFloat = 10
    /// How much of the border the fading tail covers behind the head, and
    /// the short stretch ahead of it over which the head fades up.
    static let tail: Double = 0.3
    static let lead: Double = 0.04
    /// The light moves slowly, so 30 frames a second is smooth enough.
    static let fps: Double = 30
    static let fade = Animation.easeInOut(duration: 0.4)

    /// The light's two colours: a bright line along the edge and the soft
    /// glow behind it, from the app's state colours.
    struct Palette: Equatable {
        let line: Color
        let glow: Color

        /// The playback glow's purples.
        static let playback = Palette(line: RelayColor.accent2, glow: RelayColor.playing)
        /// The listening glow's oranges.
        static let listening = Palette(line: RelayColor.brand, glow: RelayColor.listening)
    }

    enum Mode: Equatable {
        /// Nothing drawn and no timeline running.
        case hidden
        /// Reduce Motion: a still, even glow all round the border.
        case still
        /// The light travels round the border.
        case travelling
    }

    static func mode(active: Bool, reduceMotion: Bool) -> Mode {
        guard active else { return .hidden }
        return reduceMotion ? .still : .travelling
    }

    /// Where the head is at `time` seconds, from 0 to just under 1 round the
    /// border: once round every `lap` seconds.
    static func head(at time: TimeInterval, lap: Double) -> Double {
        let laps = time / lap
        return laps - laps.rounded(.down)
    }

    /// The trim of `BorderLoop` (the border three times over) from `back`
    /// to `front` laps behind the head (negative is ahead of it). Measuring
    /// from the second lap means a stretch that crosses the border's start
    /// point is still one unbroken piece.
    static func loopTrim(head: Double, back: Double, front: Double) -> (from: CGFloat, to: CGFloat) {
        (CGFloat((1 + head - back) / 3), CGFloat((1 + head - front) / 3))
    }

    /// How bright the light is `behind` laps behind the head, 0 to 1: it
    /// fades up over `lead` to the head, then falls off over the tail by
    /// `falloff` (the higher, the shorter it reads).
    static func brightness(behind: Double, falloff: Double) -> Double {
        if behind < 0 { return max(0, 1 + behind / lead) }
        return pow(max(0, 1 - behind / tail), falloff)
    }
}

extension View {
    /// A soft light in the playback glow's purples that travels round the
    /// view's rounded border, once every `lap` seconds. On the reply the
    /// dock's Play will play and on Play itself, which fade it in and out
    /// together. The reply's lap and Play's differ, so the two run round
    /// independently, never in step (user, 2026-11-28).
    func playbackBeam(active: Bool, cornerRadius: CGFloat, lap: Double = PlaybackBeam.playLap,
                      strength: Double = PlaybackBeam.buttonStrength) -> some View {
        modifier(EdgeLight(palette: .playback, active: active, cornerRadius: cornerRadius,
                           lap: lap, strength: strength))
    }

    /// The same light in the listening glow's oranges: round the talk button
    /// while it is ready to send what the user said (user, 2026-11-28).
    func listeningBeam(active: Bool, cornerRadius: CGFloat) -> some View {
        modifier(EdgeLight(palette: .listening, active: active, cornerRadius: cornerRadius,
                           lap: PlaybackBeam.talkLap, strength: PlaybackBeam.buttonStrength))
    }
}

/// Draws the light over the view while `active`; fades it in and out. Only
/// the travelling light runs a timeline, and only while it shows.
private struct EdgeLight: ViewModifier {
    let palette: PlaybackBeam.Palette
    let active: Bool
    let cornerRadius: CGFloat
    let lap: Double
    let strength: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                switch PlaybackBeam.mode(active: active, reduceMotion: reduceMotion) {
                case .hidden:
                    EmptyView()
                case .still:
                    EdgeLightBand(palette: palette, cornerRadius: cornerRadius, head: nil)
                        .transition(.opacity)
                case .travelling:
                    TimelineView(.animation(minimumInterval: 1 / PlaybackBeam.fps)) { timeline in
                        EdgeLightBand(palette: palette, cornerRadius: cornerRadius,
                                      head: PlaybackBeam.head(at: timeline.date.timeIntervalSinceReferenceDate,
                                                              lap: lap))
                    }
                    .transition(.opacity)
                }
            }
            .opacity(strength)
            .animation(PlaybackBeam.fade, value: active)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The light itself, kept to a band `PlaybackBeam.reach` wide inside the
/// border: a head with a tail that fades behind it, or with no head an even
/// glow all round.
private struct EdgeLightBand: View {
    let palette: PlaybackBeam.Palette
    let cornerRadius: CGFloat
    let head: Double?

    /// The light is drawn in slices from just ahead of the head to the end
    /// of its tail, each as bright as its middle; the blur smooths the steps.
    private static let slices = 16

    var body: some View {
        ZStack {
            trail(palette.glow, width: 8, falloff: 1.6).blur(radius: 4).opacity(0.75)
            trail(palette.line, width: 1.5, falloff: 3).blur(radius: 0.6)
        }
        .mask {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(lineWidth: PlaybackBeam.reach)
        }
    }

    /// The light in one colour, its brightness falling off behind the head
    /// by `falloff` (`PlaybackBeam.brightness`).
    @ViewBuilder
    private func trail(_ color: Color, width: CGFloat, falloff: Double) -> some View {
        let loop = BorderLoop(cornerRadius: cornerRadius)
        if let head {
            ZStack {
                ForEach(0..<Self.slices, id: \.self) { slice in
                    let span = (PlaybackBeam.lead + PlaybackBeam.tail) / Double(Self.slices)
                    let front = -PlaybackBeam.lead + Double(slice) * span
                    let trim = PlaybackBeam.loopTrim(head: head, back: front + span, front: front)
                    loop.trim(from: trim.from, to: trim.to)
                        .stroke(color, lineWidth: width)
                        .opacity(PlaybackBeam.brightness(behind: front + span / 2, falloff: falloff))
                }
            }
            .compositingGroup()
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(color, lineWidth: width)
                .opacity(0.4)
        }
    }
}

/// The view's rounded border traced three times, end to end, so
/// `PlaybackBeam.loopTrim` can trim a stretch across the start point without
/// splitting it.
private struct BorderLoop: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let lap = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect)
        var path = lap
        path.addPath(lap)
        path.addPath(lap)
        return path
    }
}
