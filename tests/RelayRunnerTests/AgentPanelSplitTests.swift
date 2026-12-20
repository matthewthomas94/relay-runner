import AppKit
import RelayRemoteProtocol
import SwiftTerm
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-632: the Agents panel's chat beside the live terminal or the browser.
/// The split shows the terminal as output only, so the CLI's prompt, input
/// rules and status line are measured from the rendered grid and cut off;
/// narrow windows and a panel with no session follow their own rules.
final class AgentPanelSplitTests: XCTestCase {
    // MARK: Arrangement

    /// The browser is on the right; the left is the chat, or the terminal
    /// when Settings asks (user, 2026-12-15). The terminal comes to the right
    /// only while the agent waits on it. A panel without room for both shows
    /// the left alone, and with no session the terminal's empty state fills it.
    func testTheBrowserIsOnTheRightAndTheSettingPutsTheTerminalInTheChatsPlace() {
        let minimum = AgentPanelLayout.splitMinWidth
        XCTAssertEqual(minimum, 380 + 1 + 320)
        func arrangement(live: Bool = true, terminal: Bool = false, needed: Bool = false, width: CGFloat) -> AgentPanelLayout.Arrangement {
            AgentPanelLayout.arrangement(live: live, terminalInsteadOfChat: terminal, terminalNeeded: needed, width: width)
        }
        XCTAssertEqual(arrangement(width: minimum), .split(.browser))
        XCTAssertEqual(arrangement(width: 2900), .split(.browser))
        XCTAssertEqual(arrangement(needed: true, width: 2900), .split(.terminal), "The terminal comes in to be answered")
        XCTAssertEqual(arrangement(width: minimum - 1), .chatOnly)
        XCTAssertEqual(arrangement(terminal: true, width: 2900), .terminalBeside)
        XCTAssertEqual(arrangement(terminal: true, needed: true, width: 2900), .terminalBeside)
        XCTAssertEqual(arrangement(terminal: true, width: minimum - 1), .terminalOnly)
        for width: CGFloat in [500, minimum, 2900] {
            XCTAssertEqual(arrangement(live: false, width: width), .terminalOnly)
            XCTAssertEqual(arrangement(live: false, terminal: true, width: width), .terminalOnly)
        }
    }

    func testEachArrangementShowsItsPanes() {
        typealias A = AgentPanelLayout.Arrangement
        XCTAssertTrue(A.split(.terminal).showsChat && A.split(.terminal).showsTerminal)
        XCTAssertFalse(A.split(.terminal).showsBrowser)
        XCTAssertTrue(A.split(.browser).showsChat && A.split(.browser).showsBrowser)
        XCTAssertFalse(A.split(.browser).showsTerminal)
        XCTAssertFalse(A.chatOnly.showsTerminal || A.chatOnly.showsBrowser)
        XCTAssertTrue(A.terminalOnly.showsTerminal)
        XCTAssertFalse(A.terminalOnly.showsChat)
        XCTAssertTrue(A.terminalBeside.showsTerminal && A.terminalBeside.showsBrowser && A.terminalBeside.isSplit)
        XCTAssertFalse(A.terminalBeside.showsChat)
    }

    func testTheSplitStartsAtFrameBAndTheDividerKeepsBothPanesUsable() {
        // 940 of 1496 points for the chat, then a 1-point divider.
        XCTAssertEqual(AgentPanelLayout.chatWidth(panelWidth: 1496), 940)
        let padding = AgentPanelLayout.terminalPadding(.split(.terminal), chatWidth: 940)
        let grid = EmbeddedTerminalHostNSView.terminalInset
        // The terminal's text starts 24 points past the divider and under the
        // header, and runs low enough that the CLI's text box sits level
        // with the chat's.
        XCTAssertEqual(padding.leading + grid.left, 940 + 1 + 24)
        XCTAssertEqual(padding.top + grid.top, 24 + 32)
        XCTAssertEqual(padding.bottom + grid.bottom, AgentPanelLayout.terminalBottomInset)
        XCTAssertEqual(padding.trailing + grid.right, 24)
        // In the chat's place, the terminal keeps to the left column.
        let beside = AgentPanelLayout.terminalPadding(.terminalBeside, chatWidth: 940, panelWidth: 1496)
        XCTAssertEqual(beside.leading + grid.left, 24)
        XCTAssertEqual(beside.trailing + grid.right, 1496 - 940 + 24)
        // With no session the terminal fills the panel.
        XCTAssertEqual(AgentPanelLayout.terminalPadding(.terminalOnly, chatWidth: 940), EdgeInsets())
        // Dragged, the chat follows the share but never leaves either pane too narrow.
        XCTAssertEqual(AgentPanelLayout.chatWidth(panelWidth: 1500, fraction: 0.5), 750)
        XCTAssertEqual(AgentPanelLayout.chatWidth(panelWidth: 1500, fraction: 0.05), 380)
        XCTAssertEqual(AgentPanelLayout.chatWidth(panelWidth: 1500, fraction: 0.99), 1500 - 1 - 320)
        // The chat box's bottom is level with the divider's.
        XCTAssertEqual(AgentChatLayout.bottomInset, AgentPanelLayout.inset)
    }

    func testEachAgentKeepsItsOwnDraft() {
        let model = AgentChatModel(store: AgentChatStore(directory: nil),
                                   link: SilentLink())
        model.drafts[.puck] = "Half a thought for Puck"
        model.drafts[.george] = "And one for George"
        // Switching agents reads each one's own state; nothing is shared.
        XCTAssertEqual(model.drafts[.puck], "Half a thought for Puck")
        XCTAssertEqual(model.drafts[.george], "And one for George")
        XCTAssertNil(model.drafts[.sky])
    }

    // MARK: Hidden input rows

    func testClaudesPromptRulesAndStatusLineAreHiddenAtTwoHeights() {
        for height: CGFloat in [620, 300] {
            let terminal = Self.terminal(height: height, style: .claude)
            terminal.feed(text: Self.claudeScreen(cols: terminal.getTerminal().cols, outputLines: 18))
            terminal.measureInputChrome()
            let rows = terminal.getTerminal().rows
            let hidden = terminal.hiddenInputRows
            XCTAssertGreaterThan(hidden, 0, "height \(height)")
            let shown = (0..<(rows - hidden)).map { Self.text(terminal, row: $0) }
            let cut = ((rows - hidden)..<rows).map { Self.text(terminal, row: $0) }
            XCTAssertTrue(shown.contains { $0.contains("Percolating") }, "The working line stays: \(shown)")
            XCTAssertFalse(shown.contains { $0.hasPrefix("─") || $0.hasPrefix("❯") || $0.contains("bypass permissions") },
                           "height \(height): \(shown)")
            XCTAssertTrue(cut.first?.hasPrefix("─") == true, "The cut starts at the rule above the prompt")
            XCTAssertTrue(cut.contains { $0.hasPrefix("❯") })
            XCTAssertTrue(cut.contains { $0.contains("bypass permissions on") })
            XCTAssertEqual(terminal.hiddenInputHeight,
                           CGFloat(hidden) * terminal.getOptimalFrameSize().height / CGFloat(rows), accuracy: 0.01)
        }
    }

    func testClaudesPromptIsHiddenWhenALabelFillsMostOfItsTopRule() {
        let terminal = Self.terminal(height: 400, style: .claude)
        let cols = terminal.getTerminal().cols
        let label = " Relay intent qualification and a long session name "
        XCTAssertGreaterThan(label.count * 2, cols, "The label takes most of the rule")
        terminal.feed(text: Self.claudeScreen(cols: cols, outputLines: 6, label: label))
        terminal.measureInputChrome()
        let rows = terminal.getTerminal().rows
        let hidden = terminal.hiddenInputRows
        XCTAssertGreaterThan(hidden, 0)
        let cut = ((rows - hidden)..<rows).map { Self.text(terminal, row: $0) }
        XCTAssertTrue(cut.first?.contains("Relay intent qualification") == true, "\(cut)")
        XCTAssertTrue(cut.contains { $0.hasPrefix("❯") })
    }

    func testCodexsComposerAndFooterAreHiddenAtTwoHeights() {
        for height: CGFloat in [620, 300] {
            let terminal = Self.terminal(height: height, style: .codex)
            terminal.feed(text: Self.codexScreen(rows: terminal.getTerminal().rows, outputLines: 18))
            terminal.measureInputChrome()
            let rows = terminal.getTerminal().rows
            let hidden = terminal.hiddenInputRows
            XCTAssertGreaterThan(hidden, 0, "height \(height)")
            let shown = (0..<(rows - hidden)).map { Self.text(terminal, row: $0) }
            let cut = ((rows - hidden)..<rows).map { Self.text(terminal, row: $0) }
            XCTAssertTrue(shown.contains { $0.contains("Working") }, "height \(height): \(shown)")
            if height > 400 {
                XCTAssertTrue(shown.contains { $0.hasPrefix("› Start all four agents") },
                              "A past turn's › is output, not the composer: \(shown)")
            }
            XCTAssertFalse(shown.contains { $0.contains("Ask Codex") || $0.contains("context left") }, "\(shown)")
            XCTAssertTrue(cut.contains { $0.hasPrefix("›") && $0.contains("Ask Codex") })
            XCTAssertTrue(cut.contains { $0.contains("context left") })
        }
    }

    func testAnApprovalQuestionInThePromptsPlaceHidesNothing() {
        let terminal = Self.terminal(height: 400, style: .claude)
        let rule = String(repeating: "─", count: terminal.getTerminal().cols)
        terminal.feed(text: "● Update(Sources/relay-runner/App/AppState.swift)\r\n\r\n\(rule)\r\n"
            + " Do you want to make this edit to AppState.swift?\r\n ❯ 1. Yes\r\n   2. Yes, and don't ask again\r\n"
            + "   3. No, and tell Claude what to do differently (esc)\r\n")
        terminal.measureInputChrome()
        XCTAssertEqual(terminal.hiddenInputRows, 0, "The question is the terminal's to show")
    }

    func testTheTerminalViewShowsItsInput() {
        let terminal = Self.terminal(height: 400, style: .claude)
        terminal.feed(text: Self.claudeScreen(cols: terminal.getTerminal().cols, outputLines: 4))
        terminal.measureInputChrome()
        XCTAssertGreaterThan(terminal.hiddenInputRows, 0)
        terminal.hidesInputChrome = false
        XCTAssertEqual(terminal.hiddenInputRows, 0)
        terminal.hidesInputChrome = true
        XCTAssertGreaterThan(terminal.hiddenInputRows, 0, "Back in the split it is measured again")
    }

    func testNewOutputIsMeasuredOnceTheScreenSettles() {
        let terminal = Self.terminal(height: 400, style: .claude)
        var changes = 0
        terminal.onInputChromeChange = { changes += 1 }
        terminal.feed(text: Self.claudeScreen(cols: terminal.getTerminal().cols, outputLines: 4))
        terminal.providerOutputDidArrive()
        terminal.providerOutputDidArrive()
        XCTAssertEqual(changes, 0, "Not on every chunk of output")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(changes, 1)
        XCTAssertGreaterThan(terminal.hiddenInputRows, 0)
    }

    func testTheHostCutsOffOnlyTheHiddenRows() throws {
        let frame = CGRect(x: 12, y: 10, width: 400, height: 300)
        XCTAssertEqual(EmbeddedTerminalHostNSView.clipFrame(terminalFrame: frame, hiddenHeight: 0), frame)
        XCTAssertEqual(EmbeddedTerminalHostNSView.clipFrame(terminalFrame: frame, hiddenHeight: 60),
                       CGRect(x: 12, y: 70, width: 400, height: 240), "Unflipped: the bottom rows go")
        XCTAssertEqual(EmbeddedTerminalHostNSView.clipFrame(terminalFrame: frame, hiddenHeight: 900).height, 0)

        // In a host, the terminal keeps its full frame (no PTY resize) and
        // only the clip around it shrinks.
        let terminal = Self.terminal(height: 400, style: .claude)
        let host = EmbeddedTerminalHostNSView(frame: NSRect(x: 0, y: 0, width: 600, height: 420))
        host.install(terminal)
        host.layout()
        let rows = terminal.getTerminal().rows
        let fullHeight = terminal.frame.height
        terminal.feed(text: Self.claudeScreen(cols: terminal.getTerminal().cols, outputLines: 4))
        host.hidesInput = true
        terminal.measureInputChrome()
        host.layout()
        let clip = try XCTUnwrap(terminal.superview)
        XCTAssertEqual(terminal.getTerminal().rows, rows)
        XCTAssertEqual(terminal.frame.height, fullHeight)
        XCTAssertEqual(clip.frame.height, fullHeight - terminal.hiddenInputHeight, accuracy: 0.5)
        host.hidesInput = false
        host.layout()
        XCTAssertEqual(clip.frame.height, fullHeight, accuracy: 0.5)
    }

    // MARK: Samples

    static func terminal(height: CGFloat, style: RelayPromptLayout.Style) -> RelayTerminalView {
        let terminal = RelayTerminalView(frame: NSRect(x: 0, y: 0, width: 520, height: height))
        terminal.font = AppTypography.terminalGridFont(size: RelayTerminalView.baseFontSize, weight: .regular)
        terminal.nativeBackgroundColor = .clear
        terminal.nativeForegroundColor = NSColor(srgbRed: 218 / 255, green: 225 / 255, blue: 234 / 255, alpha: 1)
        terminal.promptStyle = style
        terminal.hidesInputChrome = true
        return terminal
    }

    /// Claude Code's screen: output, the working line, then its input box
    /// framed by rules and the status line under it.
    static func claudeScreen(cols: Int, outputLines: Int, label: String? = nil) -> String {
        let rule = String(repeating: "─", count: cols)
        // Claude Code names the session near the right end of the top rule.
        let top = label.map { String(repeating: "─", count: max(1, cols - $0.count - 1)) + $0 + "─" } ?? rule
        var text = "> Nice. Start all four agents when the app opens, too.\r\n\r\n"
        for line in 0..<outputLines { text += "● Step \(line + 1): read the app's start-up path.\r\n" }
        text += "\r\n\u{1B}[38;5;208m· Percolating… (1m 12s · ↓ 4.1k tokens)\u{1B}[0m\r\n\r\n"
        text += "\(top)\r\n❯ \r\n\(rule)\r\n"
        text += "  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt"
        return text
    }

    /// Codex's screen: a past turn marked `›`, output, the working line, then
    /// the composer (a padding row, the `›` prompt) and its footer, with the
    /// cursor in the composer.
    static func codexScreen(rows: Int, outputLines: Int) -> String {
        var text = "› Start all four agents when the app opens, too.\r\n\r\n"
        for line in 0..<outputLines { text += "• Ran step \(line + 1) of the start-up change\r\n" }
        text += "\r\n• Working (12s • esc to interrupt)\r\n\r\n"
        text += "\r\n› \u{1B}[2mAsk Codex to do anything\u{1B}[0m\r\n\r\n"
        text += "  100% context left · ? for shortcuts"
        // The composer's prompt is two rows above the footer.
        return text + "\u{1B}[2A\r\u{1B}[2C"
    }

    static func text(_ terminal: RelayTerminalView, row: Int) -> String {
        let cols = terminal.getTerminal().cols
        return String((0..<cols).map { terminal.promptCell(col: $0, row: row)?.character ?? " " })
            .replacingOccurrences(of: "\0", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

private final class SilentLink: AgentChatLinking {
    var onFrame: ((Frame) -> Void)?
    func send(_ frame: Frame) -> Bool { false }
    func connectIfNeeded() {}
    func close() {}
}
