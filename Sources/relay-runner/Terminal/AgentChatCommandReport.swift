import Foundation

/// RR-642: what a command that only prints (Claude Code's `/context`,
/// `/cost`, `/stats` and changelog, its `/copy` and `/export` confirmations,
/// Codex's `/status` and `/diff`) printed, as parts the chat draws with its
/// own bars, tables and Markdown instead of a copy of the terminal. Output it
/// does not recognise keeps its fixed-width block.
struct AgentChatCommandReport: Codable, Equatable {
    enum Part: Codable, Equatable {
        /// A share used, drawn as a bar.
        case meter(Meter)
        /// Name and value pairs, under an optional title.
        case fields(title: String?, fields: [Field])
        case table(title: String?, header: [String], rows: [[String]])
        /// Text the chat lays out as Markdown.
        case markdown(String)
        /// A long list, folded behind its title until opened.
        case list(title: String, groups: [Group])
        /// Text that is a picture, such as a heatmap, kept fixed-width.
        case picture(String)
        case diff([AgentChatDiffLine])
    }

    struct Meter: Codable, Equatable {
        var title: String
        /// The figure as printed: "49.9k / 500k tokens", "55% left".
        var value: String
        var detail: String?
        /// The share used, 0…100, which the bar fills.
        var used: Double
    }

    struct Field: Codable, Equatable {
        var name: String
        var value: String
    }

    struct Group: Codable, Equatable {
        var name: String?
        var items: [String]
    }

    var parts: [Part]

    /// The report for a command's printed text; nil when it is none the chat knows.
    static func parse(_ text: String) -> AgentChatCommandReport? {
        let lines = text.components(separatedBy: "\n")
        let parts = context(lines) ?? codexDiff(lines) ?? codexStatus(lines) ?? changelog(lines)
            ?? confirmation(text) ?? claudePanel(lines)
        return parts.flatMap { $0.isEmpty ? nil : AgentChatCommandReport(parts: $0) }
    }

    // MARK: Claude Code `/context`

    /// "Context usage", then its grid of cells with the model, the tokens
    /// used and each category to its right; `/context all` adds the lists of
    /// MCP tools, memory files and skills, each under a title.
    private static func context(_ lines: [String]) -> [Part]? {
        guard lines.first.map(trim) == "Context usage" else { return nil }
        var right: [String] = []
        var index = 1
        // The grid ends at the first empty row; its own rows are never empty.
        while index < lines.count, !trim(lines[index]).isEmpty {
            right.append(trim(String(lines[index].drop(while: { gridCells.contains($0) || $0 == " " }))))
            index += 1
        }
        guard let usage = right.firstIndex(where: { match(usagePattern, $0) != nil }),
              let figures = match(usagePattern, right[usage]) else { return nil }
        var parts: [Part] = []
        let model = right[..<usage].filter { !$0.isEmpty }
        parts.append(.meter(Meter(title: model.first ?? "Context", value: "\(figures[0]) / \(figures[1]) tokens",
                                  detail: model.dropFirst().first, used: Double(figures[2]) ?? 0)))
        var title: String?
        var rows: [[String]] = []
        for line in right[(usage + 1)...] where !line.isEmpty {
            if let category = match(categoryPattern, line) {
                rows.append([category[0], category[1], category[2] + "%"])
            } else if rows.isEmpty {
                title = line
            }
        }
        if !rows.isEmpty { parts.append(.table(title: title, header: ["Category", "Tokens", "Share"], rows: rows)) }
        parts += contextLists(Array(lines[index...]))
        return parts
    }

    private static let gridCells: Set<Character> = ["⛁", "⛀", "⛶", "⛝"]
    private static let usagePattern = #"^([\d.]+[kKmM]?)\s*/\s*([\d.]+[kKmM]?) tokens \(([\d.]+)%\)$"#
    private static let categoryPattern = #"^(.+?): ([\d.]+[kKmM]?) \(([\d.]+)%\)$"#

    /// What follows the grid: settings as fields, notes as text, and each
    /// list ("MCP tools · /mcp", with its "Loaded" and "Available" groups) folded.
    private static func contextLists(_ lines: [String]) -> [Part] {
        var parts: [Part] = []
        var fieldsSeen: [Field] = []
        var notes: [String] = []
        var list: (title: String, groups: [Group])?

        func flushList() {
            if let open = list { parts.append(.list(title: open.title, groups: open.groups)) }
            list = nil
        }
        let shown = lines.map(trim).filter { !$0.isEmpty }
        for (index, line) in shown.enumerated() {
            let next: String? = index + 1 < shown.count ? shown[index + 1] : nil
            let nextIsItem = next.map { Self.isTreeItem($0) } ?? false
            if isTreeItem(line) {
                let item = trim(String(line.dropFirst()))
                if list == nil { list = ("Details", []) }
                if list!.groups.isEmpty { list!.groups.append(Group(name: nil, items: [])) }
                list!.groups[list!.groups.count - 1].items.append(item)
            } else if line.contains(" · /") || (nextIsItem && list == nil) {
                // A list's title: "MCP tools · /mcp (loaded on-demand)".
                flushList()
                list = (line, [])
            } else if nextIsItem {
                // A group in the list: "Loaded", "Available".
                list!.groups.append(Group(name: line, items: []))
            } else if let found = fields(line) {
                fieldsSeen += found
            } else {
                notes.append(line)
            }
        }
        flushList()
        var head: [Part] = []
        if !fieldsSeen.isEmpty { head.append(.fields(title: nil, fields: fieldsSeen)) }
        if !notes.isEmpty { head.append(.markdown(notes.joined(separator: "\n"))) }
        return head + parts.compactMap { part in
            // A group left without items is no group.
            guard case .list(let title, let groups) = part else { return part }
            let kept = groups.filter { !$0.items.isEmpty }
            return kept.isEmpty ? nil : .list(title: title, groups: kept)
        }
    }

    private static func isTreeItem(_ line: String) -> Bool {
        line.hasPrefix("├") || line.hasPrefix("└")
    }

    // MARK: Codex `/diff`

    /// Codex shows `git diff --color` in a pager titled "D I F F" (openai/codex
    /// rust-v0.167.0, `tui/src/app/event_dispatch.rs`); the chat gets its rows
    /// with the pager's title, filler rows, scroll rule and key hints.
    private static func codexDiff(_ lines: [String]) -> [Part]? {
        let titled = lines.contains { trim($0).hasPrefix("/ D I F F") }
        guard titled || lines.contains(where: { $0.hasPrefix("diff --git ") }) else { return nil }
        var diff: [AgentChatDiffLine] = []
        var notes: [String] = []
        for line in lines {
            let shown = trim(line)
            if shown.hasPrefix("/ D I F F") || shown == "~" || isPagerRule(shown) || isPagerHint(shown) { continue }
            if line.hasPrefix("diff --git ") {
                let path = line.components(separatedBy: " b/").last ?? String(line.dropFirst(11))
                diff.append(AgentChatDiffLine(kind: .header, text: path))
            } else if ["index ", "--- ", "+++ ", "new file mode", "deleted file mode", "old mode", "new mode",
                       "similarity index", "rename from", "rename to", "Binary files"].contains(where: line.hasPrefix) {
                continue
            } else if line.hasPrefix("@@") || line.hasPrefix("\\ ") {
                diff.append(AgentChatDiffLine(kind: .more, text: line))
            } else if line.hasPrefix("+") {
                diff.append(AgentChatDiffLine(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-") {
                diff.append(AgentChatDiffLine(kind: .removed, text: String(line.dropFirst())))
            } else if line.hasPrefix(" ") {
                diff.append(AgentChatDiffLine(kind: .context, text: String(line.dropFirst())))
            } else if !shown.isEmpty, diff.isEmpty {
                notes.append(shown)
            }
        }
        if !diff.isEmpty { return [.diff(diff)] }
        return titled && !notes.isEmpty ? [.markdown(notes.joined(separator: "\n"))] : nil
    }

    /// "──────── 100% ─", under a pager's page.
    private static func isPagerRule(_ line: String) -> Bool {
        line.hasPrefix("─") && line.hasSuffix("─") && line.contains("%")
    }

    private static func isPagerHint(_ line: String) -> Bool {
        line.contains("to scroll") || line == "q close" || line.hasPrefix("q close") || line.hasPrefix("q to quit")
    }

    // MARK: Codex `/status`

    /// ">_ OpenAI Codex (v…)", a note, then its fields, the limits drawn as
    /// bars (openai/codex rust-v0.167.0, `tui/src/status/card.rs` and its
    /// snapshots).
    private static func codexStatus(_ lines: [String]) -> [Part]? {
        guard let header = lines.firstIndex(where: { trim($0).hasPrefix(">_ OpenAI Codex") }) else { return nil }
        let title = trim(String(trim(lines[header]).dropFirst(2)))
        let rest = lines.enumerated().filter { $0.offset != header && trim($0.element) != "/status" }.map(\.element)
        let parts = panel(rest)
        guard parts.contains(where: { if case .fields = $0 { return true }; return false }) else { return nil }
        return [.markdown("### " + title)] + parts
    }

    // MARK: Claude Code changelog

    /// The changelog panel `/release-notes` and `/changelog` open: a version
    /// and what it changed on each row.
    private static func changelog(_ lines: [String]) -> [Part]? {
        guard lines.first.map(trim) == "Changelog" else { return nil }
        var rows: [String] = []
        var notes: [String] = []
        for line in lines.dropFirst().map(trim) where !line.isEmpty && !line.hasPrefix("⌕") {
            let row = line.hasPrefix("❯") ? trim(String(line.dropFirst())) : line
            if row.hasPrefix("─") {
                let note = trim(String(row.drop(while: { $0 == "─" })))
                if !note.isEmpty { notes.append(note) }
            } else if row.hasPrefix("↓"), let count = row.split(separator: " ").dropFirst().first {
                notes.append("\(count) older versions in the terminal")
            } else if let cells = columns(row), cells.count == 2 {
                rows.append("| \(cells[0]) | \(cells[1]) |")
            } else {
                notes.append(row)
            }
        }
        guard !rows.isEmpty else { return nil }
        let table = (["### Changelog", "", "| Version | Changes |", "| --- | --- |"] + rows).joined(separator: "\n")
        return [.markdown(([table] + notes).joined(separator: "\n\n"))]
    }

    // MARK: Claude Code confirmations

    /// What `/copy` and `/export` print when they finish, as text rather
    /// than a terminal block.
    private static func confirmation(_ text: String) -> [Part]? {
        let shown = trim(text)
        let known = ["Conversation exported to", "Conversation copied", "Export cancelled",
                     "No assistant message to copy", "Copied to clipboard", "Copied "]
        guard !shown.contains("\n\n"), shown.count <= 400, known.contains(where: shown.hasPrefix) else { return nil }
        // A path the terminal wrapped is joined again.
        return [.markdown(shown.components(separatedBy: "\n").map(trim).joined())]
    }

    // MARK: Claude Code settings panels (`/cost`, `/stats`, `/usage`)

    /// The Usage and Stats tabs `/cost`, `/stats` and `/usage` open, and the
    /// older printed `/cost`: recognised by their figures.
    private static func claudePanel(_ lines: [String]) -> [Part]? {
        let marks = ["Estimated cost:", "Total cost:", "Total tokens:", "Favorite model:"]
        guard lines.contains(where: { line in
            marks.contains(where: line.contains) || match(usedBarPattern, trim(line)) != nil
        }) else { return nil }
        return panel(lines)
    }

    private static let usedBarPattern = #"^[█▉▊▋▌▍▎▏┃ ]*?([\d.]+)% used$"#
    private static let fieldMeterPattern = #"^(?:\[[█▉▊▋▌▍▎▏░▒▓ ]*\]\s*)?([\d.]+)% (left|used)\b\s*(.*)$"#

    /// A panel's lines as parts: fields (one or two to a line), bars for the
    /// shares used, column tables, pictures such as the activity heatmap, and
    /// the rest as text. A line straight above a block titles it.
    private static func panel(_ lines: [String]) -> [Part] {
        var parts: [Part] = []
        var notes: [String] = []
        var group: (title: String?, fields: [Field])?
        /// The note straight above the current line, with no empty line between.
        var titleCandidate: String?
        var lastWasField = false

        func flushNotes() {
            while notes.last == "" { notes.removeLast() }
            if !notes.isEmpty { parts.append(.markdown(notes.joined(separator: "\n"))) }
            notes = []
        }
        func flushGroup() {
            if let open = group, !open.fields.isEmpty { parts.append(.fields(title: open.title, fields: open.fields)) }
            group = nil
        }
        /// The note above a new block becomes its title.
        func takeTitle() -> String? {
            guard let title = titleCandidate, notes.last == title else { return nil }
            notes.removeLast()
            titleCandidate = nil
            return title
        }

        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let line = trim(raw)
            index += 1
            if line.isEmpty {
                if !notes.isEmpty, notes.last != "" { notes.append("") }
                flushGroup()
                titleCandidate = nil
                lastWasField = false
                continue
            }
            let indent = raw.prefix(while: { $0 == " " }).count
            // A wrapped value or sentence carries on the line above it.
            if indent >= 4, fields(line) == nil, !isPicture(line), match(usedBarPattern, line) == nil {
                if lastWasField, var open = group, !open.fields.isEmpty {
                    open.fields[open.fields.count - 1].value += " " + line
                    group = open
                    continue
                }
                if let last = notes.last, !last.isEmpty {
                    notes[notes.count - 1] = last + " " + line
                    continue
                }
            }
            if let bar = match(usedBarPattern, line) {
                let title = takeTitle()
                flushNotes()
                flushGroup()
                var detail: String?
                if index < lines.count, trim(lines[index]).hasPrefix("Resets") {
                    detail = trim(lines[index])
                    index += 1
                }
                parts.append(.meter(Meter(title: title ?? "Usage", value: "\(bar[0])% used", detail: detail,
                                          used: Double(bar[0]) ?? 0)))
                lastWasField = false
                continue
            }
            if let found = fields(line) {
                for field in found {
                    if let meter = meter(field) {
                        flushNotes()
                        flushGroup()
                        parts.append(.meter(meter))
                    } else {
                        if group == nil {
                            let title = takeTitle()
                            flushNotes()
                            group = (title, [])
                        }
                        group!.fields.append(field)
                    }
                }
                lastWasField = true
                titleCandidate = nil
                continue
            }
            lastWasField = false
            if isPicture(line) {
                var picture = [raw]
                // The months over a heatmap belong to it, at their own indentation.
                if index >= 2, let above = notes.last, isMonthRow(above), trim(lines[index - 2]) == above {
                    notes.removeLast()
                    picture.insert(lines[index - 2], at: 0)
                }
                while index < lines.count, isPicture(trim(lines[index])) || trim(lines[index]).isEmpty
                        && index + 1 < lines.count && isPicture(trim(lines[index + 1])) {
                    picture.append(lines[index])
                    index += 1
                }
                if index + 1 < lines.count, trim(lines[index]).isEmpty, isLegend(trim(lines[index + 1])) {
                    picture += ["", lines[index + 1]]
                    index += 2
                }
                flushNotes()
                flushGroup()
                parts.append(.picture(dedented(picture)))
                titleCandidate = nil
                continue
            }
            if let header = columns(line), header.count >= 2, header[0].first?.isNumber == false,
               index < lines.count, columns(trim(lines[index]))?.count == header.count {
                var rows: [[String]] = []
                while index < lines.count, let cells = columns(trim(lines[index])), cells.count == header.count {
                    rows.append(cells)
                    index += 1
                }
                flushNotes()
                flushGroup()
                parts.append(.table(title: nil, header: header, rows: rows))
                titleCandidate = nil
                continue
            }
            flushGroup()
            notes.append(line)
            titleCandidate = line
        }
        flushNotes()
        flushGroup()
        return parts
    }

    /// A field whose value is a share: "55% left (resets 09:25)", with or
    /// without Codex's `[███░░]` bar, as a bar that fills with what is used.
    private static func meter(_ field: Field) -> Meter? {
        guard let found = match(fieldMeterPattern, field.value), let share = Double(found[0]) else { return nil }
        var detail = trim(found[2])
        if detail.hasPrefix("("), detail.hasSuffix(")") { detail = String(detail.dropFirst().dropLast()) }
        return Meter(title: field.name, value: "\(found[0])% \(found[1])", detail: detail.isEmpty ? nil : detail,
                     used: found[1] == "left" ? 100 - share : share)
    }

    /// "Name: value", or two of them apart on one line; nil for anything else.
    static func fields(_ line: String) -> [Field]? {
        let chunks = line.replacingOccurrences(of: #"\s{3,}"#, with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}").map(String.init)
        if chunks.count > 1 {
            let found = chunks.compactMap(field)
            if found.count == chunks.count { return found }
        }
        return field(line).map { [$0] }
    }

    private static func field(_ text: String) -> Field? {
        guard let colon = text.range(of: ": ") else { return nil }
        let name = trim(String(text[..<colon.lowerBound]))
        let value = trim(String(text[colon.upperBound...]))
        guard !name.isEmpty, !value.isEmpty, name.count <= 32, name.split(separator: " ").count <= 4,
              name.first.map({ $0.isLetter || $0.isNumber }) == true, !name.contains("  ") else { return nil }
        return Field(name: name, value: value)
    }

    /// Cells two or more spaces apart.
    private static func columns(_ line: String) -> [String]? {
        let cells = line.replacingOccurrences(of: #"\s{2,}"#, with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}").map { trim(String($0)) }
        return cells.count >= 2 ? cells : nil
    }

    private static let shades: Set<Character> = ["·", "░", "▒", "▓", "█"]

    private static func isPicture(_ line: String) -> Bool {
        line.filter { shades.contains($0) }.count >= 10
    }

    private static func isMonthRow(_ line: String) -> Bool {
        let months: Set<String> = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let words = line.split(separator: " ").map(String.init)
        return words.count >= 3 && words.allSatisfy(months.contains)
    }

    private static func isLegend(_ line: String) -> Bool {
        line.hasPrefix("Less") && line.hasSuffix("More")
    }

    // MARK: Helpers

    private static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces)
    }

    /// The lines without the indentation they all share.
    private static func dedented(_ lines: [String]) -> String {
        let indent = lines.filter { !trim($0).isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return lines.map { trim($0).isEmpty ? "" : String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    private static let expressions: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues:
        [usagePattern, categoryPattern, usedBarPattern, fieldMeterPattern].compactMap { pattern in
            (try? NSRegularExpression(pattern: pattern)).map { (pattern, $0) }
        })

    /// The capture groups of `pattern`'s match on the whole of `text`.
    private static func match(_ pattern: String, _ text: String) -> [String]? {
        guard let expression = expressions[pattern],
              let found = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<found.numberOfRanges).map { group in
            Range(found.range(at: group), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
