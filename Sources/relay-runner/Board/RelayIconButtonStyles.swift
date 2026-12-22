import SwiftUI

/// RR-633: "Button / Secondary icon", the permanent style for secondary icon
/// buttons (user, 2026-12-14), as Relay Remote's `RelayButtonStyle(.secondary)`
/// draws it: a 36 pt square, radius 10, #171a1e at 75% with a 1 pt lit rim,
/// and an 18 pt icon in neutral 10. Pressed, the fill lifts to #212529 and the
/// button settles to 97%; disabled, it fades to 35% (Figma "Mic disabled").
struct SecondaryIconButtonStyle: ButtonStyle {
    static let size: CGFloat = 36
    static let cornerRadius: CGFloat = 10
    static let iconSize: CGFloat = 18
    static let fill = GraphicalTheme.neutral3.opacity(0.75)
    static let pressedFill = GraphicalTheme.neutral4.opacity(0.75)
    static let disabledOpacity = 0.35
    static let pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        SecondaryIconButtonFace(isPressed: configuration.isPressed) { configuration.label }
    }
}

/// The secondary icon button's face, pressed or not; `SecondaryIconButtonStyle` draws it.
struct SecondaryIconButtonFace<Label: View>: View {
    let isPressed: Bool
    @ViewBuilder let label: Label
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SecondaryIconButtonStyle.cornerRadius, style: .continuous)
        let pressed = isPressed && isEnabled
        label
            .foregroundStyle(GraphicalTheme.neutral10)
            .frame(width: SecondaryIconButtonStyle.size, height: SecondaryIconButtonStyle.size)
            .background(shape.fill(pressed ? SecondaryIconButtonStyle.pressedFill : SecondaryIconButtonStyle.fill))
            .overlay(RelayLitRim(shape: shape))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : SecondaryIconButtonStyle.disabledOpacity)
            .scaleEffect(pressed && !reduceMotion ? SecondaryIconButtonStyle.pressedScale : 1)
            .animation(reduceMotion ? nil : RelayMotion.hover, value: pressed)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isEnabled)
    }
}

/// "Button / Send": a 36 pt solid white square, radius 10, with a black
/// arrow-up. Dimmed like a secondary button while there is nothing to send;
/// pressed, it greys to #d9d9d9 as the iPhone's primary button does.
struct SendIconButtonStyle: ButtonStyle {
    static let pressedFill = Color(red: 0xd9 / 255, green: 0xd9 / 255, blue: 0xd9 / 255)

    func makeBody(configuration: Configuration) -> some View {
        SendIconButtonFace(isPressed: configuration.isPressed) { configuration.label }
    }
}

/// The Send button's face, pressed or not; `SendIconButtonStyle` draws it.
struct SendIconButtonFace<Label: View>: View {
    let isPressed: Bool
    @ViewBuilder let label: Label
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SecondaryIconButtonStyle.cornerRadius, style: .continuous)
        let pressed = isPressed && isEnabled
        label
            .foregroundStyle(GraphicalTheme.neutral1)
            .frame(width: SecondaryIconButtonStyle.size, height: SecondaryIconButtonStyle.size)
            .background(shape.fill(pressed ? SendIconButtonStyle.pressedFill : GraphicalTheme.neutral10))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : SecondaryIconButtonStyle.disabledOpacity)
            .scaleEffect(pressed && !reduceMotion ? SecondaryIconButtonStyle.pressedScale : 1)
            .animation(reduceMotion ? nil : RelayMotion.hover, value: pressed)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isEnabled)
            // Its place in the text box is not part of the change: sending a
            // long message shortens the box, and the button would fly up into it.
            .geometryGroup()
    }
}

extension ButtonStyle where Self == SecondaryIconButtonStyle {
    static var secondaryIcon: SecondaryIconButtonStyle { SecondaryIconButtonStyle() }
}

extension ButtonStyle where Self == SendIconButtonStyle {
    static var sendIcon: SendIconButtonStyle { SendIconButtonStyle() }
}

/// Figma's Glass light on a control's edge, as Relay Remote's `RelayGlassRim`
/// draws it: a 1 pt rim lit along the top, fading down the sides and catching
/// faintly along the bottom. `light` is Figma's light intensity.
struct RelayLitRim<S: InsettableShape>: View {
    let shape: S
    var light: Double = 0.8

    var body: some View {
        shape.strokeBorder(
            LinearGradient(stops: [.init(color: .white.opacity(0.32 * light), location: 0),
                                   .init(color: .white.opacity(0.06 * light), location: 0.4),
                                   .init(color: .white.opacity(0.04 * light), location: 0.6),
                                   .init(color: .white.opacity(0.16 * light), location: 1)],
                           startPoint: .top, endPoint: .bottom),
            lineWidth: 1)
        .allowsHitTesting(false)
    }
}
