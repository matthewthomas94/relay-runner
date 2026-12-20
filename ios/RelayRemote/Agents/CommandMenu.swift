import RelayRemoteProtocol
import SwiftUI

/// The word being typed that names a command, as the Mac's chat reads it:
/// `/` only as the message's first word, `$` as any word (a Codex skill).
/// The Mac lists `$` skills only for Codex agents, so `$` matches nothing
/// for Claude (user, 2026-12-16).
struct CommandQuery: Equatable {
    let trigger: String
    let prefix: String
    /// Where the word starts in the draft.
    let start: String.Index

    init?(draft: String) {
        let wordStart = draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) } ?? draft.startIndex
        guard wordStart < draft.endIndex else { return nil }
        let trigger = draft[wordStart]
        switch trigger {
        case "/": guard wordStart == draft.startIndex else { return nil }
        case "$": break
        default: return nil
        }
        self.trigger = String(trigger)
        prefix = String(draft[draft.index(after: wordStart)...])
        start = wordStart
    }

    /// The draft with the word replaced by `command` and a space after it.
    func complete(_ draft: String, with command: CommandEntry) -> String {
        String(draft[..<start]) + command.invocation + " "
    }

    /// Those whose name starts with the prefix, then those containing it, as
    /// on the Mac.
    func matches(in commands: [CommandEntry], limit: Int = 8) -> [CommandEntry] {
        let prefix = prefix.lowercased()
        let candidates = commands.filter { $0.trigger == trigger }
        guard !prefix.isEmpty else { return Array(candidates.prefix(limit)) }
        let starting = candidates.filter { $0.name.lowercased().hasPrefix(prefix) }
        let containing = candidates.filter {
            !$0.name.lowercased().hasPrefix(prefix) && $0.name.lowercased().contains(prefix)
        }
        return Array((starting + containing).prefix(limit))
    }
}

/// Where the menu's commands come from: the Mac's list for an agent, and how
/// to ask for it.
struct CommandSource {
    var commands: (String) -> [CommandEntry]? = { _ in nil }
    var request: (String) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var commandSource = CommandSource()
}

/// The commands and skills matching what is typed after `/` or `$`, at the
/// top of the dock as the Mac's chat lists them over its text box. A tap
/// puts the command in the box; the list scrolls past four rows.
struct CommandMenu: View {
    let commands: [CommandEntry]
    let pick: (CommandEntry) -> Void

    static let rowHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 4
    static let inset: CGFloat = 6
    static let visibleRows: CGFloat = 4

    /// Four rows and their gaps, or fewer when fewer match.
    private var listHeight: CGFloat {
        let rows = min(CGFloat(commands.count), Self.visibleRows)
        return rows * Self.rowHeight + max(rows - 1, 0) * Self.rowSpacing + Self.inset * 2
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(Array(commands.enumerated()), id: \.element.invocation) { index, command in
                    Button { pick(command) } label: { row(command, highlighted: index == 0) }
                    .buttonStyle(.relayPlain)
                    .accessibilityLabel(command.invocation)
                    .accessibilityValue(command.detail)
                }
            }
            .padding(Self.inset)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: listHeight)
        .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.panelRadius, style: .continuous))
        // The question card's liquid glass (user, 2026-12-19).
        .modifier(FeedGlass())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands")
    }

    /// Plain rows, the top match filled, as the Mac's menu and the slash
    /// command sheets draw them (Figma "Slash command menus" 01).
    private func row(_ command: CommandEntry, highlighted: Bool) -> some View {
        HStack(spacing: 10) {
            Text(command.invocation)
                .relayTextStyle(.subtitle)
                .foregroundStyle(RelayColor.neutral10)
                .lineLimit(1)
                .layoutPriority(1)
            Text(command.detail)
                .relayTextStyle(.caption)
                .foregroundStyle(RelayColor.neutral7)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(RelayColor.neutral4.opacity(highlighted ? 0.65 : 0)))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
