import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-643: Codex's slash-command views, read into the live panel card's
/// model and driven from the card with Codex's keys. The screens come from
/// Codex's TUI source at rust-v0.167.0 (openai/codex
/// 086ccc833bc9cf01024ad2dd6af7dbd421b6bf9a); see `CodexPanelFixtures`.
final class CodexPanelTests: XCTestCase {
    private typealias F = CodexPanelFixtures

    private func panel(_ screen: AgentPromptScreen, file: StaticString = #filePath, line: UInt = #line) throws
        -> AgentPanel {
        let prompt = try XCTUnwrap(AgentPrompt.parse(screen, style: .codex), file: file, line: line)
        XCTAssertEqual(prompt.style, .codex, file: file, line: line)
        XCTAssertEqual(prompt.fingerprint, CodexPanelReader.fingerprint, file: file, line: line)
        return try XCTUnwrap(prompt.panel, file: file, line: line)
    }

    private func titles(_ actions: [AgentPanel.Action]) -> [String] { actions.map(\.title) }

    private func texts(_ panel: AgentPanel) -> [String] {
        panel.blocks.compactMap { if case .text(let text, _) = $0 { return text } else { return nil } }
    }

    private let enter = AgentPromptPlan.enter, space = AgentPromptPlan.space
    private let up = AgentPromptPlan.up, down = AgentPromptPlan.down

    // MARK: Reading each command's view

    func testModelListAndItsReasoningStep() throws {
        let model = try panel(F.model)
        XCTAssertEqual(model.title, "Select Model and Effort")
        XCTAssertNil(model.subtitle)
        XCTAssertEqual(model.rows.map(\.label), ["GPT-6-Astra", "GPT-6-Sol", "GPT-6-Luna", "GPT-5.6-Sol",
                                                 "GPT-6.1 Terra", "GPT-5.6-Terra", "GPT-5.6-Luna", "GPT-5.5"])
        XCTAssertEqual(model.rows.last, .init(label: "GPT-5.5", detail: "Legacy coding model.", note: nil, mark: nil,
                                              checked: nil, current: true, disabled: false))
        XCTAssertEqual(model.highlighted, 7)
        XCTAssertTrue(model.listFocused)
        XCTAssertEqual(model.blocks.first, .more("↑ more"))
        XCTAssertNil(model.field)
        XCTAssertEqual(model.hints, [.init(key: "enter", verb: "select"), .init(key: "esc", verb: "back")])
        XCTAssertEqual(model.actions, [.init(title: "Select", keys: enter, role: .confirm),
                                       .init(title: "Back", keys: [27], role: .dismiss)])

        let reasoning = try panel(F.modelReasoning)
        XCTAssertEqual(reasoning.title, "Select Reasoning Level for GPT-5.5")
        XCTAssertEqual(reasoning.rows.map(\.label),
                       ["Low", "Medium (default)", "High", "Extra high", "Persistent", "More reasoning…"])
        XCTAssertEqual(reasoning.highlighted, 2)
        XCTAssertEqual(reasoning.rows.filter(\.current).map(\.label), ["High"])
        XCTAssertEqual(reasoning.actions, [.init(title: "Default", keys: enter, role: .confirm),
                                           .init(title: "Session", keys: Array("s".utf8), role: .other),
                                           .init(title: "Back", keys: [27], role: .dismiss)])
    }

    func testPermissionsAndApprovalsJoinTheirWrappedDescriptions() throws {
        let permissions = try panel(F.permissions)
        XCTAssertEqual(permissions.title, "Update Model Permissions")
        XCTAssertEqual(permissions.rows.map(\.label), ["Ask for approval", "Approve for me", "Full Access", "Read Only"])
        XCTAssertEqual(permissions.rows[0].detail, "Read and edit workspace files and run commands, with approval "
                       + "required for internet access or edits outside the workspace")
        XCTAssertTrue(permissions.rows[0].current)
        XCTAssertEqual(permissions.rows[1].detail, "Only ask for actions detected as potentially unsafe")
        XCTAssertEqual(permissions.highlighted, 0)
        XCTAssertEqual(titles(permissions.actions), ["Select", "Back"])

        let approvals = try panel(F.approvals)
        XCTAssertEqual(approvals.rows.map(\.label), ["Ask for approval", "Full Access"])
        XCTAssertEqual(approvals.rows[1].detail, "Use with caution: Codex can edit files outside this workspace "
                       + "and access the internet without approval")
    }

    func testExperimentalCheckboxesToggleWithSpace() throws {
        let experimental = try panel(F.experimental)
        XCTAssertEqual(experimental.title, "Experimental features")
        XCTAssertEqual(experimental.subtitle, "Checked features are configured on. Some experimental features take "
                       + "effect only in new tasks or after restarting the Codex server.")
        XCTAssertEqual(experimental.rows.map(\.label), ["JavaScript REPL", "Shell tool", "Voice conversations"])
        XCTAssertEqual(experimental.rows.map(\.checked), [false, true, false])
        XCTAssertEqual(experimental.rows[0].detail, "Enable a persistent Node-backed JavaScript REPL for "
                       + "interactive website debugging and other inline JavaScript execution capabilities.")
        XCTAssertEqual(experimental.activateKeys(for: experimental.rows[1]), space)
        XCTAssertEqual(experimental.actions, [.init(title: "Toggle", keys: space, role: .other),
                                              .init(title: "Save", keys: enter, role: .confirm),
                                              .init(title: "Save/close", keys: [27], role: .dismiss)])
    }

    func testFeedbackCategoriesThenItsNote() throws {
        let feedback = try panel(F.feedback)
        XCTAssertEqual(feedback.title, "How was this?")
        XCTAssertEqual(feedback.rows.map(\.label), ["bug", "bad result", "good result", "safety check", "other"])
        XCTAssertEqual(feedback.rows[2].detail,
                       "Helpful, correct, high‑quality, or delightful result worth celebrating")

        let note = try panel(F.feedbackNote)
        XCTAssertEqual(note.title, "Tell us more (bug)")
        XCTAssertEqual(note.field, .init(kind: .input, label: nil, text: "",
                                         placeholder: "(optional) Write a short description to help us further",
                                         focused: true))
        XCTAssertEqual(texts(note), ["Your feedback can be used to improve ChatGPT. Learn more."])
        XCTAssertTrue(note.rows.isEmpty)
        XCTAssertEqual(note.actions, [.init(title: "Submit", keys: enter, role: .confirm),
                                      .init(title: "Cancel", keys: [27], role: .dismiss)])
    }

    func testReviewPresetsAndItsSearchableBranchList() throws {
        let review = try panel(F.review)
        XCTAssertEqual(review.title, "Select a review preset")
        XCTAssertEqual(review.rows.map(\.label), ["Review against a base branch", "Review uncommitted changes",
                                                  "Review a commit", "Custom review instructions"])
        XCTAssertEqual(review.rows[0].detail, "(PR Style)")

        let branch = try panel(F.reviewBranch)
        XCTAssertEqual(branch.title, "Select a base branch")
        XCTAssertEqual(branch.subtitle, "Current branch: relay/rr-643")
        XCTAssertEqual(branch.field, .init(kind: .search, label: nil, text: "", placeholder: "Type to search branches",
                                           focused: true))
        XCTAssertEqual(branch.rows.map(\.label), ["main", "relay/rr-641", "relay/rr-643"])
        XCTAssertEqual(titles(branch.actions), ["Confirm", "Go back"])

        let typed = try panel(F.reviewBranchTyped)
        XCTAssertEqual(typed.field?.text, "rr-64")
        XCTAssertEqual(typed.rows.map(\.label), ["relay/rr-641", "relay/rr-643"])
        XCTAssertEqual(typed.highlighted, 0)
    }

    func testAgentAndSkills() throws {
        let agent = try panel(F.agent)
        XCTAssertEqual(agent.title, "Subagents")
        XCTAssertEqual(agent.subtitle, "Select an agent to watch. ⌥← previous, ⌥→ next.")
        XCTAssertEqual(agent.rows.map(\.label),
                       ["/root/review (needs approval)", "/root/worker (needs approval)", "Main [default]"])
        XCTAssertEqual(agent.rows.map(\.mark), ["•", "•", "•"])
        XCTAssertEqual(agent.rows.map(\.current), [false, false, true])
        XCTAssertEqual(agent.rows[2].detail, "00000000-0000-0000-0000-000000000001")

        let skills = try panel(F.skills)
        XCTAssertEqual(skills.title, "Skills")
        XCTAssertEqual(skills.subtitle, "Choose an action")
        XCTAssertEqual(skills.rows.map(\.label), ["List skills", "Enable/Disable Skills"])

        let toggle = try panel(F.skillsToggle)
        XCTAssertEqual(toggle.title, "Enable/Disable Skills")
        XCTAssertEqual(toggle.field?.placeholder, "Type to search skills")
        XCTAssertEqual(toggle.rows.map(\.label), ["Repo Scout", "Changelog Writer"])
        XCTAssertEqual(toggle.rows.map(\.checked), [true, false])
        XCTAssertEqual(toggle.hints, [.init(key: "space", verb: "toggle"), .init(key: "esc", verb: "close")])
        XCTAssertEqual(toggle.activateKeys(for: toggle.rows[0]), space, "space/enter toggles")
    }

    func testThemeListWithoutItsPreview() throws {
        let theme = try panel(F.theme)
        XCTAssertEqual(theme.title, "Select Syntax Theme")
        XCTAssertEqual(theme.subtitle, "Move up/down to live preview themes")
        XCTAssertEqual(theme.field?.placeholder, "Type to filter themes...")
        XCTAssertEqual(theme.rows.map(\.label), ["ada", "babbage", "curie", "cushman", "dali", "davinci"])
        XCTAssertEqual(theme.rows.map(\.detail), Array(repeating: nil, count: 6), "the preview is not a description")
        XCTAssertEqual(theme.highlighted, 1)
        XCTAssertTrue(theme.rows[1].current)
    }

    func testStatuslineRowsRuleAndPreview() throws {
        let status = try panel(F.statusline)
        XCTAssertEqual(status.title, "Configure Status Line")
        XCTAssertEqual(status.subtitle, "Select which items to display in the status line.")
        XCTAssertEqual(status.field?.placeholder, "Type to search")
        XCTAssertEqual(status.rows.map(\.label), ["Use theme colors", "project-name", "git-branch", "thread-title",
                                                  "daybreak", "model", "model-with-reasoning"])
        XCTAssertEqual(status.rows.map(\.checked), [true, true, true, true, true, false, false])
        XCTAssertTrue(status.blocks.contains(.rule))
        XCTAssertTrue(status.blocks.contains(.more("↓ more")))
        XCTAssertEqual(texts(status), ["my-project · feature/mixed-preview · Mixed preview thread · Daybreak on"])
        XCTAssertEqual(titles(status.actions), ["Toggle", "Save", "Cancel"], "←/→ reorder stays on the arrow keys")
    }

    func testResumeSessionsWithTheirNotes() throws {
        let resume = try panel(F.resume)
        XCTAssertEqual(resume.title, "Resume a previous session")
        XCTAssertEqual(resume.rows.map(\.label), ["Session 1", "Session 2", "Session 3"])
        XCTAssertEqual(resume.rows.map(\.note), ["now · fcoury/contrast", "2h ago · fcoury/contrast",
                                                 "1d ago · fcoury/contrast"])
        XCTAssertEqual(resume.highlighted, 0)
        XCTAssertEqual(resume.field?.placeholder, "Type to search")
        XCTAssertTrue(texts(resume).contains { $0.hasPrefix("Filter:") })
        XCTAssertEqual(resume.actions, [
            .init(title: "Resume", keys: enter, role: .confirm), .init(title: "Archive", keys: [1], role: .other),
            .init(title: "New", keys: [27], role: .dismiss), .init(title: "Focus", keys: [9], role: .other),
            .init(title: "Dense", keys: [15], role: .other), .init(title: "Preview", keys: [20], role: .other),
            .init(title: "Exp", keys: [5], role: .other),
        ], "Ctrl+C would quit Codex, so it is no button")
    }

    func testRenameIsATextField() throws {
        let rename = try panel(F.rename)
        XCTAssertEqual(rename.title, "Rename thread")
        XCTAssertEqual(rename.field, .init(kind: .input, label: nil, text: "Current project title", placeholder: nil,
                                           focused: true))
        XCTAssertTrue(rename.rows.isEmpty)
        XCTAssertEqual(titles(rename.actions), ["Submit", "Back"])
    }

    /// `/mcp` prints into the history, as `/status` and `/diff` do, so the
    /// copied-output path keeps it; the composer is no panel.
    func testPrintedOutputAndTheComposerOpenNoCard() {
        for screen in [F.mcp, F.composer, F.composerRunning] {
            XCTAssertNil(AgentPrompt.parse(screen, style: .codex))
        }
        XCTAssertTrue(AgentChatCommandOutput.codexScreenCommands.contains("mcp"))
        let printed = AgentChatCommandOutput.addedRows(F.mcp.rows, before: F.composer.rows)
        XCTAssertEqual(printed?.contains("connected-empty: connected (0 tools)"), true)
    }

    /// A view the reader cannot model keeps the snapshot path: its rows go
    /// to the chat and Escape closes it.
    func testAnUnmodelledViewFallsBackToItsText() {
        XCTAssertNil(AgentPrompt.parse(F.feedbackConsent, style: .codex), "a question is not a panel")
        var odd = F.feedback
        let footer = odd.rows.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }!
        odd.rows[footer] = "  Pick a category to continue"
        XCTAssertNil(AgentPrompt.parse(odd, style: .codex), "no keys to offer")
        XCTAssertNotNil(AgentChatCommandOutput.addedRows(odd.rows, before: F.composer.rows))
        // Claude Code's panels are not Codex's.
        XCTAssertNil(AgentPrompt.parse(AgentPanelFixtures.mcp, style: .codex))
        XCTAssertNil(AgentPrompt.parse(F.model, style: .claude))
    }

    // MARK: Driving a view from the card

    private final class FakeTerminal: AgentPromptTerminal {
        var promptStyle: RelayPromptLayout.Style? = .codex
        var screen: AgentPromptScreen?
        var sent: [[UInt8]] = []
        /// The screen after each key press, in order.
        var after: [AgentPromptScreen] = []

        init(_ screen: AgentPromptScreen) { self.screen = screen }

        func readPromptScreen() -> AgentPromptScreen? { screen }

        func sendPromptKeys(_ keys: [UInt8]) -> Bool {
            sent.append(keys)
            if !after.isEmpty { screen = after.removeFirst() }
            return true
        }
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 0)
        var queue: [() -> Void] = []

        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
            queue.append { [self] in
                now = now.addingTimeInterval(delay)
                work()
            }
        }

        func drain() {
            while !queue.isEmpty { queue.removeFirst()() }
        }
    }

    private final class Link: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    private func snapshot(_ screen: AgentPromptScreen?, inputBox: Bool = false) -> AgentChatSessionSnapshot {
        AgentChatSessionSnapshot(agent: .puck, turnActive: false,
                                 signals: .init(phase: .running, promptOnScreen: inputBox),
                                 promptStyle: .codex, screen: screen)
    }

    /// A chat whose Puck, a Codex agent, shows `screen` as a panel card.
    private func chat(showing screen: AgentPromptScreen, through terminal: FakeTerminal) -> (AgentChatModel, Clock) {
        let clock = Clock()
        let chat = AgentChatModel(store: AgentChatStore(directory: nil), link: Link())
        chat.promptTerminal = { _ in terminal }
        chat.makePanelDriver = { AgentPanelDriver(terminal: $0, action: $1, now: { clock.now }, schedule: clock.schedule) }
        chat.schedule = clock.schedule
        chat.refresh([snapshot(screen)])
        chat.refresh([snapshot(screen)])
        return (chat, clock)
    }

    /// Every command's view opens a live card that stays open: nothing is
    /// sent until the person acts on it.
    func testEachCommandOpensALiveCard() {
        let views: [(String, AgentPromptScreen)] = [
            ("/model", F.model), ("/permissions", F.permissions), ("/approvals", F.approvals),
            ("/experimental", F.experimental), ("/feedback", F.feedback), ("/review", F.review),
            ("/agent", F.agent), ("/skills", F.skills), ("/theme", F.theme), ("/statusline", F.statusline),
            ("/resume", F.resume), ("/rename", F.rename),
        ]
        for (command, screen) in views {
            let terminal = FakeTerminal(screen)
            let (chat, _) = chat(showing: screen, through: terminal)
            XCTAssertNotNil(chat.promptCards[.puck]?.prompt.panel, command)
            XCTAssertEqual(terminal.sent, [], command)
        }
    }

    func testPickingAModelThenItsReasoningForTheSessionThenTheCardCollapses() throws {
        let terminal = FakeTerminal(F.model)
        let (chat, clock) = chat(showing: F.model, through: terminal)
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "Select Model and Effort")

        // Clicking GPT-5.6-Luna moves the highlight up one row, then Enter.
        terminal.after = [F.modelUp, F.modelReasoningLuna]
        chat.actOnPanel(.row(6), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [up, enter])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "Select Reasoning Level for GPT-5.6-Luna")
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, false)

        // The footer's "s session" button sends "s"; Codex closes the view.
        let session = try XCTUnwrap(chat.promptCards[.puck]?.prompt.panel?.actions.first { $0.title == "Session" })
        terminal.after = [F.composer]
        chat.actOnPanel(.keys(session.keys), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent.last, Array("s".utf8))
        chat.refresh([snapshot(F.composer, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Select Model and Effort · GPT-5.6-Luna")
    }

    func testTogglingAnExperimentalFeatureSendsDownThenSpace() {
        let terminal = FakeTerminal(F.experimental)
        let (chat, clock) = chat(showing: F.experimental, through: terminal)
        terminal.after = [F.experimentalShell, F.experimentalShellOff]
        chat.actOnPanel(.row(1), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [down, space])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.rows[1].checked, false)

        // Enter saves; Esc would too.
        terminal.after = [F.composer]
        chat.actOnPanel(.keys(enter), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent.last, enter)
    }

    func testTypingFiltersTheBranchListAndEscCloses() {
        let terminal = FakeTerminal(F.reviewBranch)
        let (chat, clock) = chat(showing: F.reviewBranch, through: terminal)
        XCTAssertEqual(AgentPromptText.placeholder(chat.promptCards[.puck]!.prompt, agent: "Puck"),
                       "Type to search branches")
        terminal.after = [F.reviewBranchTyped]
        chat.editDraft("rr-64", for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [Array("rr-64".utf8)])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.field?.text, "rr-64")

        terminal.after = [F.composer]
        chat.pressPanelKeys([27], for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent.last, [27])
        XCTAssertEqual(chat.drafts[.puck], "")
    }

    func testRenameTypesIntoTheFieldAndReturnSubmits() {
        let terminal = FakeTerminal(F.rename)
        let (chat, clock) = chat(showing: F.rename, through: terminal)
        chat.editDraft("Parser", for: .puck)
        XCTAssertTrue(chat.send(to: .puck))
        clock.drain()
        XCTAssertEqual(terminal.sent, [Array("Parser".utf8), enter])
    }
}
