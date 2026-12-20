import AppKit
import RelayRemoteProtocol
import SwiftTerm
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-556: the chat and the mode tab laid out in a real window, off screen:
/// the layout holds at the smallest and largest Workspace sizes, bubbles keep
/// their maximum width, and the feed follows its newest row unless the user
/// scrolled up. Set RELAY_CHAT_RENDER_DIR to export the chat beside the live
/// terminal (RR-632), the Terminal view, a narrow window and the banner as
/// PNGs for visual QA.
final class AgentChatLayoutTests: XCTestCase {
    /// The Workspace panel on the narrowest and widest supported displays: a
    /// 1024-point screen and a 3008-point one, less the Workspace's side padding.
    private static let smallestWidth: CGFloat = 1024 - 2 * BoardSurfaceLayout.horizontalPadding
    private static let largestWidth: CGFloat = 3008 - 2 * BoardSurfaceLayout.horizontalPadding
    private static let panelHeight = BoardSurfaceLayout.columnHeight

    private final class SilentLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    private func sampleModel(working: Bool = true) -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: nil),
                                   link: SilentLink())
        // RR-635: the sample's link gets its card at once, so no preview fetch
        // changes the feed's height while a layout test measures it.
        MainActor.assumeIsolated {
            AgentChatLinkPreviews.shared.preload(.plain, for: URL(string: "https://example.com/relay/workspace-chat")!)
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let events: [AgentChatEvent] = [
            .userTurn(text: "What changed in the terminal panel, and is the build still green?",
                      source: .voice, commandSeq: 1, date: at(0)),
            .status(text: "Reading the Workspace terminal surface", kind: .progress, date: at(0.2)),
            .finalMessage(text: """
            ## Terminal panel

            The tab strip now ends in a raised **GUI | TUI** tab, and the panel outline flows into it the way it flows into the selected agent's tab.

            - `WorkspaceTerminalOutline` draws both raised tabs; selecting an agent still morphs only the agent tab.
            - The mode is remembered per agent in `UserDefaults`, and *GUI is the default*.
            - Command-J switches modes. See https://example.com/relay/workspace-chat for the write-up.

            1. Build: `swift build` passed.
            2. Tests: the terminal, Workspace and session suites passed.

            ```swift
            enum WorkspaceTerminalMode: String, CaseIterable {
                case gui, tui
            }
            ```

            | Suite | Result |
            | --- | --- |
            | Terminal | passed |
            | Workspace | passed |

            > Nothing in the terminal itself changed.
            """, date: at(1)),
            .userTurn(text: "Great. Open a ticket for the follow-up and send it to a worker.",
                      source: .chat, commandSeq: 2, date: at(2)),
            .status(text: "Created RR-601: Workspace chat follow-up", kind: .ticket, date: at(2.3)),
            .status(text: "Dispatched RR-601 to a worker", kind: .worker, date: at(2.4)),
            .finalMessage(text: "RR-601 is on the board and a worker has started on it. I will tell you when it is ready for review.",
                          date: at(2.5)),
            .userTurn(text: "And check this from my phone later.", source: .phone, commandSeq: 3, date: at(4)),
            .userTurn(text: "/model", source: .terminal, commandSeq: nil, date: at(5)),
        ]
        for event in events { model.apply(event, to: .puck) }
        if working {
            model.refresh([AgentChatSessionSnapshot(agent: .puck, turnActive: true,
                                                    signals: .init(phase: .running, promptOnScreen: true))])
        }
        return model
    }

    private var tabs: [AppState.PMTab] {
        [
            AppState.PMTab(id: "project:built-in", agent: .puck, name: "Puck", isLive: true, isActive: true),
            AppState.PMTab(id: "project:built-in#tab-george", agent: .george, name: "George", isLive: true,
                           isActive: false, needsAttention: true),
        ]
    }

    private func surface<Content: View>(mode: WorkspaceTerminalMode, width: CGFloat,
                                        @ViewBuilder content: @escaping () -> Content) -> some View {
        WorkspaceTerminalSurface(tabs: tabs, selectedID: "project:built-in", addableAgents: [.isabella, .sky],
                                 content: content)
            .frame(width: width, height: Self.panelHeight)
            .padding(12)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
    }

    private func chat(_ model: AgentChatModel, follow: AgentChatFollowState = AgentChatFollowState()) -> AgentChatPanel {
        AgentChatPanel(model: model, agent: .puck, workingDirectory: "/tmp", follow: follow)
    }

    // MARK: Layout

    func testLayoutHoldsAtTheSmallestAndLargestWorkspaceSizes() throws {
        for width in [Self.smallestWidth, Self.largestWidth] {
            let model = sampleModel()
            model.refresh([AgentChatSessionSnapshot(agent: .puck, turnActive: true,
                                                    signals: .init(phase: .stopped))])
            model.attach([URL(fileURLWithPath: "/tmp/a-screenshot-with-a-very-long-file-name-that-keeps-going.png"),
                          URL(fileURLWithPath: "/tmp/notes.md")], to: .puck)
            let view = surface(mode: .terminal, width: width) { self.chat(model) }
            let controller = NSHostingController(rootView: view)
            // Proposed the panel's own size, the content asks for no more: no
            // horizontal scroll and nothing pushed past the panel's edge.
            let fitted = controller.sizeThatFits(in: CGSize(width: width + 24, height: Self.panelHeight + 24))
            XCTAssertLessThanOrEqual(fitted.width, width + 24 + 0.5, "width \(width)")
            XCTAssertLessThanOrEqual(fitted.height, Self.panelHeight + 24 + 0.5, "width \(width)")

            let window = host(view, size: NSSize(width: width + 24, height: Self.panelHeight + 24))
            defer { window.close() }
            let scroll = try XCTUnwrap(scrollView(in: window), "width \(width)")
            // The feed scrolls down its column only.
            XCTAssertLessThanOrEqual(scroll.documentView?.frame.width ?? 0, scroll.contentView.bounds.width + 0.5,
                                     "No horizontal scroll at width \(width)")
            XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, scroll.contentView.bounds.height,
                                 "The sample chat is long enough to scroll")
            try export(window, as: width == Self.smallestWidth ? "layout-smallest" : "layout-largest")
        }
    }

    func testBubblesKeepTheirMaximumWidthOnAWideWindow() {
        let long = String(repeating: "A reply that would run from one edge of a very wide window to the other. ", count: 12)
        let date = Date(timeIntervalSince1970: 0)
        func idealWidth(_ message: AgentChatMessage) -> CGFloat {
            NSHostingController(rootView: AgentChatRow(message: message, agentName: "Puck"))
                .sizeThatFits(in: CGSize(width: 4000, height: 4000)).width
        }
        // Given far more room than they need, the bubbles stop at their maximum.
        let reply = AgentChatMessage(role: .agent, text: long, date: date, isFullMessage: true)
        XCTAssertLessThanOrEqual(NSHostingController(rootView: AgentChatMarkdownView(text: long)
            .padding(.horizontal, 14).frame(maxWidth: AgentChatLayout.replyMaxWidth))
            .sizeThatFits(in: CGSize(width: 4000, height: 4000)).width, AgentChatLayout.replyMaxWidth + 0.5)
        XCTAssertGreaterThan(idealWidth(reply), 0)
        XCTAssertLessThan(AgentChatLayout.replyMaxWidth, AgentChatLayout.columnMaxWidth)
        XCTAssertLessThan(AgentChatLayout.userBubbleMaxWidth, AgentChatLayout.replyMaxWidth)
        XCTAssertLessThan(AgentChatLayout.columnMaxWidth, Self.smallestWidth,
                          "The column fits the smallest Workspace without shrinking")

        // In the real feed at the widest size the column stays centred and capped.
        let model = sampleModel(working: false)
        model.apply(.finalMessage(text: long, date: date), to: .puck)
        let window = host(surface(mode: .terminal, width: Self.largestWidth) { self.chat(model) },
                          size: NSSize(width: Self.largestWidth + 24, height: Self.panelHeight + 24))
        defer { window.close() }
        let bitmap = bitmap(of: window)
        // Far left and far right of the feed are bare panel: no bubble reaches them.
        let y = bitmap.pixelsHigh / 2
        let scale = CGFloat(bitmap.pixelsWide) / (Self.largestWidth + 24)
        let margin = (Self.largestWidth - AgentChatLayout.columnMaxWidth) / 2
        var edgeColors: Set<String> = []
        for x in stride(from: CGFloat(60), to: margin - 40, by: 37) {
            for column in [x, Self.largestWidth + 24 - x] {
                let color = bitmap.colorAt(x: Int(column * scale), y: y)?.usingColorSpace(.sRGB)
                edgeColors.insert(color.map { "\(Int($0.redComponent * 255)),\(Int($0.greenComponent * 255)),\(Int($0.blueComponent * 255))" } ?? "none")
            }
        }
        XCTAssertEqual(edgeColors.count, 1, "Only the panel's own fill shows outside the column: \(edgeColors)")
    }

    // MARK: Following the newest row

    func testOnlyScrollingUpStopsTheFeedFollowing() {
        let follow = AgentChatFollowState()
        func extent(_ offset: CGFloat, content: CGFloat, viewport: CGFloat = 400) -> RelayScrollExtent {
            RelayScrollExtent(offset: offset, content: content, viewport: viewport)
        }
        // At the bottom, and within a short scroll of it, the feed follows.
        XCTAssertFalse(follow.scrolled(to: extent(600, content: 1000)))
        XCTAssertFalse(follow.scrolled(to: extent(600 - AgentChatLayout.followDistance, content: 1000)))
        XCTAssertTrue(follow.isFollowing)

        // A reply that grows under it asks to be put back on the newest row,
        // and the feed is still following on its way down.
        XCTAssertTrue(follow.scrolled(to: extent(552, content: 1300)))
        XCTAssertFalse(follow.scrolled(to: extent(700, content: 1300)))
        XCTAssertTrue(follow.isFollowing)
        // So does a panel that shrinks, as when the banner arrives.
        XCTAssertTrue(follow.scrolled(to: extent(700, content: 1300, viewport: 300)))
        XCTAssertFalse(follow.scrolled(to: extent(1000, content: 1300, viewport: 300)))
        XCTAssertTrue(follow.isFollowing)

        // Scrolling up to read stops it; new content then leaves the reader alone.
        XCTAssertFalse(follow.scrolled(to: extent(700, content: 1300, viewport: 300)))
        XCTAssertFalse(follow.isFollowing)
        follow.hasUnseen = true
        XCTAssertFalse(follow.scrolled(to: extent(700, content: 1500, viewport: 300)))
        XCTAssertFalse(follow.scrolled(to: extent(900, content: 1500, viewport: 300)))
        XCTAssertFalse(follow.isFollowing)
        XCTAssertTrue(follow.hasUnseen)

        // Back at the bottom it follows again and nothing is unseen.
        XCTAssertFalse(follow.scrolled(to: extent(1200, content: 1500, viewport: 300)))
        XCTAssertTrue(follow.isFollowing)
        XCTAssertFalse(follow.hasUnseen)

        // A feed that is not laid out says nothing.
        XCTAssertFalse(follow.scrolled(to: extent(0, content: 900, viewport: 0)))
        XCTAssertTrue(follow.isFollowing)
    }

    func testTheFeedFollowsNewRowsUnlessTheUserScrolledUp() throws {
        let model = sampleModel(working: false)
        let follow = AgentChatFollowState()
        let window = host(surface(mode: .terminal, width: 1100) { self.chat(model, follow: follow) },
                          size: NSSize(width: 1124, height: Self.panelHeight + 24))
        defer { window.close() }
        let scroll = try XCTUnwrap(scrollView(in: window))
        let document = try XCTUnwrap(scroll.documentView)
        func offset() -> CGFloat { scroll.contentView.bounds.minY }
        func bottom() -> CGFloat { document.frame.height - scroll.contentView.bounds.height }
        func move(to y: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        XCTAssertGreaterThan(bottom(), 200, "The sample chat is long enough to scroll")
        XCTAssertEqual(offset(), bottom(), accuracy: 2, "The chat opens on its newest row")
        XCTAssertTrue(follow.isFollowing)

        // New rows scroll into view while the user is at the bottom.
        let before = bottom()
        model.apply(.finalMessage(text: "A new reply.\n\nWith a second paragraph.", date: Date()), to: .puck)
        XCTAssertTrue(wait { bottom() > before + 20 && abs(offset() - bottom()) <= 2 },
                      "offset \(offset()), bottom \(bottom())")
        XCTAssertTrue(follow.isFollowing)
        XCTAssertFalse(follow.hasUnseen)

        // Scrolled up to read: the feed stays put and "jump to latest" has news.
        move(to: 0)
        XCTAssertTrue(wait { !follow.isFollowing })
        let reading = bottom()
        model.apply(.userTurn(text: "Another turn.", source: .voice, commandSeq: 90, date: Date()), to: .puck)
        model.apply(.finalMessage(text: "Its reply.", date: Date()), to: .puck)
        XCTAssertTrue(wait { bottom() > reading + 20 && follow.hasUnseen })
        settle(0.5)
        XCTAssertEqual(offset(), 0, accuracy: 2, "A new row does not pull a reader away")
        XCTAssertFalse(follow.isFollowing)

        // Back at the bottom it follows again.
        move(to: bottom())
        XCTAssertTrue(wait { follow.isFollowing && !follow.hasUnseen },
                      "offset \(offset()), bottom \(bottom()), following \(follow.isFollowing), unseen \(follow.hasUnseen)")
    }

    // MARK: Screenshots

    func testRenderSplitTerminalViewNarrowWindowAndBanner() throws {
        guard ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] != nil else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to export the split, Terminal view, narrow window and banner")
        }
        let wide: CGFloat = 1456
        // The full screens show the CLI's text box level with the chat's (user, 2026-12-20).
        for (name, style, height, lines, width) in [
            ("split-claude", RelayPromptLayout.Style.claude, Self.panelHeight, 10, wide),
            ("split-claude-full", .claude, Self.panelHeight, 80, wide),
            ("split-claude-full-wide", .claude, Self.panelHeight, 80, Self.largestWidth),
            ("split-claude-short", .claude, CGFloat(520), 10, wide),
            ("split-codex", .codex, Self.panelHeight, 10, wide),
        ] {
            let terminal = sampleTerminal(style)
            let window = host(split(mode: .terminal, width: width, height: height, model: sampleModel(), terminal: terminal),
                              size: NSSize(width: width + 24, height: height + 24))
            feedSample(terminal, style: style, outputLines: lines)
            // The terminal comes to the right only while the agent waits on
            // it, so its own text box shows (user, 2026-12-15).
            XCTAssertEqual(terminal.hiddenInputRows, 0, name)
            try export(window, as: name)
            window.close()
        }

        // The browser beside the chat in place of the terminal.
        let browser = host(split(mode: .browser, width: wide, height: Self.panelHeight, model: sampleModel(),
                                 terminal: sampleTerminal(.claude)),
                           size: NSSize(width: wide + 24, height: Self.panelHeight + 24))
        try export(browser, as: "browser-view")
        browser.close()

        // RR-650: the browser's tab follows the pane at the narrowest split,
        // the default and the widest panel, and after a drag of the divider.
        let defaults = UserDefaults.standard
        let savedFraction = defaults.object(forKey: AgentPanelLayout.fractionKey)
        defer { defaults.set(savedFraction, forKey: AgentPanelLayout.fractionKey) }
        for (name, width, fraction) in [("browser-narrow", AgentPanelLayout.splitMinWidth, nil),
                                        ("browser-medium", wide, nil),
                                        ("browser-dragged", wide, 0.4),
                                        ("browser-wide", Self.largestWidth, nil)] as [(String, CGFloat, Double?)] {
            if let fraction { defaults.set(fraction, forKey: AgentPanelLayout.fractionKey) } else {
                defaults.removeObject(forKey: AgentPanelLayout.fractionKey)
            }
            let window = host(split(mode: .browser, width: width, height: Self.panelHeight, model: sampleModel(),
                                    terminal: sampleTerminal(.claude)),
                              size: NSSize(width: width + 24, height: Self.panelHeight + 24))
            try export(window, as: name)
            window.close()
        }

        let narrowTerminal = sampleTerminal(.claude)
        let narrow = host(split(mode: .terminal, width: 680, height: Self.panelHeight, model: sampleModel(), terminal: narrowTerminal),
                          size: NSSize(width: 704, height: Self.panelHeight + 24))
        feedSample(narrowTerminal, style: .claude)
        try export(narrow, as: "narrow-window")
        narrow.close()

        let empty = AgentChatModel(store: AgentChatStore(directory: nil),
                                   link: SilentLink())
        let emptyWindow = host(split(mode: .terminal, width: wide, height: Self.panelHeight, model: empty,
                                     terminal: sampleTerminal(.claude)),
                               size: NSSize(width: wide + 24, height: Self.panelHeight + 24))
        try export(emptyWindow, as: "empty-chat")
        emptyWindow.close()

        let banner = sampleModel(working: false)
        var need = Date(timeIntervalSince1970: 0)
        banner.now = { need }
        let waiting = AgentChatSessionSnapshot(agent: .puck, turnActive: true,
                                               signals: .init(phase: .running, promptOnScreen: false))
        banner.refresh([waiting])
        need = need.addingTimeInterval(AgentTerminalNeed.promptHold)
        banner.refresh([waiting])
        XCTAssertEqual(banner.terminalNeeds[.puck], .prompt)
        let question = sampleTerminal(.claude)
        let bannerWindow = host(split(mode: .terminal, width: wide, height: Self.panelHeight, model: banner, terminal: question),
                                size: NSSize(width: wide + 24, height: Self.panelHeight + 24))
        let rule = String(repeating: "─", count: question.getTerminal().cols)
        question.feed(text: "● Update(Sources/relay-runner/App/AppState.swift)\r\n  ⎿ Updated with 63 additions\r\n\r\n"
            + "\(rule)\r\n Do you want to make this edit to AppState.swift?\r\n ❯ 1. Yes\r\n"
            + "   2. Yes, and don't ask again this session\r\n   3. No, and tell Claude what to do differently (esc)\r\n")
        question.providerOutputDidArrive()
        settle(0.3)
        XCTAssertEqual(question.hiddenInputRows, 0, "The question in the prompt's place shows")
        try export(bannerWindow, as: "terminal-needed-banner")
        bannerWindow.close()
    }

    /// RR-636: frames 10a, 10b and 10c, each waiting and answered, from the
    /// recorded provider screens. Answers go through the real responder to a
    /// terminal that shows each prompt gone once its keys arrive.
    func testRenderPromptCards() throws {
        guard ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] != nil else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to export the prompt cards")
        }
        typealias F = AgentPromptFixtures
        let wide: CGFloat = 1456
        let cases: [(name: String, screen: AgentPromptScreen, answer: AgentPromptAction)] = [
            ("10a-permission", F.claudeBash, .allow),
            ("10b-question", F.claudeQuestion, .choose(2)),
            ("10c-several-questions", F.claudeSeveralQuestionsTicked, .next),
            ("10c-submit-step", F.claudeSeveralQuestionsSubmit, .choose(1)),
            ("10d-model-picker", F.claudeModelPicker, .cancel),
            ("10d-model-picker-narrow", F.claudeModelPickerNarrow, .cancel),
            ("10d-effort-narrow", AgentPanelNarrowFixtures.effortNarrow, .cancel),
            ("10d-status-narrow", AgentPanelNarrowFixtures.statusNarrow, .cancel),
            ("10d-scroll-speed-narrow", AgentPanelNarrowFixtures.scrollSpeedNarrow, .cancel),
            ("10d-resume-narrow", AgentPanelNarrowFixtures.resumeNarrow, .cancel),
            ("10d-export-narrow", AgentPanelNarrowFixtures.exportNarrow, .cancel),
        ]
        for item in cases {
            let model = sampleModel(working: false)
            let screen = PromptScreen(screen: item.screen, after: F.claudeQuestionAnswered)
            model.promptTerminal = { _ in screen }
            let waiting = AgentChatSessionSnapshot(agent: .puck, turnActive: true,
                                                   signals: .init(phase: .running, promptOnScreen: false),
                                                   promptStyle: .claude, screen: item.screen)
            model.refresh([waiting])
            model.refresh([waiting])
            XCTAssertNotNil(model.promptCards[.puck], item.name)
            let terminal = sampleTerminal(.claude)
            let window = host(split(mode: .terminal, width: wide, height: Self.panelHeight, model: model, terminal: terminal),
                              size: NSSize(width: wide + 24, height: Self.panelHeight + 24))
            feedPrompt(terminal, item.screen)
            try export(window, as: "\(item.name)-waiting")
            if item.name == "10c-several-questions" || item.name.hasPrefix("10d-") {
                // Next moves to the submit step; the answered card is the submit step's.
                window.close()
                continue
            }
            model.answerPrompt(item.answer, for: .puck)
            XCTAssertTrue(wait { model.promptCards[.puck] == nil }, item.name)
            terminal.feed(text: "\u{1B}[2J\u{1B}[H")
            feedSample(terminal, style: .claude)
            settle(0.3)
            try export(window, as: "\(item.name)-answered")
            window.close()
        }
    }

    /// The composer's command list: the chosen row fills, another lightens
    /// under the pointer (user, 2026-12-20).
    func testRenderCommandMenu() throws {
        guard ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] != nil else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to export the command menu")
        }
        let commands = [("add-dir", "Add a working directory"), ("advisor", "Let Claude consult a stronger model"),
                        ("background", "Send this session to the background"), ("branch", "Branch the conversation")]
            .map { AgentChatCommand(trigger: "/", name: $0.0, detail: $0.1, kind: .builtIn) }
        let menu = AgentChatCommandMenu(commands: commands, selected: 2) { _ in }
            .frame(width: 640).padding(24).background(Color.black)
        let window = host(menu, size: NSSize(width: 688, height: 260))
        try export(window, as: "command-menu")
        window.close()
    }

    /// A terminal showing one recorded prompt until a key arrives.
    private final class PromptScreen: AgentPromptTerminal {
        var promptStyle: RelayPromptLayout.Style? { .claude }
        var screen: AgentPromptScreen
        let after: AgentPromptScreen

        init(screen: AgentPromptScreen, after: AgentPromptScreen) {
            self.screen = screen
            self.after = after
        }

        func readPromptScreen() -> AgentPromptScreen? { screen }

        func sendPromptKeys(_ keys: [UInt8]) -> Bool {
            screen = after
            return true
        }
    }

    /// The prompt's rows, from its rule down, under a short history.
    private func feedPrompt(_ terminal: RelayTerminalView, _ screen: AgentPromptScreen) {
        let cols = terminal.getTerminal().cols
        let start = screen.rows.lastIndex { $0.hasPrefix("────") } ?? 0
        let rows = screen.rows[start...].map { row -> String in
            row.hasPrefix("────") ? String(repeating: "─", count: cols) : String(row.prefix(cols))
        }
        terminal.feed(text: "> Nice. Start all four agents when the app opens, too.\r\n\r\n"
            + "● Update(Sources/relay-runner/App/AppState.swift)\r\n  ⎿ Updated with 63 additions\r\n\r\n"
            + rows.joined(separator: "\r\n"))
        terminal.providerOutputDidArrive()
        settle(0.3)
    }

    private func split(mode: WorkspaceTerminalMode, width: CGFloat, height: CGFloat, model: AgentChatModel,
                       terminal: RelayTerminalView) -> some View {
        WorkspaceTerminalSurface(tabs: tabs, selectedID: "project:built-in", addableAgents: [.isabella, .sky]) {
            // The terminal comes to the right while the agent waits on it.
            AgentPanelSplit(live: true, agentName: "Puck", terminalNeeded: mode == .terminal) {
                self.chat(model)
            } terminal: { hidesInput in
                TerminalSample(view: terminal, hidesInput: hidesInput)
            } browser: {
                AgentBrowserPane(agent: .puck)
            }
        }
        .frame(width: width, height: height)
        .padding(12)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private func sampleTerminal(_ style: RelayPromptLayout.Style) -> RelayTerminalView {
        let terminal = RelayTerminalView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
        terminal.font = AppTypography.terminalGridFont(size: RelayTerminalView.baseFontSize, weight: .regular)
        terminal.nativeBackgroundColor = .clear
        terminal.nativeForegroundColor = NSColor(srgbRed: 218 / 255, green: 225 / 255, blue: 234 / 255, alpha: 1)
        terminal.promptStyle = style
        return terminal
    }

    /// Fed once the window has sized the terminal, as a CLI redraws after a resize.
    private func feedSample(_ terminal: RelayTerminalView, style: RelayPromptLayout.Style, outputLines: Int = 10) {
        let grid = terminal.getTerminal()
        terminal.feed(text: style == .claude
            ? AgentPanelSplitTests.claudeScreen(cols: grid.cols, outputLines: outputLines)
            : AgentPanelSplitTests.codexScreen(rows: grid.rows, outputLines: outputLines))
        terminal.providerOutputDidArrive()
        settle(0.3)
        terminal.superview?.superview?.layoutSubtreeIfNeeded()
        settle(0.1)
    }

    // MARK: Helpers

    private struct TerminalSample: NSViewRepresentable {
        let view: RelayTerminalView
        var hidesInput = false

        func makeNSView(context: Context) -> EmbeddedTerminalHostNSView {
            let host = EmbeddedTerminalHostNSView()
            host.takesFocus = false
            host.hidesInput = hidesInput
            host.install(view)
            return host
        }

        func updateNSView(_ nsView: EmbeddedTerminalHostNSView, context: Context) {
            nsView.hidesInput = hidesInput
        }
    }

    // MARK: RR-633 text box

    /// The B2 message: five lines in the box.
    private static let fiveLines = """
    Can you also keep my draft when I switch to another agent, and bring it back when I switch back?
    It should survive the app restarting too.
    Same for attachments I've added but not sent yet.
    And if I dictate into the box, keep that as well.
    Thanks!
    """

    private func lines(_ count: Int) -> String {
        (1...count).map { "Line \($0) of a long message in the text box" }.joined(separator: "\n")
    }

    /// The chat beside nothing else, so the feed's height is the panel less the box.
    private func composerWindow(_ model: AgentChatModel, width: CGFloat = 900, micAvailable: Bool = true) -> NSWindow {
        if micAvailable { model.dictationAvailability = .available }
        let view = surface(mode: .terminal, width: width) { self.chat(model) }
        return host(view, size: NSSize(width: width + 24, height: Self.panelHeight + 24))
    }

    private func feedHeight(_ window: NSWindow) throws -> CGFloat {
        try XCTUnwrap(scrollView(in: window)).frame.height
    }

    func testTheTextBoxGrowsUpwardToEightLinesThenScrolls() throws {
        var heights: [Int: CGFloat] = [:]
        for count in [1, 5, 8, 12] {
            let model = sampleModel(working: false)
            model.drafts[.puck] = lines(count)
            let window = composerWindow(model)
            defer { window.close() }
            heights[count] = try feedHeight(window)
            if count == 12 { try export(window, as: "textbox-12-lines-scrolling") }
            if count == 1 { try export(window, as: "textbox-one-line") }
        }
        // The feed gives up exactly what the box grows by; the box's bottom stays put.
        for count in [5, 8, 12] {
            let grown = try XCTUnwrap(heights[1]) - XCTUnwrap(heights[count])
            let expected = AgentChatComposerLayout.boxHeight(lines: count) - AgentChatComposerLayout.boxHeight(lines: 1)
            XCTAssertEqual(grown, expected, accuracy: 2, "\(count) lines")
        }
        XCTAssertEqual(try XCTUnwrap(heights[8]), try XCTUnwrap(heights[12]), accuracy: 0.5,
                       "Past eight lines the box scrolls instead of growing")
    }

    func testExportsTheTextBoxStates() throws {
        let empty = sampleModel(working: false)
        var window = composerWindow(empty)
        try export(window, as: "textbox-empty")
        window.close()

        let long = sampleModel(working: false)
        long.drafts[.puck] = Self.fiveLines
        window = composerWindow(long)
        try export(window, as: "textbox-b2-five-lines")
        window.close()

        let files = sampleModel(working: false)
        files.drafts[.puck] = "Why does it crash on launch? Log and screenshot attached."
        files.attach([URL(fileURLWithPath: "/tmp/crash-screenshot.png"), URL(fileURLWithPath: "/tmp/relay-runner.log")], to: .puck)
        window = composerWindow(files)
        try export(window, as: "textbox-attachments")
        window.close()

        let dictating = sampleModel(working: false)
        dictating.drafts[.puck] = "Can you also keep my draft when I switch to another agent"
        dictating.dictation.start(agent: .puck, draft: dictating.drafts[.puck]!, selection: nil)
        dictating.dictationAvailability = .available
        dictating.dictationLevel = 0.7
        window = composerWindow(dictating)
        try export(window, as: "textbox-dictating")
        window.close()

        let unavailable = sampleModel(working: false)
        unavailable.dictationAvailability = .unavailable("Speech-to-text is still loading.")
        window = composerWindow(unavailable, micAvailable: false)
        try export(window, as: "textbox-mic-unavailable")
        window.close()
    }

    func testExportsTheButtonStyleInItsStates() throws {
        func secondary(_ icon: LucideIcon, pressed: Bool = false, enabled: Bool = true) -> some View {
            SecondaryIconButtonFace(isPressed: pressed) { LucideImage(icon, size: SecondaryIconButtonStyle.iconSize) }
                .disabled(!enabled)
        }
        func send(pressed: Bool = false, enabled: Bool = true) -> some View {
            SendIconButtonFace(isPressed: pressed) { LucideImage(.arrowUp, size: SecondaryIconButtonStyle.iconSize) }
                .disabled(!enabled)
        }
        let view = VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                secondary(.paperclip)
                secondary(.mic)
                secondary(.micOff)
                secondary(.mic, enabled: false)
                send()
            }
            HStack(spacing: 12) {
                secondary(.paperclip, pressed: true)
                secondary(.mic, pressed: true)
                secondary(.micOff, pressed: true)
                send(pressed: true)
                send(enabled: false)
            }
        }
        .padding(24)
        .background(Color(white: 0.05))
        .environment(\.colorScheme, .dark)
        let window = host(view, size: NSSize(width: 300, height: 140))
        defer { window.close() }
        try export(window, as: "button-states")
    }

    private func host<Content: View>(_ content: Content, size: NSSize) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.transaction { $0.disablesAnimations = true })
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        settle(0.4)
        return window
    }

    private func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// Runs the main loop until `condition` holds, for at most three seconds.
    private func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline { settle(0.05) }
        return condition()
    }

    private func scrollView(in window: NSWindow) -> NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    private func bitmap(of window: NSWindow) -> NSBitmapImageRep {
        let view = window.contentView!
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func export(_ window: NSWindow, as name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap(of: window).representation(using: .png, properties: [:])).write(to: url)
    }
}
