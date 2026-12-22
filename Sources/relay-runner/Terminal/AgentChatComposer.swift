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

/// RR-633's text box (Figma "Chat / B"), shared by the Agents chat and, since
/// RR-639, the Notetaker's chats: anything `leading` puts on the left (the
/// Agents chat's paperclip), `above` the text (its files), the text, then
/// `accessory` (its playback control), the mic and Send on the box's bottom
/// line as the text grows upward. Return sends; Shift-Return adds a line.
struct AgentChatTextBox<Leading: View, Above: View, Accessory: View>: View {
    @Binding var draft: String
    let placeholder: String
    let accessibilityLabel: String
    var isEnabled = true
    /// Extra room before the text, for a box with nothing leading it.
    var textLeadingInset: CGFloat = 0
    let canSend: Bool
    let isDictating: Bool
    /// Why the mic is off, or nil when it can be tapped.
    let micUnavailableReason: String?
    /// The model whose level the listening wave follows.
    let dictationModel: AgentChatModel?
    let focused: FocusState<Bool>.Binding
    let send: () -> Void
    /// The mic: starts dictation at the cursor (nil for the end), or stops it.
    let toggleMic: (NSRange?) -> Void
    let stopDictation: () -> Void
    /// A key typed in the box, before the box takes it; true when handled.
    var keyPress: (String) -> Bool = { _ in false }
    /// Up, Down, Left, Right, Tab (with or without Shift), Return or
    /// Escape, before the box takes it; true when handled.
    var commandKey: (KeyEquivalent, EventModifiers) -> Bool = { _, _ in false }
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var above: () -> Above
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .bottom, spacing: AgentChatComposerLayout.textSpacing) {
            leading()
            VStack(alignment: .leading, spacing: 10) {
                above()
                field
            }
            .padding(.leading, textLeadingInset)
            .padding(.top, AgentChatComposerLayout.textTopInset)
            .padding(.bottom, AgentChatComposerLayout.textBottomInset)
            .frame(maxWidth: .infinity, minHeight: SecondaryIconButtonStyle.size, alignment: .leading)
            actions
        }
        .padding(AgentChatComposerLayout.padding)
        .background(
            RoundedRectangle(cornerRadius: AgentChatComposerLayout.cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AgentChatComposerLayout.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(focused.wrappedValue ? 0.16 : 0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .animation(RelayMotion.hover, value: focused.wrappedValue)
    }

    private static var backTab: KeyEquivalent { KeyEquivalent("\u{19}") }

    private var field: some View {
        TextField(placeholder, text: $draft, prompt: Text(""), axis: .vertical)
            .appPlaceholder(placeholder, when: draft.isEmpty)
            .textFieldStyle(.plain)
            .font(AgentChatComposerLayout.font)
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .lineLimit(1...AgentChatLayout.composerMaxLines)
            .focused(focused)
            .disabled(!isEnabled)
            .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                keyPress(press.characters) ? .handled : .ignored
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .tab, Self.backTab],
                        phases: .down) { press in
                // Shift-Tab arrives as the back-tab character.
                let key = press.key == Self.backTab ? KeyEquivalent.tab : press.key
                let modifiers = press.key == Self.backTab ? press.modifiers.union(.shift) : press.modifiers
                return commandKey(key, modifiers) ? .handled : .ignored
            }
            .onKeyPress(.return, phases: .down) { press in
                if !press.modifiers.contains(.shift), commandKey(.return, press.modifiers) { return .handled }
                switch NoteChatReturnKeyAction.action(shift: press.modifiers.contains(.shift)) {
                case .send: send()
                case .insertNewline: draft += "\n"
                }
                return .handled
            }
            .onKeyPress(.escape) {
                if commandKey(.escape, []) { return .handled }
                // Esc while dictating stops it; the words stay in the box.
                guard isDictating else { return .ignored }
                stopDictation()
                return .handled
            }
            .accessibilityLabel(accessibilityLabel)
    }

    private var actions: some View {
        HStack(spacing: AgentChatComposerLayout.actionSpacing) {
            if isDictating, let dictationModel {
                AgentChatListeningIndicator(model: dictationModel)
                    .transition(.relayElement)
            }
            accessory()
            micButton
            Button { send() } label: {
                LucideImage(.arrowUp, size: SecondaryIconButtonStyle.iconSize)
            }
            .buttonStyle(.sendIcon)
            .disabled(!canSend)
            .notchHint("Send")
            .accessibilityLabel("Send")
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isDictating)
    }

    /// Tap to talk: Relay's speech-to-text fills the box, never sends.
    private var micButton: some View {
        Button {
            toggleMic(selection())
            focused.wrappedValue = true
        } label: {
            RelaySwap(isDictating) { dictating in
                LucideImage(dictating ? .micOff : .mic, size: SecondaryIconButtonStyle.iconSize)
            }
        }
        .buttonStyle(.secondaryIcon)
        .disabled(micUnavailableReason != nil)
        // A disabled button takes no hover, so its container says why.
        .padding(0.5)
        .contentShape(Rectangle())
        .notchHint(micUnavailableReason == nil ? (isDictating ? "Stop dictating" : "Tap to talk") : "Mic unavailable")
        .accessibilityLabel(isDictating ? "Stop dictating" : "Tap to talk")
        .accessibilityHint(micUnavailableReason ?? "")
    }

    /// Where the cursor is in the text box, as a UTF-16 range of the draft;
    /// nil (the end) when the box does not have the keyboard.
    private func selection() -> NSRange? {
        guard focused.wrappedValue, let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
              editor.string == draft else { return nil }
        return editor.selectedRange()
    }
}

/// Command-Z and Shift-Command-Z in the chat's text box. The box keeps its
/// own undo history, not the window's, so the Edit menu's Undo never reaches it.
enum AgentChatUndo {
    /// Undoes or redoes in `editor` when `event` is Command-Z or
    /// Shift-Command-Z; false for any other key.
    @discardableResult
    static func perform(_ event: NSEvent, in editor: NSTextView) -> Bool {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z",
              let undoManager = editor.undoManager else { return false }
        switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case .command:
            if undoManager.canUndo { undoManager.undo() }
        case [.command, .shift]:
            if undoManager.canRedo { undoManager.redo() }
        default:
            return false
        }
        return true
    }
}
