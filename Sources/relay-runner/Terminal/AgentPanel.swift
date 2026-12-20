import Foundation

/// RR-641: a panel or menu Claude Code opens for a slash command (`/mcp`,
/// `/permissions`, `/hooks`, `/status`…), read from its screen into what the
/// chat draws as a live card. The card sends the keys a person would press
/// and redraws from the screen after each one, so nested menus need no code
/// of their own. Recorded from Claude Code 2.1.353 in a 110-column terminal
/// (`AgentPanelFixtures`); anything the reader cannot model is nil, and the
/// chat falls back to copying the panel's text and closing it.
struct AgentPanel: Equatable {
    /// A key the panel's footer names, offered as a button.
    struct Action: Equatable {
        enum Role: Equatable {
            /// Enter: select, save, confirm, continue.
            case confirm
            /// Leaves the panel or the step: close, cancel, go back.
            case dismiss
            case other
        }

        let title: String
        let keys: [UInt8]
        let role: Role
    }

    /// One row of the panel's list.
    struct Row: Equatable {
        let label: String
        /// What the row says beside its label, such as a value or a count.
        let detail: String?
        /// The muted line or lines under it, such as a session's age.
        let note: String?
        /// A status mark in front of the label: ✔, ⚠, ◯…
        let mark: String?
        /// A checkbox's state, for a row that has one.
        let checked: Bool?
        /// The panel ticks it as the current choice.
        let current: Bool
        /// Drawn muted: shown, but not something to pick.
        let disabled: Bool
    }

    /// A text field: a list's search, or an input such as a new rule.
    struct Field: Equatable {
        enum Kind: Equatable { case search, input }

        let kind: Kind
        /// The line above an input that names it, such as "Rule".
        let label: String?
        /// What is typed in it; empty while it shows its placeholder.
        let text: String
        let placeholder: String?
        /// The terminal's cursor is in it, so typing goes there.
        let focused: Bool
    }

    /// A left/right choice drawn as a slider, such as `/effort`'s levels.
    struct Chooser: Equatable {
        let options: [String]
        let selected: Int
        /// The words at its ends, such as "Faster" and "Smarter".
        let captions: [String]
    }

    /// A line with its own key, such as "◐ Medium effort ←/→ to adjust".
    struct Control: Equatable {
        let label: String
        let actions: [Action]
    }

    /// What the panel draws, in screen order.
    enum Block: Equatable {
        case text(String, muted: Bool)
        case heading(String)
        /// A row, by its index in `rows`.
        case row(Int)
        case field
        case chooser
        /// A control, by its index in `controls`.
        case control(Int)
        /// "↓ 32 more": the list goes on past the screen.
        case more(String)
        case rule
    }

    /// "enter to select": a key and what it does, from the footer.
    struct Hint: Equatable {
        let key: String
        let verb: String
    }

    let title: String
    let subtitle: String?
    /// The tabs after the title, such as Status, Config and Usage.
    let tabs: [String]
    let activeTab: Int?
    /// The tab bar has the keyboard: Claude Code fills the active tab's
    /// background instead of drawing it in inverse video.
    let tabsFocused: Bool
    let blocks: [Block]
    let rows: [Row]
    /// The highlighted row's index in `rows`.
    let highlighted: Int?
    /// The list has the keyboard; its highlight is muted when the tab bar or
    /// the search has it instead.
    let listFocused: Bool
    let field: Field?
    let chooser: Chooser?
    let controls: [Control]
    let hints: [Hint]
    /// The footer's keys as buttons, with Escape always among them.
    let actions: [Action]

    /// The fingerprint of every panel: a card follows the panel through its
    /// nested screens until Claude Code's prompt is back.
    static let fingerprint = "claude-panel"

    /// A panel with nothing to pick or type, such as `/status`.
    var isReadOnly: Bool { rows.isEmpty && field == nil && chooser == nil }

    /// What the footer offers for a key, such as "toggle" for space.
    func verb(for key: String) -> String? {
        hints.first { $0.key == key }?.verb
    }

    /// The key that picks `row`: Space where the footer says it toggles a
    /// checkbox row, else Enter.
    func activateKeys(for row: Row) -> [UInt8] {
        row.checked != nil && verb(for: "space") == "toggle" ? AgentPromptPlan.space : AgentPromptPlan.enter
    }

    /// A panel that is one list under a title also reads as a picker, as
    /// `/model` and `/config` did before RR-641.
    var picker: AgentPickerPrompt? {
        guard rows.count >= 2, let highlighted else { return nil }
        let options = rows.enumerated().map {
            AgentPickerPrompt.Option(position: $0.offset + 1, label: $0.element.label, detail: $0.element.detail,
                                     current: $0.element.current)
        }
        return AgentPickerPrompt(title: title, subtitle: subtitle, options: options, highlighted: highlighted + 1,
                                 searchable: field?.kind == .search)
    }
}

// MARK: - Reading

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }

    func indentation() -> Int { prefix(while: { $0 == " " }).count }

    /// Two or more spaces inside the text: columns, not a sentence.
    var hasColumnGap: Bool { trimmed.contains("  ") }
}

/// Reads one screen into an `AgentPanel`: the panel under Claude Code's `▔`
/// edge (or, in its classic renderer, under a rule), its title and tabs, its
/// body, and a footer of key hints.
struct AgentPanelReader {
    let screen: AgentPromptScreen
    /// The panel is taller than the screen: Claude Code draws a "↓" at the
    /// right edge and leaves its footer below (`/usage`, `/status` in a
    /// narrow pane). `reading(_:)` takes the marks off and sets this.
    var scrolls = false

    /// The screen without the right-edge scroll marks, which are not text.
    static func reading(_ screen: AgentPromptScreen) -> AgentPanelReader {
        var clean = screen
        var scrolls = false
        clean.rows = screen.rows.map { row in
            guard let range = row.range(of: #"\s{3,}[↓↑]$"#, options: .regularExpression) else { return row }
            scrolls = true
            return String(row[..<range.lowerBound])
        }
        return AgentPanelReader(screen: clean, scrolls: scrolls)
    }

    private var rows: [String] { screen.rows }

    func panel() -> AgentPanel? {
        guard let top = top() else { return nil }
        var end = rows.count
        while end > top + 1, rows[end - 1].trimmed.isEmpty { end -= 1 }
        var footerStart = end - 1
        guard footerStart > top + 1 else { return nil }
        // A long footer wraps, each row but the last ending "·".
        while footerStart - 1 > top + 1, rows[footerStart - 1].trimmed.hasSuffix("·") { footerStart -= 1 }
        // A narrow pane may break it anywhere, even inside a hint: "· esc to"
        // over "cancel" (user, 2026-12-20: /model in a narrow pane showed as
        // text). The footer is the most rows above the last that read as hints.
        for start in stride(from: footerStart - 1, through: max(top + 2, end - 6), by: -1)
        where Self.hints(rows[start..<end].map(\.trimmed).joined(separator: " ")) != nil {
            footerStart = start
        }
        var hints = Self.hints(rows[footerStart..<end].map(\.trimmed).joined(separator: " "))
        // A panel taller than the screen has its footer below it: the body
        // runs to the bottom row, and Escape still closes it.
        if hints == nil, Self.isEdge(rows[top]), end >= rows.count - 2,
           scrolls || rows[end - 1].trimmed.range(of: #"^↓ \d+ more"#, options: .regularExpression) != nil {
            footerStart = end
            hints = []
        }
        guard let hints,
              let titleRow = ((top + 1)..<footerStart).first(where: { !rows[$0].trimmed.isEmpty }) else { return nil }
        let body = Array((titleRow + 1)..<footerStart)
        // An approval or a question is the prompt readers' to answer.
        guard !body.contains(where: {
            let text = rows[$0].trimmed
            return text.hasPrefix("Do you want") || text.hasPrefix("Would you like")
        }) else { return nil }

        var title = rows[titleRow].trimmed
        var tabs: [String] = []
        var activeTab: Int?
        var tabsFocused = false
        let parts = Self.segments(rows[titleRow])
        if parts.count >= 3, parts.allSatisfy({ $0.text.split(separator: " ").count <= 3 }) {
            title = parts[0].text
            tabs = parts.dropFirst().map(\.text)
            for (index, part) in parts.dropFirst().enumerated() {
                if Self.overlaps(screen.filled[titleRow], part.range) {
                    activeTab = index
                    tabsFocused = true
                } else if activeTab == nil, Self.overlaps(screen.inverse[titleRow], part.range) {
                    activeTab = index
                }
            }
        }

        var builder = Builder(reader: self, width: rows[top].count)
        builder.read(body)
        var blocks = builder.blocks
        // The line under the title, when it is a sentence, is its subtitle.
        var subtitle: String?
        if case .text(let text, _)? = blocks.first, let first = body.first(where: { !rows[$0].trimmed.isEmpty }),
           !rows[first].hasColumnGap, builder.firstTextRow == first {
            subtitle = text
            blocks.removeFirst()
        }
        var actions = hints.compactMap(Self.action)
        if scrolls {
            actions.append(.init(title: "Scroll up", keys: AgentPromptPlan.up, role: .other))
            actions.append(.init(title: "Scroll down", keys: AgentPromptPlan.down, role: .other))
        }
        if !actions.contains(where: { $0.role == .dismiss || $0.keys == [27] }) {
            actions.append(.init(title: hints.isEmpty ? "Close" : "Esc", keys: [27], role: .dismiss))
        }
        return AgentPanel(
            title: title, subtitle: subtitle, tabs: tabs, activeTab: activeTab, tabsFocused: tabsFocused,
            blocks: blocks, rows: builder.panelRows, highlighted: builder.highlighted,
            listFocused: builder.listFocused, field: builder.field, chooser: builder.chooser,
            controls: builder.controls, hints: hints, actions: actions
        )
    }

    /// The row over the panel: the last `▔` edge, or in the classic
    /// renderer the last full rule that is not over Claude Code's prompt.
    private func top() -> Int? {
        if let edge = rows.lastIndex(where: Self.isEdge) { return edge }
        guard let rule = rows.lastIndex(where: Self.isRule), rule + 1 < rows.count,
              !rows[rule + 1].hasPrefix("❯") else { return nil }
        return rule
    }

    static func isEdge(_ row: String) -> Bool {
        let text = row.trimmed
        return text.count >= 10 && text.prefix(10).allSatisfy { $0 == "▔" }
    }

    static func isRule(_ row: String) -> Bool {
        let text = row.trimmed
        return text.count >= 20 && text.allSatisfy { $0 == "─" }
    }

    // MARK: Hints

    /// The footer's hints, "↑/↓ to navigate · enter to select · n to close";
    /// nil unless every part of it is one.
    static func hints(_ footer: String) -> [AgentPanel.Hint]? {
        let parts = footer.components(separatedBy: "·").map(\.trimmed).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var hints: [AgentPanel.Hint] = []
        for part in parts {
            guard let to = part.range(of: " to ") else { return nil }
            let key = String(part[..<to.lowerBound])
            let verb = String(part[to.upperBound...]).trimmed
            // A verb never names a key: "toggle ←/→ to adjust" is two hints run together.
            guard isNavigation(key) || keys(key) != nil, !verb.isEmpty,
                  !verb.contains(where: { "←→↑↓".contains($0) }) else { return nil }
            hints.append(.init(key: key, verb: verb))
        }
        return hints
    }

    static func isNavigation(_ key: String) -> Bool {
        ["↑/↓", "←/→", "↑", "↓", "←", "→"].contains(key)
    }

    /// The bytes a key's name stands for, as the terminal sends them.
    static func keys(_ name: String) -> [UInt8]? {
        switch name.lowercased() {
        case "enter", "return": return AgentPromptPlan.enter
        case "esc", "escape": return [27]
        case "space": return AgentPromptPlan.space
        case "tab": return [9]
        case "shift+tab": return AgentChatPermissionMode.cycleKeys
        case "↑": return AgentPromptPlan.up
        case "↓": return AgentPromptPlan.down
        case "←": return AgentPromptPlan.left
        case "→": return AgentPromptPlan.right
        default: break
        }
        if name.hasPrefix("ctrl+"), name.count == 6, let letter = name.last?.asciiValue,
           (97...122).contains(letter) {
            return [letter & 0x1F]
        }
        if name.count == 1, let byte = name.first?.asciiValue, (33...126).contains(byte) { return [byte] }
        return nil
    }

    /// A hint as a button: the footer's verb, in the card's words.
    static func action(_ hint: AgentPanel.Hint) -> AgentPanel.Action? {
        guard !isNavigation(hint.key), let keys = keys(hint.key) else { return nil }
        let verb = hint.verb
        let role: AgentPanel.Action.Role
        if ["close", "cancel", "go back", "back", "exit"].contains(verb) {
            role = .dismiss
        } else if keys == AgentPromptPlan.enter {
            role = .confirm
        } else {
            role = .other
        }
        let title = verb == "go back" ? "Back" : verb.prefix(1).uppercased() + verb.dropFirst()
        return .init(title: title, keys: keys, role: role)
    }

    // MARK: Cells

    /// The parts of a row between runs of two or more spaces, with where each is.
    static func segments(_ row: String) -> [(text: String, range: Range<Int>)] {
        let characters = Array(row)
        var found: [(String, Range<Int>)] = []
        var index = 0
        while index < characters.count {
            while index < characters.count, characters[index] == " " { index += 1 }
            guard index < characters.count else { break }
            let start = index
            while index < characters.count,
                  !(characters[index] == " " && (index + 1 == characters.count || characters[index + 1] == " ")) {
                index += 1
            }
            found.append((String(characters[start..<index]), start..<index))
        }
        return found
    }

    static func overlaps(_ runs: [Range<Int>]?, _ range: Range<Int>) -> Bool {
        runs?.contains { $0.overlaps(range) } == true
    }

    /// Every visible cell of `row` from `column` on is muted.
    func isMuted(_ row: Int, from column: Int = 0) -> Bool {
        let characters = Array(rows[row])
        let cells = characters.indices.filter { $0 >= column && characters[$0] != " " }
        return !cells.isEmpty && cells.allSatisfy { AgentPromptScreen.covers(screen.muted, row: row, col: $0) }
    }

    /// Every visible cell of `row` is bold.
    func isBold(_ row: Int) -> Bool {
        let characters = Array(rows[row])
        let cells = characters.indices.filter { characters[$0] != " " }
        return !cells.isEmpty && cells.allSatisfy { AgentPromptScreen.covers(screen.bold, row: row, col: $0) }
    }

    /// The row's first visible cell is bold.
    func startsBold(_ row: Int) -> Bool {
        let indent = rows[row].indentation()
        return indent < rows[row].count && AgentPromptScreen.covers(screen.bold, row: row, col: indent)
    }

    /// The column of a "❯" highlight that starts the row.
    func markerColumn(_ row: Int) -> Int? {
        let characters = Array(rows[row])
        guard let column = characters.firstIndex(where: { $0 != " " }), column >= 1, characters[column] == "❯",
              column + 2 < characters.count, characters[column + 1] == " " else { return nil }
        return column
    }
}

// MARK: - Body

/// Turns the panel's body into blocks: text, headings, a list, a field, a
/// slider and controls.
private struct Builder {
    let reader: AgentPanelReader
    /// The terminal's width, as wide as the panel's edge.
    let width: Int

    var blocks: [AgentPanel.Block] = []
    var panelRows: [AgentPanel.Row] = []
    var highlighted: Int?
    var listFocused = false
    var field: AgentPanel.Field?
    var chooser: AgentPanel.Chooser?
    var controls: [AgentPanel.Control] = []
    /// The screen row of the first text block.
    var firstTextRow: Int?

    private var screen: AgentPromptScreen { reader.screen }
    private var rows: [String] { screen.rows }

    mutating func read(_ body: [Int]) {
        guard !body.isEmpty else { return }
        // The list: the rows around its highlight, indented past the marker.
        let markers = body.filter { reader.markerColumn($0) != nil }
        let active = markers.filter { row in
            !AgentPromptScreen.covers(screen.muted, row: row, col: reader.markerColumn(row) ?? 0)
        }
        let highlight = active.count == 1 ? active[0] : (active.isEmpty && markers.count == 1 ? markers[0] : nil)
        var list: ClosedRange<Int>?
        var labelColumn = 0
        if let anchor = highlight ?? markers.first, let marker = reader.markerColumn(anchor) {
            labelColumn = marker + 2
            func inList(_ row: Int) -> Bool {
                if rows[row].trimmed.isEmpty { return true }
                if reader.markerColumn(row) == marker { return true }
                return rows[row].indentation() >= labelColumn
            }
            var first = anchor
            while first - 1 >= body[0], inList(first - 1) { first -= 1 }
            var last = anchor
            while last + 1 <= body[body.count - 1], inList(last + 1) { last += 1 }
            while rows[first].trimmed.isEmpty { first += 1 }
            while rows[last].trimmed.isEmpty { last -= 1 }
            list = first...last
            listFocused = highlight != nil && active.count == 1
        }

        var skip = Set<Int>()
        /// The row the line before belonged to, for a note under it.
        var lastRow: Int?
        for row in body where !skip.contains(row) {
            let text = rows[row].trimmed
            if text.isEmpty {
                lastRow = nil
                continue
            }
            if let range = text.range(of: #"^[↓↑] \d+ more"#, options: .regularExpression) {
                blocks.append(.more(String(text[range])))
                lastRow = nil
                continue
            }
            if let list, list.contains(row) {
                listLine(row, labelColumn: labelColumn, highlight: highlight, lastRow: &lastRow)
                continue
            }
            lastRow = nil
            if field == nil, let found = readField(at: row, skip: &skip) {
                field = found
                blocks.append(.field)
            } else if chooser == nil, let found = readChooser(at: row, skip: &skip) {
                chooser = found.chooser
                blocks.append(.chooser)
                if let control = found.control {
                    controls.append(control)
                    blocks.append(.control(controls.count - 1))
                }
            } else if text.count >= 10, text.allSatisfy({ $0 == "╌" || $0 == "─" }) {
                blocks.append(.rule)
            } else if let control = Self.inlineControl(text) {
                controls.append(control)
                blocks.append(.control(controls.count - 1))
            } else if let control = Self.splitControl(text, after: blocks.last, row: row, rows: rows) {
                // "Ultracode  off" over "tab to toggle": a narrow pane puts
                // the key on a row of its own.
                blocks.removeLast()
                controls.append(control)
                blocks.append(.control(controls.count - 1))
            } else if let control = Self.steppedControl(text) {
                controls.append(control)
                blocks.append(.control(controls.count - 1))
            } else if reader.isBold(row) {
                blocks.append(.heading(text))
            } else {
                appendText(row)
            }
        }
    }

    /// A line of the list: a row, a heading over some rows, or a note under one.
    private mutating func listLine(_ row: Int, labelColumn: Int, highlight: Int?, lastRow: inout Int?) {
        let marked = reader.markerColumn(row) != nil
        // A detail too long for the pane wraps onto its own row, well in from
        // the labels: it carries on the row above (Claude Code's /model).
        if !marked, let index = lastRow, rows[row].indentation() >= labelColumn + 4, !rows[row].hasColumnGap,
           let detail = panelRows[index].detail,
           let above = (0..<row).last(where: { rows[$0].hasColumnGap }),
           Self.lastColumnStart(rows[above]) == rows[row].indentation() {
            let previous = panelRows[index]
            panelRows[index] = .init(label: previous.label, detail: detail + " " + rows[row].trimmed,
                                     note: previous.note, mark: previous.mark, checked: previous.checked,
                                     current: previous.current, disabled: previous.disabled)
            return
        }
        if !marked, reader.startsBold(row) {
            blocks.append(.heading(Self.joined(rows[row])))
            lastRow = nil
            return
        }
        var disabled = false
        if !marked, reader.isMuted(row) {
            if !rows[row].hasColumnGap {
                // A note directly under a row belongs to it; anywhere else it
                // names the rows under it, as `/resume` names a project.
                if let index = lastRow {
                    let previous = panelRows[index]
                    let note = [previous.note, rows[row].trimmed].compactMap { $0 }.joined(separator: " ")
                    panelRows[index] = .init(label: previous.label, detail: previous.detail, note: note,
                                             mark: previous.mark, checked: previous.checked,
                                             current: previous.current, disabled: previous.disabled)
                } else {
                    blocks.append(.heading(rows[row].trimmed))
                }
                return
            }
            // A setting something else decides is drawn muted, value and all.
            disabled = true
        }
        panelRows.append(Self.row(rows[row], from: labelColumn, disabled: disabled))
        let index = panelRows.count - 1
        if row == highlight { highlighted = index }
        blocks.append(.row(index))
        lastRow = index
    }

    private mutating func appendText(_ row: Int) {
        let line = rows[row]
        // Columns inside the line ("Version:   2.1.353") are kept.
        let content = line.trimmed
        let muted = reader.isMuted(row)
        // A sentence the terminal wrapped carries on in the next row.
        if case .text(let previous, let previousMuted)? = blocks.last, previousMuted == muted,
           let above = (0..<row).last(where: { !rows[$0].trimmed.isEmpty }), above == row - 1,
           rows[above].count >= width - 25, !rows[above].hasColumnGap, !line.hasColumnGap,
           rows[above].indentation() == line.indentation() {
            blocks[blocks.count - 1] = .text(previous + " " + line.trimmed, muted: muted)
            return
        }
        if firstTextRow == nil, blocks.isEmpty { firstTextRow = row }
        blocks.append(.text(content, muted: muted))
    }

    // MARK: Parts

    /// "✔ figma-remote   60 tools", "[ ] Superpowers   Anthropic Directory",
    /// "3.  Fable 5.2 ✔   For your toughest challenges".
    /// Where a row's last column starts: after its last run of two or more spaces.
    static func lastColumnStart(_ line: String) -> Int? {
        let characters = Array(line)
        var index = characters.count - 1
        while index >= 2 {
            if characters[index] != " ", characters[index - 1] == " ", characters[index - 2] == " " { return index }
            index -= 1
        }
        return nil
    }

    static func row(_ line: String, from column: Int, disabled: Bool) -> AgentPanel.Row {
        var text = String(line.dropFirst(min(column, line.count))).trimmed
        var checked: Bool?
        for (box, state) in [("[ ] ", false), ("[✔] ", true), ("[✓] ", true), ("[x] ", true), ("[×] ", true)]
        where text.hasPrefix(box) {
            text = String(text.dropFirst(box.count)).trimmed
            checked = state
        }
        if let range = text.range(of: #"^\d+\.\s+"#, options: .regularExpression) { text.removeSubrange(range) }
        if text.hasPrefix("▸") { text = String(text.dropFirst()).trimmed }
        var mark: String?
        if let first = text.first, ["✔", "✓", "⚠", "◯", "○", "●", "◉", "✗", "✘", "×"].contains(first),
           text.dropFirst().first == " " {
            mark = String(first)
            text = String(text.dropFirst(2)).trimmed
        }
        let parts = AgentPanelReader.segments(text).map(\.text)
        var label = parts.first ?? text
        let current = label.hasSuffix(" ✔")
        if current { label = String(label.dropLast(2)) }
        let detail = parts.dropFirst().joined(separator: " · ")
        return .init(label: label, detail: detail.isEmpty ? nil : detail, note: nil, mark: mark, checked: checked,
                     current: current, disabled: disabled)
    }

    /// "PostToolUse  after tool execution" → "PostToolUse · after tool execution".
    static func joined(_ line: String) -> String {
        AgentPanelReader.segments(line).map(\.text).joined(separator: " · ")
    }

    /// "⌕ type to search" or "⌕ eff"; "> Bash(npm test)" under the label
    /// that names it, with an example under it.
    private mutating func readField(at row: Int, skip: inout Set<Int>) -> AgentPanel.Field? {
        let text = rows[row].trimmed
        let focused = screen.cursor.row == row
        if text.hasPrefix("⌕") {
            let typed = String(text.dropFirst()).trimmed
            let column = rows[row].indentation() + 1
            let placeholder = typed.isEmpty || reader.isMuted(row, from: column)
                || typed == "type to search" || (typed.hasPrefix("Search ") && typed.hasSuffix("…"))
            return .init(kind: .search, label: nil, text: placeholder ? "" : typed,
                         placeholder: placeholder && !typed.isEmpty ? typed : nil, focused: focused)
        }
        guard text == ">" || text.hasPrefix("> "), rows[row].indentation() <= 4 else { return nil }
        var label: String?
        if let above = (0..<row).last(where: { !rows[$0].trimmed.isEmpty }), above >= row - 2,
           !skip.contains(above), case .text(let words, _)? = blocks.last, words.trimmed == rows[above].trimmed,
           words.count <= 40, !words.hasSuffix(".") {
            label = words.trimmed
            blocks.removeLast()
        }
        var placeholder: String?
        if row + 1 < rows.count, !rows[row + 1].trimmed.isEmpty, reader.isMuted(row + 1) {
            placeholder = rows[row + 1].trimmed
            skip.insert(row + 1)
        }
        return .init(kind: .input, label: label, text: String(text.dropFirst()).trimmed, placeholder: placeholder,
                     focused: focused)
    }

    /// `/effort`'s slider: a track with "▲" over the levels, words at its
    /// ends above it, and a toggle beside it.
    private mutating func readChooser(at row: Int, skip: inout Set<Int>)
        -> (chooser: AgentPanel.Chooser, control: AgentPanel.Control?)? {
        let track = Array(rows[row])
        guard let pointer = track.firstIndex(of: "▲"), row + 1 < rows.count,
              let start = track.firstIndex(where: { $0 == "─" || $0 == "▲" }) else { return nil }
        var end = start
        while end < track.count, track[end] == "─" || track[end] == "▲" { end += 1 }
        guard pointer < end, track[..<start].allSatisfy({ $0 == " " }), end - start >= 10 else { return nil }
        let levels = AgentPanelReader.segments(rows[row + 1]).flatMap { part -> [(String, Int)] in
            var column = part.range.lowerBound
            return part.text.split(separator: " ").map { word in
                let at = column
                column += word.count + 1
                return (String(word), at)
            }
        }
        let options = levels.filter { $0.1 < end + 2 }
        guard options.count >= 2 else { return nil }
        let selected = options.indices.min { a, b in
            abs(options[a].1 + options[a].0.count / 2 - pointer) < abs(options[b].1 + options[b].0.count / 2 - pointer)
        } ?? 0
        skip.insert(row + 1)
        var captions: [String] = []
        if case .text(let words, _)? = blocks.last, row >= 1, words.trimmed == rows[row - 1].trimmed {
            captions = AgentPanelReader.segments(rows[row - 1]).map(\.text)
            blocks.removeLast()
        }
        var control: AgentPanel.Control?
        let side = String(track[end...]).trimmed
        let sideHint = levels.filter { $0.1 >= end + 2 }.map(\.0).joined(separator: " ")
        if !side.isEmpty, let hint = AgentPanelReader.hints(sideHint)?.first, hint.key != "←/→",
           let action = AgentPanelReader.action(hint) {
            control = .init(label: Self.joined(side).replacingOccurrences(of: " · ", with: " "), actions: [action])
        }
        return (.init(options: options.map(\.0), selected: selected, captions: captions), control)
    }

    /// A lone "tab to toggle" under the line it belongs to.
    static func splitControl(_ text: String, after block: AgentPanel.Block?, row: Int,
                             rows: [String]) -> AgentPanel.Control? {
        guard case .text(let previous, _)? = block, row >= 1, rows[row - 1].trimmed == previous.trimmed,
              let hint = AgentPanelReader.hints(text), hint.count == 1 else { return nil }
        let label = previous.split(separator: " ").joined(separator: " ")
        return inlineControl("\(label) \(text)")
    }

    /// "Speed: ‹ 1 line per notch ›  (auto)": a value stepped with ←/→,
    /// drawn in place of a slider when the pane is narrow.
    static func steppedControl(_ text: String) -> AgentPanel.Control? {
        guard let open = text.firstIndex(of: "‹"), let close = text.firstIndex(of: "›"), open < close else { return nil }
        let label = text.replacingOccurrences(of: "‹ ", with: "").replacingOccurrences(of: " ›", with: "")
            .replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: "")
            .split(separator: " ").joined(separator: " ")
        return .init(label: label, actions: [.init(title: "←", keys: AgentPromptPlan.left, role: .other),
                                             .init(title: "→", keys: AgentPromptPlan.right, role: .other)])
    }

    /// "◐ Medium effort (default) ←/→ to adjust": one line and its key.
    static func inlineControl(_ text: String) -> AgentPanel.Control? {
        guard !text.contains("   "), let to = text.range(of: " to ", options: .backwards) else { return nil }
        let verb = String(text[to.upperBound...])
        guard !verb.isEmpty, verb.split(separator: " ").count <= 4,
              verb.allSatisfy({ $0.isLowercase || $0 == " " }) else { return nil }
        var words = text[..<to.lowerBound].split(separator: " ").map(String.init)
        guard let key = words.popLast(), !words.isEmpty else { return nil }
        let label = words.joined(separator: " ")
        switch key {
        case "←/→":
            return .init(label: label, actions: [.init(title: "←", keys: AgentPromptPlan.left, role: .other),
                                                 .init(title: "→", keys: AgentPromptPlan.right, role: .other)])
        case "tab", "space", "shift+tab":
            guard let action = AgentPanelReader.action(.init(key: key, verb: verb)) else { return nil }
            return .init(label: label, actions: [action])
        default:
            return nil
        }
    }
}
