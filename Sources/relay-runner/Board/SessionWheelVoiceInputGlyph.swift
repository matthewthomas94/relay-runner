import SwiftUI

/// The voice input tile's icon: a microphone for Voice, a camera for
/// TrueWhisper, and a person speaking for Both. It is orange once voice input is in
/// it and white until then, and icons swap as Keep Awake's do.
struct SessionWheelVoiceInputGlyph: View {
    let state: SessionWheelVoiceInput
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The speaking person has more parts, so it is drawn larger.
    static let personScale: CGFloat = 1.25

    var body: some View {
        ZStack {
            icon
                .foregroundStyle(state.isInEffect ? ProgramBoardStyle.activeTrayOrange : ProgramBoardStyle.primaryText)
                .id(state.symbol?.rawValue ?? state.shown.rawValue)
                .transition(SessionWheelKeepAwakeGlyph.swap(reduceMotion: reduceMotion))
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: state)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var icon: some View {
        if let symbol = state.symbol {
            LucideImage(symbol, size: size)
        } else {
            switch state.shown {
            case .voice: LucideImage(.mic, size: size)
            case .trueWhisper: LucideImage(.video, size: size)
            case .both:
                SessionWheelSpeakingPersonShape()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: size * Self.personScale, height: size * Self.personScale)
            }
        }
    }
}

/// A person with two sound waves, drawn for the app in the bundled icons'
/// 24×24 viewBox and outline style: Rune Icons has none.
struct SessionWheelSpeakingPersonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 5.25, y: 3.75, width: 7, height: 8))
        // Shoulders, closed along the bottom.
        path.move(to: CGPoint(x: 1.25, y: 20))
        path.addCurve(to: CGPoint(x: 8.75, y: 15), control1: CGPoint(x: 1.25, y: 17.5), control2: CGPoint(x: 4.5, y: 15))
        path.addCurve(to: CGPoint(x: 16.25, y: 20), control1: CGPoint(x: 13, y: 15), control2: CGPoint(x: 16.25, y: 17.5))
        path.addQuadCurve(to: CGPoint(x: 15, y: 21.25), control: CGPoint(x: 16.25, y: 21.25))
        path.addLine(to: CGPoint(x: 2.5, y: 21.25))
        path.addQuadCurve(to: CGPoint(x: 1.25, y: 20), control: CGPoint(x: 1.25, y: 21.25))
        path.closeSubpath()
        path.move(to: CGPoint(x: 16.5, y: 5))
        path.addQuadCurve(to: CGPoint(x: 16.5, y: 11), control: CGPoint(x: 18.25, y: 8))
        path.move(to: CGPoint(x: 20, y: 2.5))
        path.addQuadCurve(to: CGPoint(x: 20, y: 13.5), control: CGPoint(x: 24, y: 8))
        return path.applying(LucideShape.viewBoxTransform(into: rect))
    }
}
