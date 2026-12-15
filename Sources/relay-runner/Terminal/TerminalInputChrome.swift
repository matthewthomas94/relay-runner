import AppKit
import SwiftTerm

/// RR-632: where the hosted CLI's own input starts on screen, read from the
/// rendered grid, so the chat's split can show the terminal as output only.
///
/// Everything from that row down is the CLI's input: its prompt, the rules
/// around it and the status line under it, then blank rows. Claude Code and
/// Codex draw it differently, so each is measured its own way:
///
/// - Claude Code frames its prompt with full-width `─` rules: a rule, a row
///   starting `❯ `, any wrapped prompt rows, then a closing rule, with the
///   status lines ("⏵⏵ bypass permissions on", "esc to interrupt") below it.
///   It is found by its shape, from the bottom of the screen up, because the
///   box is always the lowest thing Claude Code draws.
/// - Codex starts its composer at a row beginning `› ` with a padding row above
///   it and its footer below. Codex also marks the user's past turns with `›`,
///   so the composer is the one holding the cursor.
///
/// When neither shape is on screen, as while the CLI asks an approval
/// question in its place, nothing is hidden: the question is the terminal's
/// to show.
enum RelayInputChrome {
    static func firstRow(
        style: RelayPromptLayout.Style,
        cols: Int,
        rows: Int,
        cursor: RelayPromptLayout.Position,
        cell: (_ col: Int, _ row: Int) -> RelayPromptLayout.Cell?
    ) -> Int? {
        guard cols > 2, rows > 2 else { return nil }
        func character(_ col: Int, _ row: Int) -> Character { cell(col, row)?.character ?? " " }
        func isBlank(_ col: Int, _ row: Int) -> Bool {
            let mark = character(col, row)
            return mark == " " || mark == "\0" || mark == "\u{00A0}"
        }
        func marginIsBlank(_ row: Int) -> Bool { isBlank(0, row) && isBlank(1, row) }
        func rowIsBlank(_ row: Int) -> Bool { (0..<cols).allSatisfy { isBlank($0, row) } }
        func startsPrompt(_ row: Int, glyph: Character) -> Bool {
            character(0, row) == glyph && isBlank(1, row)
        }

        switch style {
        case .claude:
            // A label may sit inside a rule: a row that is mostly `─`, or one
            // that runs `─` from edge to edge around a label, as Claude Code
            // names the session in the box's top rule (user, 2026-12-15: in
            // a narrow pane the label took most of the rule, and the box showed).
            func isRule(_ row: Int) -> Bool {
                guard character(0, row) == "─" else { return false }
                return character(cols - 1, row) == "─"
                    || (0..<cols).filter { character($0, row) == "─" }.count * 2 >= cols
            }
            func closes(_ top: Int) -> Bool {
                var row = top + 2
                while row < rows {
                    if isRule(row) { return true }
                    guard marginIsBlank(row) else { return false }
                    row += 1
                }
                return false
            }
            for top in stride(from: rows - 3, through: 0, by: -1)
            where isRule(top) && startsPrompt(top + 1, glyph: "❯") && closes(top) {
                return top
            }
            return nil
        case .codex:
            guard (0..<rows).contains(cursor.row) else { return nil }
            var row = cursor.row
            while !startsPrompt(row, glyph: "›") {
                guard row > 0, marginIsBlank(row) else { return nil }
                row -= 1
            }
            // The composer's padding row above its prompt is part of it.
            return row > 0 && rowIsBlank(row - 1) ? row - 1 : row
        }
    }
}

extension RelayTerminalView {
    /// RR-632: how many rows at the bottom of the visible grid are the CLI's
    /// input while output only is shown; 0 otherwise.
    var hiddenInputRows: Int {
        guard hidesInputChrome, let line = inputChromeLine else { return 0 }
        let rows = getTerminal().rows
        let visibleRow = line - getTerminal().getTopVisibleRow()
        return max(0, min(rows, rows - visibleRow))
    }

    /// The height those rows take, in this view's points.
    var hiddenInputHeight: CGFloat {
        let rows = getTerminal().rows
        guard rows > 0 else { return 0 }
        return CGFloat(hiddenInputRows) * getOptimalFrameSize().height / CGFloat(rows)
    }

    /// New output, a scroll or a resize may have moved the input; measure
    /// once the screen settles, not on every chunk of output.
    func scheduleInputChromeMeasure() {
        guard hidesInputChrome, inputChromeMeasure == nil else { return }
        let measure = DispatchWorkItem { [weak self] in
            self?.inputChromeMeasure = nil
            self?.measureInputChrome()
        }
        inputChromeMeasure = measure
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: measure)
    }

    /// Reads where the input starts. Only the newest screen shows it; while
    /// the user reads scrollback, the last reading is kept and follows the
    /// scroll, so the input stays hidden as it scrolls into view.
    func measureInputChrome() {
        inputChromeMeasure?.cancel()
        inputChromeMeasure = nil
        var line = inputChromeLine
        if !hidesInputChrome {
            line = nil
        } else if isShowingLatestOutput, let promptStyle {
            let terminal = getTerminal()
            let cursor = terminal.getCursorLocation()
            line = RelayInputChrome.firstRow(
                style: promptStyle,
                cols: terminal.cols,
                rows: terminal.rows,
                cursor: .init(col: cursor.x, row: cursor.y),
                cell: promptCell
            ).map { terminal.getTopVisibleRow() + $0 }
            // Just after a resize the CLI's input is half redrawn, so its
            // shape is not found: keep the same rows hidden from the bottom
            // and look again once it settles, instead of flashing it.
            if line == nil, reportedHiddenInputRows > 0,
               let resized = lastInputChromeResize, Date().timeIntervalSince(resized) < 1 {
                line = terminal.getTopVisibleRow() + terminal.rows - reportedHiddenInputRows
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.scheduleInputChromeMeasure()
                }
            }
        }
        inputChromeLine = line
        let hidden = hiddenInputRows
        if hidden != reportedHiddenInputRows {
            reportedHiddenInputRows = hidden
            onInputChromeChange?()
        }
    }
}
