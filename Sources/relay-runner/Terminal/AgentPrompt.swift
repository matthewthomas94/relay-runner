import Foundation

/// RR-636: one read of a provider's terminal: the visible rows, right-trimmed,
/// and where the provider left the cursor.
struct AgentPromptScreen: Equatable {
    struct Position: Equatable {
        var col: Int
        var row: Int
    }

    var rows: [String]
    var cursor: Position
    /// The character ranges of each row drawn in inverse video, which is how
    /// Claude Code marks the question tab that is showing.
    var inverse: [Int: [Range<Int>]]
    /// RR-641: cells drawn bold, as Claude Code draws a panel's title and
    /// its section headers.
    var bold: [Int: [Range<Int>]]
    /// RR-641: cells with a background colour of their own, as Claude Code
    /// marks the panel tab that has the keyboard.
    var filled: [Int: [Range<Int>]]
    /// RR-641: dim or grey text, as Claude Code draws a row's detail, a
    /// note under it, a placeholder and a marker that does not have the
    /// keyboard.
    var muted: [Int: [Range<Int>]]

    init(rows: [String], cursor: Position = Position(col: 0, row: 0), inverse: [Int: [Range<Int>]] = [:],
         bold: [Int: [Range<Int>]] = [:], filled: [Int: [Range<Int>]] = [:], muted: [Int: [Range<Int>]] = [:]) {
        self.rows = rows.map { String($0.reversed().drop(while: { $0 == " " }).reversed()) }
        self.cursor = cursor
        self.inverse = inverse
        self.bold = bold
        self.filled = filled
        self.muted = muted
    }

    /// Whether the cell at `col` of `row` is in one of `runs`.
    static func covers(_ runs: [Int: [Range<Int>]], row: Int, col: Int) -> Bool {
        runs[row]?.contains { $0.contains(col) } == true
    }

    /// A screen written as text, one row per line.
    init(text: String, cursor: Position = Position(col: 0, row: 0)) {
        self.init(rows: text.components(separatedBy: "\n"), cursor: cursor)
    }
}

/// RR-636: a decision the provider is waiting on, read from its own screen,
/// that the chat can show as a card and answer with the keys the person
/// would press. Only the prompts recorded from each provider are read; any
/// other screen is nil and the chat keeps its "needs you in the terminal"
/// banner.
struct AgentPrompt: Equatable {
    enum Kind: Equatable {
        case permission(AgentPermissionPrompt)
        case question(AgentQuestionPrompt)
        /// Any other list the TUI asks the person to pick from, such as
        /// the folder-trust check.
        case picker(AgentPickerPrompt)
        /// RR-641: a Claude Code panel or menu, such as `/mcp`, `/model` or
        /// `/status`, that the chat drives as a live card; RR-643: Codex's
        /// slash-command views, such as `/model` or `/permissions`, too.
        case panel(AgentPanel)
    }

    let style: RelayPromptLayout.Style
    let kind: Kind
    /// What stays the same while this prompt is on screen, whatever is
    /// highlighted or typed in it. A different value is a different prompt.
    let fingerprint: String

    var permission: AgentPermissionPrompt? {
        if case .permission(let permission) = kind { return permission }
        return nil
    }

    var question: AgentQuestionPrompt? {
        if case .question(let question) = kind { return question }
        return nil
    }

    /// The list to pick from: a picker's, or a panel's that is one list.
    var picker: AgentPickerPrompt? {
        if case .picker(let picker) = kind { return picker }
        if case .panel(let panel) = kind { return panel.picker }
        return nil
    }

    var panel: AgentPanel? {
        if case .panel(let panel) = kind { return panel }
        return nil
    }

    /// The prompt on `screen`, or nil when it shows none the chat can read.
    static func parse(_ screen: AgentPromptScreen, style: RelayPromptLayout.Style) -> AgentPrompt? {
        switch style {
        case .claude:
            return ClaudePromptReader(screen: screen).prompt()
                ?? AgentPanelReader.reading(screen).panel().map {
                    AgentPrompt(style: .claude, kind: .panel($0), fingerprint: AgentPanel.fingerprint)
                }
                ?? AgentPickerReader(screen: screen, marker: "❯").prompt(style: .claude)
        case .codex:
            return CodexPromptReader(screen: screen).prompt()
                ?? CodexPanelReader(screen: screen).panel().map {
                    AgentPrompt(style: .codex, kind: .panel($0), fingerprint: CodexPanelReader.fingerprint)
                }
                ?? AgentPickerReader(screen: screen, marker: "›").prompt(style: .codex)
        }
    }
}

/// One option of a provider prompt as the screen draws it.
struct AgentPromptOption: Equatable {
    /// The number the provider draws in front of it.
    let number: Int
    /// Its label, joined across wrapped rows, without a key hint.
    let label: String
    /// The key that picks it at once, as the person would press it.
    let key: [UInt8]
}

/// A request to run a command, change a file, fetch a page or call a tool.
struct AgentPermissionPrompt: Equatable {
    enum Action: String, Equatable {
        case command
        case edit
        case write
        case fetch
        case tool
    }

    let action: Action
    /// The command, the file's path, the URL or the tool.
    let subject: String
    /// A line under the subject: the command's description, the diff
    /// summary, the page's host or the tool's input.
    let detail: String?
    /// The provider's own question, such as "Do you want to proceed?".
    let question: String
    let allow: AgentPromptOption
    /// The provider's "don't ask again" option, when it offers one.
    let session: AgentPromptOption?
    /// The option that stops the call and asks for something else instead.
    let deny: AgentPromptOption
    /// The option the provider has highlighted.
    let highlighted: Int
    /// The person is typing into the highlighted option in the terminal.
    let amending: Bool

    /// What the card calls the session option: the provider's own words
    /// without "Yes, and" and its key hints.
    var sessionTitle: String? {
        session.map { Self.buttonTitle($0.label) }
    }

    static func buttonTitle(_ label: String) -> String {
        var text = label
        for prefix in ["Yes, and ", "Yes, "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            break
        }
        // "(auto-approve file edits …)" and "(shift+tab)" explain the terminal's own keys.
        while let open = text.range(of: " ("), let close = text.range(of: ")", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return label }
        return first.uppercased() + text.dropFirst()
    }
}

/// Claude Code's AskUserQuestion: one question at a time, with tabs and a
/// submit step when it asks several.
struct AgentQuestionPrompt: Equatable {
    struct Option: Equatable {
        let number: Int
        let label: String
        let description: String?
        /// For a multi-select question, whether the screen shows it ticked.
        let checked: Bool?
    }

    struct Tab: Equatable {
        let title: String
        /// The question was answered.
        let done: Bool
    }

    /// The short header the provider shows above a single question.
    let header: String?
    /// The question showing; for the submit step, its title.
    let question: String
    /// The question's own options, or "Submit answers" and "Cancel" on the
    /// submit step.
    let options: [Option]
    let multiSelect: Bool
    /// The provider's last option, where the person types their own answer.
    let other: Option?
    /// What is typed into it; nil while it is empty.
    let otherText: String?
    /// "Chat about this", when the provider offers it.
    let chat: Option?
    /// The unnumbered row under a multi-select question: "Submit" for one
    /// question, "Next" for one of several.
    let actionRow: String?
    /// The questions and the submit step, when several are asked; nil for one.
    let tabs: [Tab]?
    /// Which tab is showing.
    let currentTab: Int?
    /// The submit step's answers, one row each ("Scope:  Permissions").
    let summary: [String]
    /// The highlighted row: an option's number, or one past the last
    /// option for the action row.
    let highlighted: Int
    /// The person is typing into the free-text option.
    let editingOther: Bool

    var isSubmitStep: Bool { tabs != nil && currentTab == (tabs?.count ?? 0) - 1 }

    /// Every numbered row, in screen order.
    var allOptions: [Option] { (options + [chat, other].compactMap { $0 }).sorted { $0.number < $1.number } }

    /// The number the action row counts as.
    var actionRowNumber: Int? { actionRow == nil ? nil : (allOptions.map(\.number).max() ?? 0) + 1 }
}

/// A list the TUI shows for the person to pick from, other than an approval
/// or a question: a title, the rows under one highlight, and a footer that
/// says Escape leaves it (user, 2026-12-15: the chat mirrors the TUI's
/// pickers). Recorded from Claude Code 2.1.347's `/model`, `/config` and
/// folder-trust screens.
struct AgentPickerPrompt: Equatable {
    struct Option: Equatable {
        /// Its place in the list, from 1.
        let position: Int
        let label: String
        /// What the row says beside the label, such as a setting's value.
        let detail: String?
        /// The provider marks the current choice with a tick.
        let current: Bool
    }

    let title: String
    let subtitle: String?
    let options: [Option]
    /// The highlighted option's position.
    let highlighted: Int
    /// The list filters as the person types.
    let searchable: Bool
}

// MARK: - Reading

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }

    /// The row without its one-cell margin.
    var unindented: String { hasPrefix(" ") ? String(dropFirst()) : self }

    func indentation() -> Int { prefix(while: { $0 == " " }).count }

    /// A full-width solid rule, as Claude Code draws above its prompts.
    var isSolidRule: Bool {
        let text = trimmed
        return text.count >= 20 && text.allSatisfy { $0 == "─" }
    }

    /// The dashed rule Claude Code draws around a prompt's content.
    var isDashedRule: Bool {
        let text = trimmed
        return text.count >= 20 && text.allSatisfy { $0 == "╌" }
    }
}

/// Numbered option rows read from one prompt.
private struct OptionRows {
    struct Row {
        var number: Int
        var label: String
        var highlighted: Bool
        /// The rows the option takes on screen.
        var rows: ClosedRange<Int>
        /// Where its label starts.
        var labelColumn: Int
    }

    var rows: [Row]

    var highlighted: Int? {
        let marked = rows.filter(\.highlighted)
        return marked.count == 1 ? marked[0].number : nil
    }
}

/// Claude Code 2.1's prompts, as recorded from 2.1.346 in a fullscreen
/// terminal: a solid rule, a title, an optional dashed-rule section, the
/// question, numbered options under a "❯" highlight, and a footer that ends
/// "esc to cancel".
private struct ClaudePromptReader {
    let screen: AgentPromptScreen

    var rows: [String] { screen.rows }

    func prompt() -> AgentPrompt? {
        guard let top = rows.lastIndex(where: \.isSolidRule), top + 1 < rows.count else { return nil }
        if rows[top + 1].hasPrefix("  Ask") { return question(top: top) }
        guard let options = optionRows(after: top), let first = options.rows.first, let last = options.rows.last,
              let highlighted = options.highlighted else { return nil }
        guard let footer = rows[(last.rows.upperBound + 1)...].first(where: { !$0.trimmed.isEmpty }),
              footer.lowercased().contains("esc to cancel") else { return nil }
        let body = Array(rows[(top + 1)..<first.rows.lowerBound])
        return permission(body: body, options: options, highlighted: highlighted)
    }

    /// The options after the rule: "❯ 1. Yes" and "  2. …", numbered from 1,
    /// with wrapped labels joined.
    func optionRows(after top: Int) -> OptionRows? {
        var found: [OptionRows.Row] = []
        var index = top + 1
        while index < rows.count {
            let row = rows[index]
            if let option = Self.option(row, row: index) {
                guard option.number == found.count + 1 else { return nil }
                found.append(option)
            } else if var previous = found.last, !row.trimmed.isEmpty,
                      row.indentation() >= previous.labelColumn, previous.rows.upperBound == index - 1 {
                previous.label += " " + row.trimmed
                previous.rows = previous.rows.lowerBound...index
                found[found.count - 1] = previous
            } else if !found.isEmpty {
                break
            }
            index += 1
        }
        return found.count >= 2 ? OptionRows(rows: found) : nil
    }

    /// " ❯ 1. Yes" or "   2. Yes, and …".
    static func option(_ row: String, row index: Int) -> OptionRows.Row? {
        let characters = Array(row)
        guard characters.count >= 6, characters[0] == " ", characters[2] == " ",
              characters[1] == "❯" || characters[1] == " " else { return nil }
        var position = 3
        var digits = ""
        while position < characters.count, characters[position].isASCII, characters[position].isNumber {
            digits.append(characters[position])
            position += 1
        }
        guard let number = Int(digits), position + 1 < characters.count, characters[position] == ".",
              characters[position + 1] == " " else { return nil }
        let label = String(characters[(position + 2)...]).trimmed
        guard !label.isEmpty else { return nil }
        return .init(number: number, label: label, highlighted: characters[1] == "❯",
                     rows: index...index, labelColumn: position + 2)
    }

    func permission(body: [String], options: OptionRows, highlighted: Int) -> AgentPrompt? {
        guard let titleRow = body.first, let question = body.last(where: { !$0.trimmed.isEmpty })?.trimmed,
              question.hasPrefix("Do you want") else { return nil }
        // A hint can sit at the title's right edge: "Fetch · from …    ctrl+x r to report …".
        let title = titleRow.unindented.components(separatedBy: "   ").first?.trimmed ?? ""
        let inner = Array(Array(body.dropFirst()).dropLast(while: { $0.trimmed.isEmpty || $0.trimmed == question }))
        let dashes = inner.indices.filter { inner[$0].isDashedRule }
        let header = (dashes.first.map { Array(inner[..<$0]) } ?? inner).map(\.unindented).filter { !$0.trimmed.isEmpty }
        let content = dashes.count >= 2
            ? inner[(dashes[0] + 1)..<dashes[1]].map(\.unindented).filter { !$0.trimmed.isEmpty } : []

        let action: AgentPermissionPrompt.Action
        let subject: String
        let detail: String?
        switch title {
        case "Bash command":
            guard !content.isEmpty else { return nil }
            action = .command
            subject = content.map { $0.trimmed }.joined(separator: "\n")
            detail = header.first?.trimmed
        case "Edit file":
            guard let path = header.first?.trimmed else { return nil }
            action = .edit
            subject = path
            detail = Self.diffSummary(content)
        case "Create file":
            guard let path = header.first?.trimmed else { return nil }
            action = .write
            subject = path
            let lines = content.count
            detail = lines == 0 ? nil : (lines == 1 ? "1 line" : "\(lines) lines")
        case _ where title.hasPrefix("Fetch"):
            guard let url = content.first(where: { $0.trimmed.hasPrefix("url: ") })?.trimmed.dropFirst(5) else {
                return nil
            }
            action = .fetch
            subject = String(url)
            detail = header.first?.trimmed
        case "Tool use":
            guard let tool = header.first?.trimmed else { return nil }
            action = .tool
            var name = tool
            if name.hasSuffix("(MCP)") { name = String(name.dropLast(5)).trimmed }
            if name.hasSuffix(":") { name = String(name.dropLast()) }
            subject = name
            detail = content.isEmpty ? nil : content.map(\.trimmed).joined(separator: "\n")
        default:
            return nil
        }

        func choice(_ row: OptionRows.Row) -> AgentPromptOption {
            AgentPromptOption(number: row.number, label: row.label, key: Array(String(row.number).utf8))
        }
        let labels = options.rows
        guard let allow = labels.first(where: { $0.label == "Yes" }),
              let deny = labels.first(where: { $0.label.hasPrefix("No, and tell") })
                ?? labels.first(where: { $0.label == "No" || $0.label.hasPrefix("No, ") }),
              labels.allSatisfy({ $0.number <= 9 }) else { return nil }
        let session = labels.first { Self.isSessionOption($0.label) }
        // Typing into an option moves the cursor into its row, past the label's start.
        let highlightRow = labels.first { $0.number == highlighted }
        let amending = highlightRow.map {
            $0.rows.contains(screen.cursor.row) && screen.cursor.col >= $0.labelColumn
        } ?? false

        let permission = AgentPermissionPrompt(
            action: action, subject: subject, detail: detail, question: question,
            allow: choice(allow), session: session.map(choice), deny: choice(deny),
            highlighted: highlighted, amending: amending
        )
        // Option labels are left out: typing into one changes it in place.
        let fingerprint = (["claude", title] + header + content + [question, "\(labels.count)"]).joined(separator: "\u{1F}")
        return AgentPrompt(style: .claude, kind: .permission(permission), fingerprint: fingerprint)
    }

    // MARK: AskUserQuestion

    /// "  ❯ 1. Chat model" or "    2. [✔] iPhone": the marker in column 2.
    struct QuestionRow {
        var number: Int
        var label: String
        var highlighted: Bool
        var checked: Bool?
        var labelColumn: Int
        var description: [String] = []
        var rows: ClosedRange<Int>
    }

    /// A question long enough to wrap is drawn with a bar down its left
    /// edge; the bar is the terminal's, not the question's (user, 2026-12-20).
    static func unbarred(_ row: String) -> String {
        let bars: Set<Character> = ["│", "┃", "|", "▎", "▌"]
        var text = Substring(row)
        if let first = text.first, bars.contains(first) { text = text.dropFirst() }
        if let last = text.last, bars.contains(last) { text = text.dropLast() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func questionRow(_ row: String, index: Int) -> QuestionRow? {
        let characters = Array(row)
        guard characters.count >= 7, characters[0] == " ", characters[1] == " ", characters[3] == " ",
              characters[2] == "❯" || characters[2] == " " else { return nil }
        var position = 4
        var digits = ""
        while position < characters.count, characters[position].isASCII, characters[position].isNumber {
            digits.append(characters[position])
            position += 1
        }
        guard let number = Int(digits), position + 1 < characters.count, characters[position] == ".",
              characters[position + 1] == " " else { return nil }
        var label = String(characters[(position + 2)...])
        var column = position + 2
        var checked: Bool?
        for (box, state) in [("[ ] ", false), ("[✔] ", true)] where label.hasPrefix(box) {
            label = String(label.dropFirst(box.count))
            column += box.count
            checked = state
        }
        label = label.trimmed
        return QuestionRow(number: number, label: label, highlighted: characters[2] == "❯", checked: checked,
                           labelColumn: column, rows: index...index)
    }

    /// The unnumbered "Submit" or "Next" row under a multi-select question.
    static func actionRow(_ row: String) -> (label: String, highlighted: Bool)? {
        let characters = Array(row)
        guard characters.count > 7, characters[0] == " ", characters[1] == " ",
              characters[2] == "❯" || characters[2] == " ", characters[3...6].allSatisfy({ $0 == " " }),
              characters[7] != " " else { return nil }
        let label = String(characters[7...]).trimmed
        guard label == "Submit" || label == "Next" else { return nil }
        return (label, characters[2] == "❯")
    }

    func question(top: Int) -> AgentPrompt? {
        let headerRow = rows[top + 1]
        var header: String?
        var tabs: [AgentQuestionPrompt.Tab]?
        var currentTab: Int?
        if headerRow.hasPrefix("  Ask · ") {
            header = String(headerRow.dropFirst(8)).trimmed
        } else if headerRow.hasPrefix("  Ask  ") {
            // "  Ask  Scope ✔   Keys   Submit", the showing tab in inverse video.
            let titles = String(headerRow.dropFirst(5)).trimmed.components(separatedBy: "   ")
                .map(\.trimmed).filter { !$0.isEmpty }
            let characters = Array(headerRow)
            var found: [AgentQuestionPrompt.Tab] = []
            var ranges: [Range<Int>] = []
            var from = 5
            for title in titles {
                guard let range = Self.find(Array(title), in: characters, from: from) else { return nil }
                ranges.append(range)
                from = range.upperBound
                let done = title.hasSuffix(" ✔")
                found.append(.init(title: done ? String(title.dropLast(2)) : title, done: done))
            }
            guard found.count >= 2, let marked = screen.inverse[top + 1],
                  let showing = ranges.firstIndex(where: { range in marked.contains { $0.overlaps(range) } })
            else { return nil }
            tabs = found
            currentTab = showing
        } else {
            return nil
        }

        var index = top + 2
        var lead: [String] = []
        while index < rows.count, Self.questionRow(rows[index], index: index) == nil {
            let text = Self.unbarred(rows[index].trimmed)
            if !text.isEmpty { lead.append(text) }
            index += 1
        }
        var found: [QuestionRow] = []
        var action: (label: String, highlighted: Bool)?
        while index < rows.count {
            let row = rows[index]
            if let option = Self.questionRow(row, index: index) {
                guard option.number == found.count + 1, action == nil else { return nil }
                found.append(option)
            } else if let candidate = Self.actionRow(row), action == nil, !found.isEmpty {
                action = candidate
            } else if var previous = found.last, action == nil, !row.trimmed.isEmpty,
                      row.indentation() >= previous.labelColumn, previous.rows.upperBound == index - 1 {
                previous.description.append(row.trimmed)
                previous.rows = previous.rows.lowerBound...index
                found[found.count - 1] = previous
            } else {
                break
            }
            index += 1
        }
        guard found.count >= 2, !lead.isEmpty || tabs != nil else { return nil }
        guard let footer = rows[index...].first(where: { !$0.trimmed.isEmpty }),
              footer.lowercased().contains("esc to cancel") else { return nil }
        let multiSelect = found.contains { $0.checked != nil }
        guard !multiSelect || found.allSatisfy({ $0.checked != nil }) else { return nil }

        let marked = found.filter(\.highlighted)
        let highlighted: Int
        if action?.highlighted == true {
            guard marked.isEmpty else { return nil }
            highlighted = found.count + 1
        } else {
            guard marked.count == 1 else { return nil }
            highlighted = marked[0].number
        }

        func option(_ row: QuestionRow) -> AgentQuestionPrompt.Option {
            .init(number: row.number, label: row.label,
                  description: row.description.isEmpty ? nil : row.description.joined(separator: " "),
                  checked: row.checked)
        }
        let submitStep = tabs != nil && currentTab == (tabs?.count ?? 0) - 1
        var options = found
        var other: QuestionRow?
        var editingOther = false
        var chat: QuestionRow?
        if !submitStep {
            // Claude Code ends every question with its own free-text option.
            other = options.removeLast()
            if let free = other, free.highlighted {
                editingOther = free.rows.contains(screen.cursor.row) && screen.cursor.col >= free.labelColumn
            }
            if let chatIndex = options.firstIndex(where: { $0.label.hasPrefix("Chat about this") }) {
                chat = options.remove(at: chatIndex)
            }
        }
        let otherText = other.flatMap { $0.label == "Type something else" || $0.label.isEmpty ? nil : $0.label }
        let question = submitStep ? (tabs?.last?.title ?? "") : lead.joined(separator: " ")
        let prompt = AgentQuestionPrompt(
            header: header, question: question, options: options.map(option), multiSelect: multiSelect,
            other: other.map(option), otherText: otherText, chat: chat.map(option), actionRow: action?.label,
            tabs: tabs, currentTab: currentTab, summary: submitStep ? lead : [],
            highlighted: highlighted, editingOther: editingOther
        )
        let identity: [String]
        if let tabs {
            identity = ["claude-question"] + tabs.map(\.title)
        } else {
            identity = ["claude-question", header ?? "", question, multiSelect ? "multi" : "single"]
                + options.map(\.label)
        }
        return AgentPrompt(style: .claude, kind: .question(prompt), fingerprint: identity.joined(separator: "\u{1F}"))
    }

    static func find(_ needle: [Character], in haystack: [Character], from start: Int) -> Range<Int>? {
        guard !needle.isEmpty, haystack.count >= needle.count, start <= haystack.count - needle.count else { return nil }
        for offset in start...(haystack.count - needle.count) where Array(haystack[offset..<(offset + needle.count)]) == needle {
            return offset..<(offset + needle.count)
        }
        return nil
    }

    static func isSessionOption(_ label: String) -> Bool {
        guard label.hasPrefix("Yes, and "), !label.contains("auto mode") else { return false }
        return label.hasPrefix("Yes, and don't ask again") || label.hasPrefix("Yes, and don’t ask again")
            || label.contains("for this session")
    }

    /// "1 line added, 1 removed" from the diff rows: "12 +new", "12 -old".
    static func diffSummary(_ content: [String]) -> String? {
        var added = 0
        var removed = 0
        for row in content {
            let text = row.trimmed
            let number = text.prefix(while: { $0.isASCII && $0.isNumber })
            guard !number.isEmpty else { continue }
            let rest = text.dropFirst(number.count)
            if rest.hasPrefix(" +") { added += 1 } else if rest.hasPrefix(" -") { removed += 1 }
        }
        guard added + removed > 0 else { return nil }
        func lines(_ count: Int) -> String { count == 1 ? "1 line" : "\(count) lines" }
        switch (added, removed) {
        case (_, 0): return "\(lines(added)) added"
        case (0, _): return "\(lines(removed)) removed"
        default: return "\(lines(added)) added, \(removed) removed"
        }
    }
}

/// Codex's approval overlay as its TUI snapshots draw it at rust-v0.167.0
/// (openai/codex 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a): a bold title,
/// the request, options under a "›" highlight with their key in brackets,
/// and "Press enter to confirm or esc to cancel".
private struct CodexPromptReader {
    let screen: AgentPromptScreen

    var rows: [String] { screen.rows }

    static let commandTitle = "Would you like to run the following command?"
    static let editTitle = "Would you like to make the following edits?"

    func prompt() -> AgentPrompt? {
        guard let titleIndex = rows.lastIndex(where: { [Self.commandTitle, Self.editTitle].contains($0.trimmed) })
        else { return nil }
        let title = rows[titleIndex].trimmed
        guard let options = optionRows(after: titleIndex), let first = options.rows.first, let last = options.rows.last,
              let highlighted = options.highlighted else { return nil }
        guard let footer = rows[(last.rows.upperBound + 1)...].first(where: { !$0.trimmed.isEmpty }),
              footer.trimmed.hasPrefix("Press enter to confirm") else { return nil }
        let body = rows[(titleIndex + 1)..<first.rows.lowerBound].map(\.trimmed)

        func choice(_ row: OptionRows.Row) -> AgentPromptOption? {
            guard let (label, key) = Self.splitKey(row.label) else { return nil }
            return AgentPromptOption(number: row.number, label: label, key: key)
        }
        let choices = options.rows.compactMap(choice)
        guard choices.count == options.rows.count,
              let allow = choices.first(where: { $0.label == "Yes, proceed" }),
              let deny = choices.first(where: { $0.label.hasPrefix("No, and tell Codex") }) else { return nil }
        let session = choices.first { $0.label.hasPrefix("Yes, and don't ask again") }

        let action: AgentPermissionPrompt.Action
        let subject: String
        let detail: String?
        if title == Self.commandTitle {
            // "$ cmd" and the rows the command wraps or continues onto.
            guard let start = body.firstIndex(where: { $0.hasPrefix("$ ") }) else { return nil }
            let command = body[start...].prefix(while: { !$0.isEmpty })
            action = .command
            subject = ([String(command.first!.dropFirst(2))] + command.dropFirst()).joined(separator: "\n")
            detail = Self.field("Reason: ", in: body)
        } else {
            let destinations = body.filter { $0.hasPrefix("Destination: ") }.map { String($0.dropFirst(13)) }
            guard !destinations.isEmpty else { return nil }
            action = .edit
            subject = destinations.joined(separator: "\n")
            detail = Self.field("Description: ", in: body)
        }
        let permission = AgentPermissionPrompt(
            action: action, subject: subject, detail: detail, question: title,
            allow: allow, session: session, deny: deny, highlighted: highlighted, amending: false
        )
        let fingerprint = (["codex", title] + body.filter { !$0.isEmpty } + choices.map(\.label)).joined(separator: "\u{1F}")
        return AgentPrompt(style: .codex, kind: .permission(permission), fingerprint: fingerprint)
    }

    /// "› 1. Yes, proceed (y)" and "  2. …", numbered from 1.
    func optionRows(after top: Int) -> OptionRows? {
        var found: [OptionRows.Row] = []
        var index = top + 1
        while index < rows.count {
            let row = rows[index]
            let characters = Array(row)
            var option: OptionRows.Row?
            if characters.count >= 6, characters[0] == "›" || characters[0] == " ", characters[1] == " " {
                var position = 2
                var digits = ""
                while position < characters.count, characters[position].isASCII, characters[position].isNumber {
                    digits.append(characters[position])
                    position += 1
                }
                if let number = Int(digits), position + 1 < characters.count, characters[position] == ".",
                   characters[position + 1] == " " {
                    option = .init(number: number, label: String(characters[(position + 2)...]).trimmed,
                                   highlighted: characters[0] == "›", rows: index...index, labelColumn: position + 2)
                }
            }
            if let option {
                guard option.number == found.count + 1 else { return nil }
                found.append(option)
            } else if var previous = found.last, !row.trimmed.isEmpty,
                      row.indentation() >= previous.labelColumn, previous.rows.upperBound == index - 1 {
                previous.label += " " + row.trimmed
                previous.rows = previous.rows.lowerBound...index
                found[found.count - 1] = previous
            } else if !found.isEmpty {
                break
            }
            index += 1
        }
        return found.count >= 2 ? OptionRows(rows: found) : nil
    }

    /// "Yes, proceed (y)" → ("Yes, proceed", "y"); "(esc)" is the Escape key.
    static func splitKey(_ label: String) -> (String, [UInt8])? {
        guard label.hasSuffix(")"), let open = label.range(of: " (", options: .backwards) else { return nil }
        let name = label[open.upperBound..<label.index(before: label.endIndex)]
        let key: [UInt8]
        if name == "esc" {
            key = [27]
        } else if name.count == 1, let scalar = name.unicodeScalars.first, scalar.isASCII,
                  CharacterSet.lowercaseLetters.contains(scalar) {
            key = [UInt8(scalar.value)]
        } else {
            return nil
        }
        return (String(label[..<open.lowerBound]), key)
    }

    /// A "Reason: …" field and the rows it wraps onto, up to a blank row or
    /// the next field, such as "Destination: …".
    static func field(_ name: String, in body: [String]) -> String? {
        guard let start = body.firstIndex(where: { $0.hasPrefix(name) }) else { return nil }
        let lines = [body[start]] + body[(start + 1)...].prefix(while: { !$0.isEmpty && !isFieldLabel($0) })
        let text = ([String(lines.first!.dropFirst(name.count))] + lines.dropFirst()).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// "Destination: …", "Environment: …": a capitalised word and a colon.
    private static func isFieldLabel(_ row: String) -> Bool {
        guard let colon = row.range(of: ": ") else { return false }
        let word = row[..<colon.lowerBound]
        return word.first?.isUppercase == true && word.allSatisfy(\.isLetter)
    }
}

/// Any list under one highlight that the provider's own readers did not
/// take, between the rule over it and a footer that names Escape.
private struct AgentPickerReader {
    let screen: AgentPromptScreen
    let marker: Character

    var rows: [String] { screen.rows }

    func prompt(style: RelayPromptLayout.Style) -> AgentPrompt? {
        // A narrow pane wraps the footer, so "esc to cancel" may end the row above its last.
        guard var footer = rows.lastIndex(where: { !$0.trimmed.isEmpty }) else { return nil }
        if !rows[footer].lowercased().contains("esc"), footer > 0, rows[footer - 1].lowercased().contains("esc") {
            footer -= 1
        }
        guard rows[footer].lowercased().contains("esc") else { return nil }
        let marked = rows.indices.filter { $0 < footer && markerColumn(rows[$0]) != nil }
        guard marked.count == 1, let at = marked.first, let column = markerColumn(rows[at]) else { return nil }
        let labelColumn = column + 2
        // A detail too long for the pane wraps onto rows of its own, further
        // in than the labels (Claude Code's /model in a narrow pane).
        var first = at
        var index = at - 1
        while index >= 0 {
            if isOption(rows[index], labelColumn: labelColumn) { first = index } else if !isContinuation(rows[index], labelColumn: labelColumn) { break }
            index -= 1
        }
        var last = at
        while last + 1 < footer,
              isOption(rows[last + 1], labelColumn: labelColumn) || isContinuation(rows[last + 1], labelColumn: labelColumn) {
            last += 1
        }
        var options: [AgentPickerPrompt.Option] = []
        var highlighted = 1
        for row in first...last {
            if row == at || isOption(rows[row], labelColumn: labelColumn) {
                if row == at { highlighted = options.count + 1 }
                options.append(option(rows[row], labelColumn: labelColumn, position: options.count + 1))
            } else if let previous = options.last {
                let more = rows[row].trimmed
                options[options.count - 1] = .init(position: previous.position, label: previous.label,
                                                   detail: previous.detail.map { "\($0) \(more)" } ?? more,
                                                   current: previous.current)
            }
        }
        guard options.count >= 2,
              let rule = rows[..<first].lastIndex(where: Self.isRule) else { return nil }
        let above = rows[(rule + 1)..<first].map(\.trimmed).filter { !$0.isEmpty }
        // An approval the provider's reader did not know stays in the terminal.
        guard !above.contains(where: { $0.hasPrefix("Do you want") || $0.hasPrefix("Would you like") }) else { return nil }
        let searchable = above.contains { $0.hasPrefix("⌕") }
        let text = above.filter { !$0.hasPrefix("⌕") }
        // A tab row, "Settings  Status   Config", is named by its first tab.
        guard let title = text.first?.components(separatedBy: "  ").first?.trimmed, !title.isEmpty else { return nil }
        // A narrow pane wraps the subtitle too.
        let subtitle = text.dropFirst().joined(separator: " ")
        let picker = AgentPickerPrompt(title: title, subtitle: subtitle.isEmpty ? nil : subtitle, options: options,
                                       highlighted: highlighted, searchable: searchable)
        let fingerprint = (["picker", title] + options.map(\.label)).joined(separator: "\u{1F}")
        return AgentPrompt(style: style, kind: .picker(picker), fingerprint: fingerprint)
    }

    /// Where a row's highlight is: past the left edge, with only spaces before it.
    private func markerColumn(_ row: String) -> Int? {
        let characters = Array(row)
        guard let column = characters.firstIndex(where: { $0 != " " }), column >= 1, characters[column] == marker,
              column + 2 < characters.count, characters[column + 1] == " " else { return nil }
        return column
    }

    private func isOption(_ row: String, labelColumn: Int) -> Bool {
        let characters = Array(row)
        guard characters.count > labelColumn, characters[..<labelColumn].allSatisfy({ $0 == " " }),
              characters[labelColumn] != " " else { return false }
        // "↓ 21 more" says the list goes on; "⌕" is its search field.
        return !["↓", "↑", "⌕"].contains(characters[labelColumn])
    }

    /// A wrapped detail's next row: well in from the labels.
    private func isContinuation(_ row: String, labelColumn: Int) -> Bool {
        let indent = row.indentation()
        return !row.trimmed.isEmpty && indent >= labelColumn + 4
            && !["↓", "↑", "⌕"].contains(row.trimmed.first ?? " ")
    }

    private func option(_ row: String, labelColumn: Int, position: Int) -> AgentPickerPrompt.Option {
        var text = String(Array(row)[labelColumn...]).trimmed
        if let range = text.range(of: #"^\d+\.\s+"#, options: .regularExpression) { text.removeSubrange(range) }
        if text.hasPrefix("▸") { text = String(text.dropFirst()).trimmed }
        let parts = text.components(separatedBy: "  ").map(\.trimmed).filter { !$0.isEmpty }
        var label = parts.first ?? text
        let current = label.hasSuffix(" ✔")
        if current { label = String(label.dropLast(2)) }
        let detail = parts.dropFirst().joined(separator: " · ")
        return .init(position: position, label: label, detail: detail.isEmpty ? nil : detail, current: current)
    }

    private static func isRule(_ row: String) -> Bool {
        let text = row.trimmed
        return text.count >= 20 && (text.allSatisfy { $0 == "▔" } || text.allSatisfy { $0 == "─" })
    }
}

private extension Array {
    func dropLast(while predicate: (Element) -> Bool) -> ArraySlice<Element> {
        var end = endIndex
        while end > startIndex, predicate(self[end - 1]) { end -= 1 }
        return self[startIndex..<end]
    }
}
