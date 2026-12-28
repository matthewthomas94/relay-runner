import SwiftUI

// The Workspace tab's grouped list of cards, shared with the Notetaker tab (RR-670).

/// A group's name with its count.
struct CardGroupHeading: View {
    let title: String
    let count: Int

    var body: some View {
        (Text(title).font(RelayTextStyle.section.font).foregroundStyle(RelayColor.neutral10)
            + Text("  \(count)").font(RelayTextStyle.body.font).foregroundStyle(RelayColor.neutral7))
    }
}

/// A row that can be tapped: plain, and a little dimmer while pressed.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Rectangle())
            .relayPressed(configuration.isPressed)
    }
}

/// One small line, a title that wraps, and a line and a button under it when
/// there are any.
struct ListCard: View {
    let eyebrow: String
    let title: String
    var detail: String?
    var action: RelayBanner.Action?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(eyebrow)
                    .relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                Text(title)
                    .relayTextStyle(.cardTitle).foregroundStyle(RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            if let action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.relaySecondary)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        // Panel glass, so the state glow behind the list shows faintly
        // through it (user, 2026-11-28).
        .background {
            RelayGlassBackground(glass: .panel, shape: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .accessibilityElement(children: .contain)
    }
}

/// The list's scroll view: faded at its top, and dimmed while the Mac is
/// unreachable.
struct CardListSurface: ViewModifier {
    let dimmed: Bool

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.hidden)
            // The list fades out at its top edge, as the Agents chat does. Cards
            // pass straight under the project tabs' glass (user, 2026-11-27).
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: AgentChatFeed.topFade)
                    Rectangle().fill(.black)
                }
                // The mask reaches under the bars, so the list shows through
                // their glass instead of stopping at their edge.
                .ignoresSafeArea(edges: .bottom)
            }
            .opacity(dimmed ? 0.3 : 1)
            .animation(RelayMotion.enter, value: dimmed)
    }
}
