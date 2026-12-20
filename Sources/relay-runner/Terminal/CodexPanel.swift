import Foundation

/// RR-643: Codex's slash-command views, read into the same `AgentPanel` the
/// Claude Code card draws (RR-641). Read from Codex's TUI source at
/// rust-v0.167.0 (openai/codex 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a):
/// the shared `ListSelectionView` (`/model` and its reasoning step,
/// `/permissions`, `/review`, `/agent`, `/skills`, `/theme`, `/feedback`),
/// the checkbox views (`/experimental`, `/statusline`, the skills toggle),
/// the text prompts (`custom_prompt_view`, `feedback_note_view`) and the
/// full-screen `/resume` picker. Each draws a bold title, dim subtitle lines,
/// an optional search line, rows under a "›" highlight with dim
/// descriptions, and a dim footer of "key verb" hints. `/mcp`, `/status` and
/// `/hooks` print into the history instead and keep the copied-output path.
/// Anything else is nil and keeps the snapshot fallback.
struct CodexPanelReader {
    let screen: AgentPromptScreen

    /// A card follows the panel through its nested views until Codex's
    /// composer is back.
    static let fingerprint = "codex-panel"

    private var rows: [String] { screen.rows }

    func panel() -> AgentPanel? {
        guard let (footerStart, hints) = footer() else { return nil }
        var bottom = footerStart
        while bottom > 0, rows[bottom - 1].trimmed.isEmpty { bottom -= 1 }
        // `/resume` draws a rule with its position over its footer.
        if bottom > 0, Self.isRule(rows[bottom - 1]) { bottom -= 1 }
        guard bottom > 0 else { return nil }

        // The footer always offers Esc, so the card always has a way out.
        let actions = hints.compactMap(Self.action)
        if let marker = (0..<bottom).last(where: { markerColumn($0) != nil }), let column = markerColumn(marker) {
            guard let title = (0..<marker).last(where: isTitle) else { return nil }
            // An approval or a question is the prompt readers' to answer.
            guard !rows[title..<bottom].contains(where: Self.isQuestion) else { return nil }
            // Codex's text prompts draw the same "›" in front of what is typed.
            if screen.cursor.row == marker, hints.contains(where: { $0.key == "enter" && $0.verb == "submit" }) {
                return inputPanel(title: title, row: marker, column: column, bottom: bottom, hints: hints,
                                  actions: actions)
            }
            return listPanel(title: title, marker: marker, column: column, bottom: bottom, hints: hints,
                             actions: actions)
        }
        return notePanel(bottom: bottom, hints: hints, actions: actions)
    }

    // MARK: Footer

    /// The footer's hints and the row they start on: "enter select · esc
    /// back", "Press enter to confirm or esc to go back", or `/resume`'s
    /// "enter resume   esc new   ⌃c quit", wrapped over up to three rows.
    /// Nil unless it offers Esc and Enter or Space, which Codex's composer
    /// footers ("? for shortcuts", "tab to queue message") never do.
    private func footer() -> (Int, [AgentPanel.Hint])? {
        guard let end = rows.lastIndex(where: { !$0.trimmed.isEmpty }) else { return nil }
        var found: (Int, [AgentPanel.Hint])?
        for count in 1...3 {
            let start = end - count + 1
            guard start >= 0, !rows[start].trimmed.isEmpty, rows[start].indentation() <= 2 else { break }
            if let hints = Self.hints(Array(rows[start...end])) { found = (start, hints) }
        }
        guard let found, found.1.count >= 2, found.1.contains(where: { $0.key == "esc" }),
              found.1.contains(where: { $0.key == "enter" || $0.key == "space" }) else { return nil }
        return found
    }

    static func hints(_ lines: [String]) -> [AgentPanel.Hint]? {
        let text = lines.map(\.trimmed).joined(separator: " ")
        let parts: [String]
        if text.hasPrefix("Press ") {
            parts = String(text.dropFirst(6)).components(separatedBy: " or ")
        } else if text.contains(" · ") {
            // A note on the right, such as "Vim: Insert", is not a hint.
            parts = lines.map { $0.trimmed.components(separatedBy: "   ")[0] }.joined(separator: " ")
                .components(separatedBy: "·")
        } else {
            parts = lines.flatMap { $0.trimmed.components(separatedBy: "   ") }
        }
        var hints: [AgentPanel.Hint] = []
        for part in parts.map(\.trimmed) where !part.isEmpty {
            guard let hint = hint(part) else { return nil }
            hints.append(hint)
        }
        return hints.isEmpty ? nil : hints
    }

    /// "space toggle", "enter to confirm", "⌃o dense": a key and its verb.
    private static func hint(_ part: String) -> AgentPanel.Hint? {
        var words = part.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        var key = words.removeFirst()
        // "ctrl + c quit".
        if key == "ctrl", words.count >= 3, words[0] == "+" {
            key = "ctrl+" + words[1]
            words.removeFirst(2)
        }
        guard let name = keyName(key) else { return nil }
        if words.first == "to" { words.removeFirst() }
        let verb = words.joined(separator: " ")
        return verb.isEmpty ? nil : .init(key: name, verb: verb)
    }

    /// A key as the card names it: `AgentPanelReader`'s names, with Codex's
    /// "⌃o", "left/right" and "space/enter" in them.
    static func keyName(_ key: String) -> String? {
        switch key {
        case "left/right", "←/→": return "←/→"
        case "up/down", "↑/↓": return "↑/↓"
        case "pgup/pgdn", "pgup", "pgdn": return key
        case "space/enter": return "space"
        case "⇧tab", "shift+tab", "shift-tab": return "shift+tab"
        case "backspace": return key
        default: break
        }
        var name = key
        if key.hasPrefix("⌃"), key.count == 2 { name = "ctrl+" + key.dropFirst().lowercased() }
        if AgentPanelReader.isNavigation(name) || AgentPanelReader.keys(name) != nil { return name }
        return nil
    }

    static func keys(_ name: String) -> [UInt8]? {
        name == "backspace" ? [127] : AgentPanelReader.keys(name)
    }

    /// A hint as a button. Esc leaves every Codex view; Ctrl+C would quit
    /// Codex itself, so it is not offered.
    static func action(_ hint: AgentPanel.Hint) -> AgentPanel.Action? {
        guard !AgentPanelReader.isNavigation(hint.key), !["↑/↓", "pgup/pgdn", "pgup", "pgdn"].contains(hint.key),
              hint.key != "ctrl+c", let keys = keys(hint.key) else { return nil }
        let role: AgentPanel.Action.Role = keys == [27] ? .dismiss : keys == AgentPromptPlan.enter ? .confirm : .other
        let verb = hint.verb
        return .init(title: verb.prefix(1).uppercased() + verb.dropFirst(), keys: keys, role: role)
    }

    // MARK: Rows

    /// The column of a "›" highlight that starts a row. History draws the
    /// person's own messages with a dim "›", so a dim one is not it.
    private func markerColumn(_ row: Int) -> Int? {
        let characters = Array(rows[row])
        guard let column = characters.firstIndex(where: { $0 != " " }), column <= 2,
              characters[column] == "›" || characters[column] == "⌄",
              column + 2 < characters.count, characters[column + 1] == " ", characters[column + 2] != " ",
              !AgentPromptScreen.covers(screen.muted, row: row, col: column) else { return nil }
        return column
    }

    /// Codex's titles are bold from end to end, at the panel's edge.
    private func isTitle(_ row: Int) -> Bool {
        markerColumn(row) == nil && rows[row].indentation() <= 2 && isBold(row, upTo: nil)
    }

    private static func isQuestion(_ row: String) -> Bool {
        let text = row.trimmed
        return text.hasPrefix("Do you want") || text.hasPrefix("Would you like")
    }

    /// `/resume`'s rule over its footer, "───── 1 / 6 · 100% ─".
    private static func isRule(_ row: String) -> Bool {
        let text = row.trimmed
        return text.count >= 20 && text.hasPrefix("──────────") && text.hasSuffix("─")
    }

    private func cells(_ row: Int, from column: Int = 0, upTo limit: Int?) -> [Int] {
        let characters = Array(rows[row])
        let end = min(limit ?? characters.count, characters.count)
        guard column < end else { return [] }
        return (column..<end).filter { characters[$0] != " " }
    }

    private func isBold(_ row: Int, upTo limit: Int?) -> Bool {
        let cells = cells(row, upTo: limit)
        return !cells.isEmpty && cells.allSatisfy { AgentPromptScreen.covers(screen.bold, row: row, col: $0) }
    }

    private func isMuted(_ row: Int, from column: Int = 0, upTo limit: Int?) -> Bool {
        let cells = cells(row, from: column, upTo: limit)
        return !cells.isEmpty && cells.allSatisfy { AgentPromptScreen.covers(screen.muted, row: row, col: $0) }
    }

    /// `/theme` draws its preview beside the list, its diff's line numbers
    /// ("12", "13 -") starting in one column in the right half; the panel
    /// stops there.
    private func sideColumn(_ range: Range<Int>) -> Int? {
        let width = rows.map(\.count).max() ?? 0
        var starts: [Int: Int] = [:]
        for row in range {
            for part in AgentPanelReader.segments(rows[row]).dropFirst()
            where part.range.lowerBound >= width / 2 - 2
                && part.text.range(of: #"^\d+( [+-])?$"#, options: .regularExpression) != nil {
                starts[part.range.lowerBound, default: 0] += 1
            }
        }
        return starts.filter { $0.value >= 3 }.keys.min()
    }

    // MARK: Panels

    private func listPanel(title: Int, marker: Int, column: Int, bottom: Int, hints: [AgentPanel.Hint],
                           actions: [AgentPanel.Action]) -> AgentPanel? {
        let side = sideColumn((title + 1)..<bottom)
        var body = ListBody(reader: self, labelColumn: column + 2, marker: marker, side: side)
        for row in (title + 1)..<bottom {
            guard body.read(row) else { return nil }
        }
        guard !body.rows.isEmpty, let highlighted = body.highlighted else { return nil }
        let subtitle = body.subtitle.isEmpty ? nil : body.subtitle.joined(separator: " ")
        return AgentPanel(
            title: line(title, upTo: side).trimmed, subtitle: subtitle, tabs: body.tabs, activeTab: body.activeTab,
            tabsFocused: false,
            blocks: body.blocks, rows: body.rows, highlighted: highlighted, listFocused: true, field: body.field,
            chooser: nil, controls: [], hints: hints, actions: actions
        )
    }

    /// `/rename` and `/review`'s custom instructions: a title over "› "
    /// and what is typed after it, the cursor in it.
    private func inputPanel(title: Int, row: Int, column: Int, bottom: Int, hints: [AgentPanel.Hint],
                            actions: [AgentPanel.Action]) -> AgentPanel? {
        var lines = [String(rows[row].dropFirst(column + 2))]
        var next = row + 1
        while next < bottom, !rows[next].trimmed.isEmpty, rows[next].indentation() >= column + 2 {
            lines.append(rows[next].trimmed)
            next += 1
        }
        let typed = lines.map(\.trimmed).joined(separator: " ")
        let placeholder = isMuted(row, from: column + 2, upTo: nil)
        let blocks = ((title + 1)..<row).filter { !rows[$0].trimmed.isEmpty }
            .map { AgentPanel.Block.text(rows[$0].trimmed, muted: isMuted($0, upTo: nil)) }
        let field = AgentPanel.Field(kind: .input, label: nil, text: placeholder ? "" : typed,
                                     placeholder: placeholder ? typed : nil, focused: true)
        return AgentPanel(
            title: rows[title].trimmed, subtitle: nil, tabs: [], activeTab: nil, tabsFocused: false,
            blocks: blocks + [.field], rows: [], highlighted: nil, listFocused: false, field: field, chooser: nil,
            controls: [], hints: hints, actions: actions
        )
    }

    /// `/feedback`'s note: rows behind a "▌" bar, the last of them what is
    /// typed, or its dim placeholder.
    private func notePanel(bottom: Int, hints: [AgentPanel.Hint], actions: [AgentPanel.Action]) -> AgentPanel? {
        var top = bottom
        while top > 0, rows[top - 1].hasPrefix("▌") { top -= 1 }
        guard top < bottom - 1 else { return nil }
        let lines = (top..<bottom).map { String(rows[$0].dropFirst()).trimmed }
        guard let inputStart = lines.lastIndex(where: \.isEmpty).map({ $0 + 1 }), inputStart < lines.count,
              !lines[0].isEmpty else { return nil }
        guard !(top..<bottom).map({ rows[$0] }).contains(where: Self.isQuestion) else { return nil }
        let typed = lines[inputStart...].joined(separator: " ")
        let placeholder = isMuted(top + inputStart, from: 1, upTo: nil)
        let blocks = lines[1..<inputStart].enumerated().filter { !$0.element.isEmpty }
            .map { AgentPanel.Block.text($0.element, muted: isMuted(top + 1 + $0.offset, from: 1, upTo: nil)) }
        let field = AgentPanel.Field(kind: .input, label: nil, text: placeholder ? "" : typed,
                                     placeholder: placeholder ? typed : nil, focused: true)
        return AgentPanel(
            title: lines[0], subtitle: nil, tabs: [], activeTab: nil, tabsFocused: false, blocks: blocks + [.field],
            rows: [], highlighted: nil, listFocused: false, field: field, chooser: nil, controls: [], hints: hints,
            actions: actions
        )
    }

    fileprivate func line(_ row: Int, upTo limit: Int?) -> String {
        guard let limit else { return rows[row] }
        return String(String(rows[row].prefix(limit)).reversed().drop(while: { $0 == " " }).reversed())
    }

    // MARK: Body

    /// Reads a list view's rows under its title, one screen row at a time:
    /// the dim subtitle, the search line, the list with descriptions that
    /// wrap and notes under rows, and what follows the list.
    private struct ListBody {
        let reader: CodexPanelReader
        let labelColumn: Int
        let marker: Int
        let side: Int?

        var blocks: [AgentPanel.Block] = []
        var rows: [AgentPanel.Row] = []
        var highlighted: Int?
        var field: AgentPanel.Field?
        var subtitle: [String] = []
        var tabs: [String] = []
        var activeTab: Int?

        private var inList = false
        private var listEnded = false
        /// The subtitle is the dim lines straight under the title.
        private var subtitleOpen = true
        /// The row the line before belonged to, and where its description starts.
        private var lastRow: Int?
        private var detailColumn: Int?
        /// A blank line in the list: `/resume` puts one between sessions,
        /// with a note under each.
        private var afterGap = false
        private var hasNotes = false
        private var headerLines = 0

        init(reader: CodexPanelReader, labelColumn: Int, marker: Int, side: Int?) {
            self.reader = reader
            self.labelColumn = labelColumn
            self.marker = marker
            self.side = side
        }

        private var screen: AgentPromptScreen { reader.screen }

        /// False when the row says this is not a panel after all.
        mutating func read(_ row: Int) -> Bool {
            let line = reader.line(row, upTo: side)
            let text = line.trimmed
            if text.isEmpty {
                subtitleOpen = false
                if inList {
                    afterGap = true
                    lastRow = nil
                }
                return true
            }
            let muted = reader.isMuted(row, upTo: side)
            if let more = Self.scroll(line, labelColumn: labelColumn) {
                blocks.append(.more(more))
                if inList, more.hasPrefix("↓") { listEnded = true }
                inList = true
                lastRow = nil
                return true
            }
            if text.count >= 10, text.allSatisfy({ $0 == "─" }) {
                blocks.append(.rule)
                lastRow = nil
                return true
            }
            if !inList {
                // History above a panel whose title was not found reads as a long header.
                headerLines += 1
                guard headerLines <= 8 else { return false }
            }
            if !inList, subtitleOpen, muted, !Self.isPlaceholder(text) {
                subtitle.append(text)
                return true
            }
            subtitleOpen = false
            if !listEnded, row == marker || Self.hasRowPrefix(line, at: labelColumn) {
                appendRow(row, line: line, muted: muted)
                return true
            }
            if !inList {
                if field == nil, muted, Self.isPlaceholder(text) {
                    field = .init(kind: .search, label: nil, text: "", placeholder: text, focused: true)
                    blocks.append(.field)
                } else if field == nil, !muted, AgentPanelReader.segments(line).count == 1,
                          line.indentation() <= labelColumn, nextIsGap(row) {
                    // What is typed into the search: `/resume` says "Search: …".
                    var typed = text
                    for prefix in ["Search: ", "Search › "] where typed.hasPrefix(prefix) {
                        typed = String(typed.dropFirst(prefix.count))
                    }
                    field = .init(kind: .search, label: nil, text: typed, placeholder: nil, focused: true)
                    blocks.append(.field)
                } else if tabs.isEmpty, let found = tabBar(row, line: line) {
                    tabs = found.tabs
                    activeTab = found.active
                } else if !muted, line.indentation() >= labelColumn {
                    appendRow(row, line: line, muted: muted)
                } else {
                    blocks.append(.text(text, muted: muted))
                }
                return true
            }
            if listEnded {
                blocks.append(.text(text, muted: muted))
                return true
            }
            if let index = lastRow {
                let indent = line.indentation()
                if let detailColumn, indent >= detailColumn {
                    // A description wraps under itself.
                    let previous = rows[index]
                    rows[index] = Self.row(previous, detail: [previous.detail, text].compactMap { $0 }
                        .joined(separator: " "))
                } else if muted {
                    // `/resume`'s age, folder and branch under a session.
                    let previous = rows[index]
                    let note = AgentPanelReader.segments(line).map(\.text).joined(separator: " · ")
                    rows[index] = Self.row(previous, note: [previous.note, note].compactMap { $0 }
                        .joined(separator: " "))
                    hasNotes = true
                } else if indent > labelColumn {
                    // A long name wraps under itself.
                    let previous = rows[index]
                    rows[index] = Self.row(previous, label: previous.label + " " + text)
                } else {
                    appendRow(row, line: line, muted: muted)
                }
                return true
            }
            if afterGap, !hasNotes {
                // Past the list: a note such as `/statusline`'s preview.
                listEnded = true
                blocks.append(.text(text, muted: muted))
            } else if !muted, line.indentation() >= labelColumn {
                appendRow(row, line: line, muted: muted)
            } else {
                blocks.append(.text(text, muted: muted))
            }
            return true
        }

        private mutating func appendRow(_ row: Int, line: String, muted: Bool) {
            inList = true
            afterGap = false
            let start = row == marker ? labelColumn : min(labelColumn, line.indentation())
            let (parsed, detailStart) = Self.parse(line, from: start, disabled: muted)
            rows.append(parsed)
            if row == marker { highlighted = rows.count - 1 }
            blocks.append(.row(rows.count - 1))
            lastRow = rows.count - 1
            detailColumn = detailStart
        }

        /// " All   Common   Customized (3)   ›": short names apart, the one
        /// showing drawn bold. `/resume`'s "Filter:  Cwd  All" is not one.
        private func tabBar(_ row: Int, line: String) -> (tabs: [String], active: Int?)? {
            let parts = AgentPanelReader.segments(line).filter { !["›", "‹"].contains($0.text) }
            guard parts.count >= 3, parts.allSatisfy({ $0.text.split(separator: " ").count <= 3 && !$0.text.contains(":") })
            else { return nil }
            let active = parts.firstIndex { AgentPanelReader.overlaps(screen.bold[row], $0.range) }
            return (parts.map(\.text), active)
        }

        /// The row's next line, if any, is blank or a scroll mark: what
        /// Codex leaves between its search line and the list.
        private func nextIsGap(_ row: Int) -> Bool {
            guard row + 1 < reader.rows.count else { return false }
            let next = reader.line(row + 1, upTo: side)
            return next.trimmed.isEmpty || Self.scroll(next, labelColumn: labelColumn) != nil
        }

        /// "↑", "↓ more": the list goes on past what is drawn.
        static func scroll(_ line: String, labelColumn: Int) -> String? {
            let text = line.trimmed
            guard line.indentation() < labelColumn, ["↑", "↓", "↑ more", "↓ more"].contains(text) else { return nil }
            return text.count == 1 ? text + " more" : text
        }

        static func isPlaceholder(_ text: String) -> Bool {
            text.hasPrefix("Type to ") || text.hasPrefix("Search") || text.hasSuffix("...") || text.hasSuffix("…")
        }

        /// "2. GPT-6-Sol", "[x] Shell tool": a numbered or checkbox row.
        static func hasRowPrefix(_ line: String, at column: Int) -> Bool {
            guard line.indentation() >= column else { return false }
            let text = String(line.dropFirst(column))
            return text.range(of: #"^(\d+\.\s|\[[ xX✓✔]\]\s)"#, options: .regularExpression) != nil
        }

        /// "1. Ask for approval (current)  Read and edit…", "[x] Shell tool  Allow…",
        /// "1. • /root/review  0000…": the row and where its description starts.
        static func parse(_ line: String, from column: Int, disabled: Bool) -> (AgentPanel.Row, Int?) {
            let characters = Array(line)
            var start = min(column, characters.count)
            var text = String(characters[start...])
            func drop(_ count: Int) {
                text = String(text.dropFirst(count))
                start += count
                let spaces = text.prefix(while: { $0 == " " }).count
                text = String(text.dropFirst(spaces))
                start += spaces
            }
            if let range = text.range(of: #"^\d+\.\s"#, options: .regularExpression) {
                drop(text.distance(from: text.startIndex, to: range.upperBound))
            }
            var checked: Bool?
            if let range = text.range(of: #"^\[[ xX✓✔]\]\s"#, options: .regularExpression) {
                checked = text[text.index(after: text.startIndex)] != " "
                drop(text.distance(from: text.startIndex, to: range.upperBound))
            }
            var mark: String?
            if let first = text.first, ["•", "●", "○", "◉", "✔", "✓", "⚠", "×"].contains(first),
               text.dropFirst().first == " " {
                mark = String(first)
                drop(1)
            }
            let parts = AgentPanelReader.segments(text)
            var label = parts.first?.text ?? text.trimmed
            var current = false
            if label.hasSuffix(" (current)") {
                current = true
                label = String(label.dropLast(10))
            }
            var isDisabled = disabled
            if label.hasSuffix(" (disabled)") {
                isDisabled = true
                label = String(label.dropLast(11))
            }
            let detail = parts.dropFirst().map(\.text).joined(separator: " · ")
            let detailStart = parts.count > 1 ? start + parts[1].range.lowerBound : nil
            return (.init(label: label, detail: detail.isEmpty ? nil : detail, note: nil, mark: mark, checked: checked,
                          current: current, disabled: isDisabled), detailStart)
        }

        static func row(_ row: AgentPanel.Row, label: String? = nil, detail: String? = nil, note: String? = nil)
            -> AgentPanel.Row {
            .init(label: label ?? row.label, detail: detail ?? row.detail, note: note ?? row.note, mark: row.mark,
                  checked: row.checked, current: row.current, disabled: row.disabled)
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespaces) }

    func indentation() -> Int { prefix(while: { $0 == " " }).count }
}
