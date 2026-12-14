import SwiftUI

/// RR-634: an agent tab's status glyph, as on Relay Remote's agent tabs: the
/// desktop notch's dots (`NotchStatusGlyph`) and motion
/// (`NotchStatusGlyphMotion`) in SwiftUI. Stopped is one grey dot; ready is
/// four still white dots; working spins them; listening pulses orange and
/// playing (or a reply waiting for Play) pulses purple. Reduce Motion holds it still.
struct AgentChatStatusGlyph: View {
    let glyph: AgentChatGlyph
    var size: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let offColor = Color(.sRGB, red: 0x59 / 255, green: 0x60 / 255, blue: 0x69 / 255)
    static let orange = Color(.sRGB, red: 0.949, green: 0.439, blue: 0.047)
    static let purple = Color(.sRGB, red: 0.169, green: 0.067, blue: 0.910)

    /// The notch status whose motion the glyph follows.
    static func notchStatus(_ glyph: AgentChatGlyph) -> NotchSessionStatus {
        switch glyph {
        case .off, .ready: return .notWorking
        case .working: return .working
        case .listening: return .listening
        case .playing: return .playing
        }
    }

    static func notchGlyph(_ glyph: AgentChatGlyph) -> NotchStatusGlyph {
        switch glyph {
        case .off, .ready, .working: return .neutral
        case .listening: return .listening
        case .playing: return .playing
        }
    }

    var body: some View {
        let status = Self.notchStatus(glyph)
        let animates = NotchStatusGlyphMotion.shouldAnimate(status: status, reduceMotion: reduceMotion)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animates)) { timeline in
            let phase = animates ? NotchStatusGlyphMotion.phase(at: timeline.date.timeIntervalSinceReferenceDate) : 0
            Canvas { context, canvas in
                let scale = canvas.width / NotchStatusGlyph.artworkSize.width
                if glyph == .off {
                    let d = 3 * scale
                    context.fill(Path(ellipseIn: CGRect(x: canvas.width / 2 - d / 2, y: canvas.height / 2 - d / 2,
                                                        width: d, height: d)),
                                 with: .color(Self.offColor))
                    return
                }
                for dot in Self.notchGlyph(glyph).dots {
                    let center = NotchStatusGlyphMotion.transformedCenter(for: dot, status: status, phase: phase)
                    let d = dot.diameter * scale
                    context.fill(Path(ellipseIn: CGRect(x: center.x * scale - d / 2, y: center.y * scale - d / 2,
                                                        width: d, height: d)),
                                 with: .color(color(dot.color).opacity(dot.opacity)))
                }
            }
        }
        .frame(width: size, height: size)
        .animation(RelayMotion.hover, value: glyph)
        .accessibilityHidden(true)
    }

    private func color(_ color: NotchStatusDotColor) -> Color {
        switch color {
        case .white: return .white
        case .orange: return Self.orange
        case .blue: return Self.purple
        }
    }
}
