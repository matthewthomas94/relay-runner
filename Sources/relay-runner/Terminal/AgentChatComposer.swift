import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// RR-633: the chat's text box (Figma "Chat / B" and "B2"): its sizes, how it
/// grows, and when its buttons are on.
enum AgentChatComposerLayout {
    static let padding: CGFloat = 6
    static let cornerRadius: CGFloat = 12
    /// Between the text and the buttons on either side of it.
    static let textSpacing: CGFloat = 16
    /// Between the mic and Send.
    static let actionSpacing: CGFloat = 6
    static let fontSize: CGFloat = 15

    static var font: Font { AppTypography.font(.field, size: fontSize) }

    /// One line of the box's text. Figma sets 15 pt at 1.4 (21 pt); the Mac's
    /// text field lays lines out at the font's own height and has no line
    /// spacing to add, so the box grows by that instead.
    static let lineHeight: CGFloat = {
        let base = AppTypography.appKitFont(.field)
        let font = NSFont(descriptor: base.fontDescriptor, size: fontSize) ?? base
        return NSLayoutManager().defaultLineHeight(for: font)
    }()

    /// The text sits this far inside the 36 pt button row, so one line is
    /// centred on the buttons and the box is 48 pt tall.
    static var textTopInset: CGFloat { ((SecondaryIconButtonStyle.size - lineHeight) / 2).rounded(.up) }
    static var textBottomInset: CGFloat { SecondaryIconButtonStyle.size - lineHeight - textTopInset }

    /// How many lines show: the box grows to `composerMaxLines`, then scrolls.
    static func visibleLines(_ lines: Int) -> Int {
        min(max(lines, 1), AgentChatLayout.composerMaxLines)
    }

    static func scrolls(_ lines: Int) -> Bool { lines > AgentChatLayout.composerMaxLines }

    /// The box's height for `lines` lines of text and no files: 48 pt for one.
    /// It grows upward, its bottom fixed at the bottom of the chat pane.
    static func boxHeight(lines: Int) -> CGFloat {
        let text = CGFloat(visibleLines(lines)) * lineHeight + textTopInset + textBottomInset
        return 2 * padding + max(SecondaryIconButtonStyle.size, text)
    }

    /// Send is on once there is text or a file to send.
    static func canSend(canMessage: Bool, draft: String, attachmentCount: Int) -> Bool {
        canMessage && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachmentCount > 0)
    }

    /// Why the mic is off, or nil when it can be tapped. A dictation in
    /// progress can always be stopped.
    static func micUnavailableReason(canMessage: Bool, agentName: String, dictating: Bool,
                                     availability: AgentChatDictationAvailability) -> String? {
        if dictating { return nil }
        if !canMessage { return "\(agentName) is not ready for a message." }
        return availability.reason
    }

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }
}

/// Figma 05: "Listening" in orange, then a level wave, left of Mic off. The
/// wave follows the microphone the way Relay Remote's `TalkingWave` does;
/// silence and Reduce Motion leave it resting. Only this view reads the level,
/// so the rest of the box is not redrawn as it moves.
struct AgentChatListeningIndicator: View {
    let model: AgentChatModel

    static let color = Color(red: 0xf2 / 255, green: 0x70 / 255, blue: 0x0c / 255)

    var body: some View {
        HStack(spacing: 6) {
            Text("Listening")
                .font(AppTypography.font(.label, size: 13))
                .foregroundStyle(Self.color)
            AgentChatListeningWave(level: model.dictationLevel)
        }
        .frame(height: SecondaryIconButtonStyle.size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
    }
}

struct AgentChatListeningWave: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each bar's resting height (Figma 05), and how far it reaches at full level.
    static let bars: [CGFloat] = [6, 12, 18, 10, 14, 7, 4]
    private static let reach: [CGFloat] = [0.5, 0.75, 1, 0.85, 0.95, 0.7, 0.5]
    private static let height: CGFloat = 20

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(Array(Self.bars.enumerated()), id: \.offset) { index, rest in
                    RoundedRectangle(cornerRadius: 1.5)
                        .frame(width: 3, height: barHeight(index, rest: rest, time: time))
                }
            }
            .frame(height: Self.height)
        }
        .foregroundStyle(AgentChatListeningIndicator.color)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
        .accessibilityHidden(true)
    }

    private func barHeight(_ index: Int, rest: CGFloat, time: TimeInterval) -> CGFloat {
        guard !reduceMotion, level > 0.02 else { return rest }
        let shimmer = 0.85 + 0.15 * CGFloat(sin(time * 9 + Double(index) * 1.7))
        let voiced = 4 + (Self.height - 4) * CGFloat(level) * Self.reach[index] * shimmer
        return min(Self.height, max(rest * 0.5, voiced))
    }
}
