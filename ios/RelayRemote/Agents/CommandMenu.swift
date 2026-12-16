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
    static let visibleRows: CGFloat = 4

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commands, id: \.invocation) { command in
                    Button { pick(command) } label: { row(command) }
                    .buttonStyle(.relayPlain)
                    .accessibilityLabel(command.invocation)
                    .accessibilityValue(command.detail)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: Self.rowHeight * min(CGFloat(commands.count), Self.visibleRows))
        .modifier(FieldSurface(stroke: AgentDock.sendFill))
        .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands")
    }

    private func row(_ command: CommandEntry) -> some View {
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
        .padding(.horizontal, 14)
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
    }
}
