import AppKit
import RelayRemoteProtocol
import SwiftTerm
import XCTest
@testable import relay_runner

/// RR-636: prompts read from recorded provider screens, the exact keys each
/// card action sends, a stale card that refuses to send, and cards that close
/// and record the answer when the terminal answers them.
final class AgentPromptTests: XCTestCase {
    typealias F = AgentPromptFixtures

    private func claude(_ screen: AgentPromptScreen) -> AgentPrompt? { AgentPrompt.parse(screen, style: .claude) }
    private func codex(_ screen: AgentPromptScreen) -> AgentPrompt? { AgentPrompt.parse(screen, style: .codex) }

    // MARK: Claude Code permissions

    func testClaudeCommand() throws {
        let permission = try XCTUnwrap(claude(F.claudeBash)?.permission)
        XCTAssertEqual(permission.action, .command)
        XCTAssertEqual(permission.subject, "swift test --filter AgentChatModelTests")
        XCTAssertEqual(permission.detail, "Run the AgentChatModelTests Swift tests")
        XCTAssertEqual(permission.question, "Do you want to proceed?")
        XCTAssertEqual(permission.allow, AgentPromptOption(number: 1, label: "Yes", key: Array("1".utf8)))
        XCTAssertEqual(permission.session, AgentPromptOption(number: 2, label: "Yes, and don’t ask again for: swift test *",
                                                             key: Array("2".utf8)))
        XCTAssertEqual(permission.sessionTitle, "Don’t ask again for: swift test *")
        // "3. Yes, and switch to auto mode" is not offered on the card.
        XCTAssertEqual(permission.deny, AgentPromptOption(number: 4, label: "No", key: Array("4".utf8)))
        XCTAssertEqual(permission.highlighted, 1)
        XCTAssertFalse(permission.amending)
    }

    func testClaudeCommandHighlightAndAmendKeepTheSamePrompt() throws {
        let highlighted = try XCTUnwrap(claude(F.claudeBashDenyHighlighted))
        let amending = try XCTUnwrap(claude(F.claudeBashAmending))
        XCTAssertEqual(highlighted.permission?.highlighted, 4)
        XCTAssertEqual(highlighted.permission?.amending, false)
        XCTAssertEqual(amending.permission?.highlighted, 4)
        XCTAssertEqual(amending.permission?.amending, true, "Typing after Tab on No is amending it")
        XCTAssertEqual(highlighted.fingerprint, amending.fingerprint)
        XCTAssertNotEqual(highlighted.fingerprint, claude(F.claudeEdit)?.fingerprint)
    }

    func testClaudeEdit() throws {
        let permission = try XCTUnwrap(claude(F.claudeEdit)?.permission)
        XCTAssertEqual(permission.action, .edit)
        XCTAssertEqual(permission.subject, "README.md")
        XCTAssertEqual(permission.detail, "1 line added, 1 removed")
        XCTAssertEqual(permission.question, "Do you want to make this edit to README.md?")
        XCTAssertEqual(permission.sessionTitle, "Switch to accept edits for this session")
        XCTAssertEqual(permission.deny.number, 3)
        XCTAssertEqual(permission.deny.label, "No")
    }

    func testClaudeWrite() throws {
        let permission = try XCTUnwrap(claude(F.claudeWrite)?.permission)
        XCTAssertEqual(permission.action, .write)
        XCTAssertEqual(permission.subject, "notes/todo.txt")
        XCTAssertEqual(permission.detail, "1 line")
        XCTAssertEqual(permission.question, "Do you want to create todo.txt?")
    }

    func testClaudeWebFetch() throws {
        let permission = try XCTUnwrap(claude(F.claudeFetch)?.permission)
        XCTAssertEqual(permission.action, .fetch)
        XCTAssertEqual(permission.subject, "https://example.com/")
        XCTAssertEqual(permission.detail, "Claude wants to fetch content from example.com")
        XCTAssertEqual(permission.session?.label, "Yes, and don't ask again for example.com")
        XCTAssertEqual(permission.deny, AgentPromptOption(number: 3, label: "No, and tell Claude what to do differently",
                                                          key: Array("3".utf8)))
    }

    func testClaudeMCPTool() throws {
        let permission = try XCTUnwrap(claude(F.claudeMCPTool)?.permission)
        XCTAssertEqual(permission.action, .tool)
        XCTAssertEqual(permission.subject, "tickets — Create Ticket Tool")
        XCTAssertEqual(permission.detail, "title: \"Fix the chat\"\npriority: \"high\"")
        XCTAssertEqual(permission.sessionTitle, "Don't ask again for this tool in this project")
        XCTAssertEqual(permission.deny.number, 3)
    }

    // MARK: Claude Code questions

    func testClaudeSingleQuestion() throws {
        let question = try XCTUnwrap(claude(F.claudeQuestion)?.question)
        XCTAssertEqual(question.header, "Tests")
        XCTAssertEqual(question.question, "Which suite should I run first?")
        XCTAssertEqual(question.options, [
            .init(number: 1, label: "Chat model", description: "AgentChatModelTests, the fastest", checked: nil),
            .init(number: 2, label: "Chat view", description: "Renders the chat panel", checked: nil),
            .init(number: 3, label: "Terminal", description: "EmbeddedTerminalSessionTests", checked: nil),
        ])
        XCTAssertEqual(question.other?.number, 4)
        XCTAssertNil(question.otherText)
        XCTAssertFalse(question.multiSelect)
        XCTAssertNil(question.tabs)
        XCTAssertNil(question.chat, "Claude Code 2.1.346 offers no Chat about this row")
        XCTAssertEqual(question.highlighted, 1)
        XCTAssertFalse(question.editingOther)

        let second = try XCTUnwrap(claude(F.claudeQuestionSecond))
        XCTAssertEqual(second.question?.highlighted, 2)
        XCTAssertEqual(second.fingerprint, claude(F.claudeQuestion)?.fingerprint)
        let other = try XCTUnwrap(claude(F.claudeQuestionOther))
        XCTAssertEqual(other.question?.highlighted, 4)
        XCTAssertEqual(other.question?.editingOther, true)
        XCTAssertEqual(other.fingerprint, second.fingerprint)
    }

    /// User, 2026-12-20: a wrapped question showed the terminal's "│" bars.
    func testAWrappedQuestionLosesItsBars() throws {
        var screen = F.claudeQuestion
        let index = try XCTUnwrap(screen.rows.firstIndex { $0.contains("Which suite should I run first?") })
        let indent = String(screen.rows[index].prefix { $0 == " " })
        screen.rows[index] = indent + "│ Which suite should I │"
        screen.rows.insert(indent + "│ run first?", at: index + 1)
        let question = try XCTUnwrap(claude(screen)?.question)
        XCTAssertEqual(question.question, "Which suite should I run first?")
        XCTAssertEqual(question.options.count, 3)
    }

    func testClaudeMultiSelect() throws {
        let question = try XCTUnwrap(claude(F.claudeMultiSelect)?.question)
        XCTAssertTrue(question.multiSelect)
        XCTAssertEqual(question.header, "Platforms")
        XCTAssertEqual(question.options.map(\.label), ["Mac", "iPhone", "Web"])
        XCTAssertEqual(question.options.map(\.checked), [false, false, false])
        XCTAssertEqual(question.options.first?.description, "The Agents page chat")
        XCTAssertEqual(question.other?.checked, false)
        XCTAssertEqual(question.actionRow, "Submit")
        XCTAssertEqual(question.actionRowNumber, 5)

        let checked = try XCTUnwrap(claude(F.claudeMultiSelectChecked)?.question)
        XCTAssertEqual(checked.options.map(\.checked), [true, true, false])
        XCTAssertEqual(checked.highlighted, 2)
        XCTAssertEqual(claude(F.claudeMultiSelectSubmit)?.question?.highlighted, 5)

        let typed = try XCTUnwrap(claude(F.claudeMultiSelectOtherTyped)?.question)
        XCTAssertEqual(typed.otherText, "Linux")
        XCTAssertEqual(typed.other?.checked, true, "Typing an answer ticks it")
        XCTAssertTrue(typed.editingOther)
    }

    func testClaudeSeveralQuestions() throws {
        let first = try XCTUnwrap(claude(F.claudeSeveralQuestions))
        let question = try XCTUnwrap(first.question)
        XCTAssertEqual(question.tabs, [.init(title: "Scope", done: false), .init(title: "Keys", done: false),
                                       .init(title: "Submit", done: false)])
        XCTAssertEqual(question.currentTab, 0)
        XCTAssertEqual(question.question, "Which prompts should the chat answer?")
        XCTAssertEqual(question.options.map(\.label), ["Permissions", "Questions"])
        XCTAssertFalse(question.multiSelect)

        let second = try XCTUnwrap(claude(F.claudeSeveralQuestionsSecond))
        XCTAssertEqual(second.fingerprint, first.fingerprint, "One prompt across its tabs")
        XCTAssertEqual(second.question?.currentTab, 1)
        XCTAssertEqual(second.question?.tabs?.first?.done, true)
        XCTAssertEqual(second.question?.multiSelect, true)
        XCTAssertEqual(second.question?.actionRow, "Next")

        let submit = try XCTUnwrap(claude(F.claudeSeveralQuestionsSubmit)?.question)
        XCTAssertTrue(submit.isSubmitStep)
        XCTAssertEqual(submit.options.map(\.label), ["Submit answers", "Cancel"])
        XCTAssertEqual(submit.summary, ["Scope:  Permissions", "Keys:   Digits, Arrows"])
        XCTAssertNil(submit.other)
    }

    // MARK: Codex approvals

    func testCodexCommand() throws {
        let permission = try XCTUnwrap(codex(F.codexCommand)?.permission)
        XCTAssertEqual(permission.action, .command)
        XCTAssertEqual(permission.subject, "echo hello world")
        XCTAssertEqual(permission.detail, "this is a test reason such as one that would be produced by the model")
        XCTAssertEqual(permission.question, "Would you like to run the following command?")
        XCTAssertEqual(permission.allow, AgentPromptOption(number: 1, label: "Yes, proceed", key: Array("y".utf8)))
        XCTAssertNil(permission.session)
        XCTAssertEqual(permission.deny, AgentPromptOption(number: 2, label: "No, and tell Codex what to do differently",
                                                          key: [27]))
    }

    func testCodexCommandWithPrefixAndMultiline() throws {
        let prefix = try XCTUnwrap(codex(F.codexCommandPrefix)?.permission)
        XCTAssertEqual(prefix.session?.key, Array("p".utf8))
        XCTAssertEqual(prefix.sessionTitle, "Don't ask again for commands that start with `echo hello world`")
        let multiline = try XCTUnwrap(codex(F.codexCommandMultiline)?.permission)
        XCTAssertEqual(multiline.subject, "python - <<'PY'\nprint('hello')\nPY")
    }

    func testCodexPatch() throws {
        let permission = try XCTUnwrap(codex(F.codexPatch)?.permission)
        XCTAssertEqual(permission.action, .edit)
        XCTAssertEqual(permission.subject, "/tmp/project/README.md")
        XCTAssertEqual(permission.detail, "The model wants to apply changes")
        XCTAssertEqual(permission.session, AgentPromptOption(number: 2, label: "Yes, and don't ask again for these files",
                                                             key: Array("a".utf8)))
    }

    // MARK: Fallback

    /// User, 2026-12-20: in a narrow pane /model wrapped its details and its
    /// footer, and the chat showed the screen as text instead of a menu.
    func testTheModelPickerReadsInANarrowPane() throws {
        let prompt = try XCTUnwrap(claude(F.claudeModelPickerNarrow))
        // The model card, as in a wide pane: effort and "this session only" too.
        let panel = try XCTUnwrap(prompt.panel)
        XCTAssertEqual(panel.controls.count, 1)
        XCTAssertTrue(panel.hints.contains { $0.key == "s" }, "\(panel.hints)")
        XCTAssertTrue(panel.hints.contains { $0.key == "esc" }, "\(panel.hints)")
        let picker = try XCTUnwrap(prompt.picker)
        XCTAssertEqual(picker.title, "Select model")
        XCTAssertEqual(picker.subtitle, "Your pick is the default for new sessions. For other models, use --model.")
        XCTAssertEqual(picker.options.map(\.label),
                       ["Default (recommended)", "Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5", "More models"])
        XCTAssertEqual(picker.options[1].detail, "For complex work and everyday tasks")
        XCTAssertEqual(picker.options[1].current, true)
        XCTAssertEqual(picker.highlighted, 2)
        XCTAssertEqual(picker.options.map(\.position), [1, 2, 3, 4, 5, 6])
    }

    func testUnknownScreensFallBackToTheBanner() {
        XCTAssertEqual(claude(F.claudeModelPicker)?.picker?.title, "Select model",
                       "The /model picker is a list card (user, 2026-12-15)")
        XCTAssertNil(claude(F.claudeBashDenied), "The input box after a denial")
        XCTAssertNil(claude(F.claudeQuestionAnswered), "The input box after an answer")
        XCTAssertNil(codex(F.codexQuestion), "Codex's question overlay stays in the terminal")
        XCTAssertNil(claude(AgentPromptScreen(text: AgentPanelSplitTests.claudeScreen(cols: 100, outputLines: 4)
            .replacingOccurrences(of: "\r", with: ""))))
        XCTAssertNil(claude(AgentPromptScreen(rows: [])))
        // Each provider reads only its own screens.
        XCTAssertNil(codex(F.claudeBash))
        XCTAssertNil(claude(F.codexCommand))
        // A known prompt with a title the chat does not know is left alone.
        var unknown = F.claudeBash
        unknown.rows = unknown.rows.map { $0 == " Bash command" ? " Read file" : $0 }
        XCTAssertNil(claude(unknown))
        // So is one that has lost its footer, as mid-draw.
        var partial = F.claudeBash
        partial.rows = partial.rows.map { $0.contains("esc to cancel") ? "" : $0 }
        XCTAssertNil(claude(partial))
    }

    // MARK: Keys

    private func keys(_ action: AgentPromptAction, _ screen: AgentPromptScreen,
                      style: RelayPromptLayout.Style = .claude) -> [[UInt8]]? {
        AgentPrompt.parse(screen, style: style).flatMap { AgentPromptPlan.steps(action, for: $0) }?.map(\.keys)
    }

    func testPermissionActionsSendTheProvidersKeys() {
        XCTAssertEqual(keys(.allow, F.claudeBash), [Array("1".utf8)])
        XCTAssertEqual(keys(.allowForSession, F.claudeBash), [Array("2".utf8)])
        XCTAssertEqual(keys(.deny, F.claudeBash), [Array("4".utf8)])
        XCTAssertEqual(keys(.deny, F.claudeEdit), [Array("3".utf8)])
        XCTAssertEqual(keys(.allowForSession, F.claudeFetch), [Array("2".utf8)])
        XCTAssertNil(keys(.allow, F.claudeBashAmending), "Keys never land in an option the person is amending")
        XCTAssertEqual(keys(.allow, F.codexCommand, style: .codex), [Array("y".utf8)])
        XCTAssertNil(keys(.allowForSession, F.codexCommand, style: .codex))
        XCTAssertEqual(keys(.deny, F.codexCommand, style: .codex), [[27]])
        XCTAssertEqual(keys(.allowForSession, F.codexCommandPrefix, style: .codex), [Array("p".utf8)])
        XCTAssertEqual(keys(.allowForSession, F.codexPatch, style: .codex), [Array("a".utf8)])
        // Every permission step must end with the prompt gone.
        let steps = claude(F.claudeBash).flatMap { AgentPromptPlan.steps(.allow, for: $0) }
        XCTAssertEqual(steps?.map(\.expect), [.closed])
    }

    func testQuestionActionsSendTheProvidersKeys() {
        let down = AgentPromptPlan.down, up = AgentPromptPlan.up
        XCTAssertEqual(keys(.choose(2), F.claudeQuestion), [Array("2".utf8)])
        XCTAssertNil(keys(.choose(4), F.claudeQuestion), "The free-text option is not chosen by number")
        XCTAssertNil(keys(.toggle(1), F.claudeQuestion))
        XCTAssertEqual(keys(.other("Unit tests"), F.claudeQuestion),
                       [down, down, down, Array("Unit tests".utf8), AgentPromptPlan.enter])
        XCTAssertEqual(claude(F.claudeQuestion).flatMap { AgentPromptPlan.steps(.other("Unit tests"), for: $0) }?.map(\.expect),
                       [.highlighted(2), .highlighted(3), .editingOther, .editingOther, .closed])

        XCTAssertEqual(keys(.toggle(3), F.claudeMultiSelectChecked), [down, AgentPromptPlan.space])
        XCTAssertEqual(keys(.toggle(1), F.claudeMultiSelectChecked), [up, AgentPromptPlan.space])
        XCTAssertEqual(claude(F.claudeMultiSelectChecked).flatMap { AgentPromptPlan.steps(.toggle(1), for: $0) }?.last?.expect,
                       .checked(1, false))
        XCTAssertEqual(keys(.next, F.claudeMultiSelectChecked), [down, down, down, AgentPromptPlan.enter])
        XCTAssertEqual(keys(.other("Linux"), F.claudeMultiSelect),
                       [down, down, down, Array("Linux".utf8), down, AgentPromptPlan.enter])
        XCTAssertNil(keys(.other("Again"), F.claudeMultiSelectOtherTyped), "Typed in the terminal already")

        XCTAssertEqual(keys(.choose(1), F.claudeSeveralQuestions), [Array("1".utf8)])
        XCTAssertEqual(claude(F.claudeSeveralQuestions).flatMap { AgentPromptPlan.steps(.choose(1), for: $0) }?.last?.expect,
                       .tab(1))
        XCTAssertEqual(keys(.next, F.claudeSeveralQuestionsSecond), [AgentPromptPlan.right])
        XCTAssertEqual(keys(.back, F.claudeSeveralQuestionsSecond), [AgentPromptPlan.left])
        XCTAssertNil(keys(.back, F.claudeSeveralQuestions))
        XCTAssertEqual(keys(.choose(1), F.claudeSeveralQuestionsSubmit), [Array("1".utf8)])
        XCTAssertNil(keys(.other("x"), F.claudeSeveralQuestionsSubmit))
        // Skip is the footer's "Esc to cancel", on any question or tab.
        XCTAssertEqual(keys(.cancel, F.claudeQuestion), [[27]])
        XCTAssertEqual(keys(.cancel, F.claudeSeveralQuestionsSecond), [[27]])
        XCTAssertEqual(keys(.cancel, F.claudeSeveralQuestionsSubmit), [[27]])
        XCTAssertEqual(claude(F.claudeQuestion).flatMap { AgentPromptPlan.steps(.cancel, for: $0) }?.last?.expect, .closed)
    }

    // MARK: Responder

    private final class FakeTerminal: AgentPromptTerminal {
        var promptStyle: RelayPromptLayout.Style?
        var screen: AgentPromptScreen?
        var accepts = true
        var sent: [[UInt8]] = []
        /// The screen after each key press, in order.
        var after: [AgentPromptScreen] = []

        init(_ style: RelayPromptLayout.Style, _ screen: AgentPromptScreen) {
            promptStyle = style
            self.screen = screen
        }

        func readPromptScreen() -> AgentPromptScreen? { screen }

        func sendPromptKeys(_ keys: [UInt8]) -> Bool {
            guard accepts else { return false }
            sent.append(keys)
            if !after.isEmpty { screen = after.removeFirst() }
            return true
        }
    }

    /// A clock and a queue the test drains, so a responder runs without waiting.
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

    private func respond(_ terminal: FakeTerminal, card: AgentPromptScreen, _ action: AgentPromptAction)
        -> AgentPromptResponder.Outcome? {
        let clock = Clock()
        let fingerprint = AgentPrompt.parse(card, style: terminal.promptStyle!)!.fingerprint
        let responder = AgentPromptResponder(terminal: terminal, fingerprint: fingerprint, action: action,
                                             now: { clock.now }, schedule: clock.schedule)
        var outcome: AgentPromptResponder.Outcome?
        responder.start { outcome = $0 }
        clock.drain()
        return outcome
    }

    func testAStaleCardRefusesToSend() {
        // Another prompt has taken the card's place.
        let replaced = FakeTerminal(.claude, F.claudeEdit)
        XCTAssertEqual(respond(replaced, card: F.claudeBash, .allow), .stale)
        XCTAssertEqual(replaced.sent, [])
        // The prompt is gone.
        let gone = FakeTerminal(.claude, F.claudeBashDenied)
        XCTAssertEqual(respond(gone, card: F.claudeBash, .allow), .stale)
        XCTAssertEqual(gone.sent, [])
        // The screen cannot be read.
        let unreadable = FakeTerminal(.claude, F.claudeBash)
        unreadable.screen = nil
        XCTAssertEqual(respond(unreadable, card: F.claudeBash, .allow), .failed)
        XCTAssertEqual(unreadable.sent, [])
        // The person is amending an option in the terminal.
        let amending = FakeTerminal(.claude, F.claudeBashAmending)
        XCTAssertEqual(respond(amending, card: F.claudeBashDenyHighlighted, .deny), .failed)
        XCTAssertEqual(amending.sent, [])
    }

    func testAnAnswerIsDoneOnlyWhenTheScreenShowsIt() {
        let terminal = FakeTerminal(.claude, F.claudeBash)
        terminal.after = [F.claudeBashDenied]
        XCTAssertEqual(respond(terminal, card: F.claudeBash, .deny), .done)
        XCTAssertEqual(terminal.sent, [Array("4".utf8)])

        let ignored = FakeTerminal(.claude, F.claudeBash)
        XCTAssertEqual(respond(ignored, card: F.claudeBash, .allow), .failed, "The prompt never went away")
        XCTAssertEqual(ignored.sent, [Array("1".utf8)], "One key, never repeated")

        let refused = FakeTerminal(.claude, F.claudeBash)
        refused.accepts = false
        XCTAssertEqual(respond(refused, card: F.claudeBash, .allow), .failed)
    }

    func testEachStepWaitsForTheScreenBeforeTheNext() {
        let terminal = FakeTerminal(.claude, F.claudeQuestion)
        terminal.after = [F.claudeQuestionSecond, F.claudeQuestionThird, F.claudeQuestionOther,
                          F.claudeQuestionOther, F.claudeQuestionAnswered]
        XCTAssertEqual(respond(terminal, card: F.claudeQuestion, .other("Unit tests")), .done)
        XCTAssertEqual(terminal.sent, [AgentPromptPlan.down, AgentPromptPlan.down, AgentPromptPlan.down,
                                       Array("Unit tests".utf8), AgentPromptPlan.enter])

        // A screen that stops matching midway ends the answer there.
        let stuck = FakeTerminal(.claude, F.claudeQuestion)
        stuck.after = [F.claudeQuestionSecond, F.claudeQuestionSecond]
        XCTAssertEqual(respond(stuck, card: F.claudeQuestion, .other("Unit tests")), .failed)
        XCTAssertEqual(stuck.sent.count, 2)
    }

    // MARK: Cards in the chat

    private final class Link: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        var sent: [Frame] = []
        func send(_ frame: Frame) -> Bool { sent.append(frame); return true }
        func connectIfNeeded() {}
        func close() {}
    }

    private func model(_ link: Link = Link()) -> AgentChatModel {
        AgentChatModel(store: AgentChatStore(directory: nil),
                       link: link)
    }

    private func snapshot(_ screen: AgentPromptScreen?, style: RelayPromptLayout.Style = .claude,
                          inputBox: Bool = false, agent: SessionAgent = .puck) -> AgentChatSessionSnapshot {
        AgentChatSessionSnapshot(agent: agent, turnActive: true,
                                 signals: .init(phase: .running, promptOnScreen: inputBox),
                                 promptStyle: style, screen: screen)
    }

    func testACardOpensOnceTheScreenHoldsStill() {
        let chat = model()
        chat.refresh([snapshot(F.claudeBash)])
        XCTAssertNil(chat.promptCards[.puck], "One read could be a screen mid-draw")
        chat.refresh([snapshot(F.claudeBash)])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt, claude(F.claudeBash))
        // Another agent's screen leaves Puck's card alone.
        chat.refresh([snapshot(F.claudeBash), snapshot(nil, inputBox: true, agent: .george)])
        XCTAssertNotNil(chat.promptCards[.puck])
        XCTAssertNil(chat.promptCards[.george])
    }

    func testAnsweringInTheTerminalClosesTheCardAndRecordsIt() {
        let chat = model()
        chat.refresh([snapshot(F.claudeBash)])
        chat.refresh([snapshot(F.claudeBash)])
        XCTAssertNotNil(chat.promptCards[.puck])
        // The person presses 4 in the terminal pane.
        chat.refresh([snapshot(F.claudeBashDenied, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Denied · swift test --filter AgentChatModelTests")
        XCTAssertEqual(chat.messages(.puck).last?.status, .denied)

        // A question answered in the terminal records the answer it shows.
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(F.claudeQuestionSecond)])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.question?.highlighted, 2, "The card follows the terminal")
        chat.refresh([snapshot(F.claudeQuestionAnswered, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Answered · Chat view")

        // Codex: its history row says how the approval went.
        let approved = AgentPromptScreen(rows: Array(repeating: "", count: 34) + [
            "✔ You approved codex to run echo hello world this time", "", "",
            "› Ask Codex to do anything", "", "  100% context left · ? for shortcuts",
        ])
        chat.refresh([snapshot(F.codexCommand, style: .codex)])
        chat.refresh([snapshot(F.codexCommand, style: .codex)])
        XCTAssertNotNil(chat.promptCards[.puck])
        chat.refresh([snapshot(approved, style: .codex, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Allowed · echo hello world")
        XCTAssertEqual(chat.messages(.puck).last?.status, .allowed)
    }

    /// An approval with a title the chat does not know: only the terminal answers it.
    static var unknownApproval: AgentPromptScreen {
        var screen = F.claudeBash
        screen.rows = screen.rows.map { $0 == " Bash command" ? " Read file" : $0 }
        return screen
    }

    func testACardThatCannotBeReadForAMomentStays() {
        let chat = model()
        chat.refresh([snapshot(F.claudeBash)])
        chat.refresh([snapshot(F.claudeBash)])
        // Scrolled back: nothing can be read, so nothing changes.
        chat.refresh([snapshot(nil)])
        chat.refresh([snapshot(nil)])
        chat.refresh([snapshot(nil)])
        XCTAssertNotNil(chat.promptCards[.puck])
        // A screen that shows no prompt for long enough closes it.
        for _ in 0..<AgentPromptTracker.missingLimit { chat.refresh([snapshot(Self.unknownApproval)]) }
        XCTAssertNil(chat.promptCards[.puck])
    }

    func testTheBannerShowsOnlyForScreensTheChatCannotAnswer() {
        let chat = model()
        var now = Date(timeIntervalSince1970: 0)
        chat.now = { now }
        for _ in 0..<4 {
            chat.refresh([snapshot(F.claudeBash)])
            now = now.addingTimeInterval(1)
        }
        XCTAssertNotNil(chat.promptCards[.puck])
        XCTAssertNil(chat.terminalNeeds[.puck], "The card answers it")

        let other = model()
        other.now = { now }
        for _ in 0..<4 {
            other.refresh([snapshot(Self.unknownApproval)])
            now = now.addingTimeInterval(1)
        }
        XCTAssertNil(other.promptCards[.puck])
        XCTAssertEqual(other.terminalNeeds[.puck], .prompt)
    }

    private func answering(_ chat: AgentChatModel, through terminal: FakeTerminal) -> Clock {
        let clock = Clock()
        chat.promptTerminal = { _ in terminal }
        chat.makeResponder = { terminal, fingerprint, action in
            AgentPromptResponder(terminal: terminal, fingerprint: fingerprint, action: action,
                                 now: { clock.now }, schedule: clock.schedule)
        }
        return clock
    }

    func testACardAnswerSendsItsKeysAndRecordsIt() {
        let chat = model()
        let terminal = FakeTerminal(.claude, F.claudeBash)
        terminal.after = [F.claudeBashDenied]
        let clock = answering(chat, through: terminal)
        chat.refresh([snapshot(F.claudeBash)])
        chat.refresh([snapshot(F.claudeBash)])
        chat.answerPrompt(.allowForSession, for: .puck)
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, true)
        clock.drain()
        XCTAssertEqual(terminal.sent, [Array("2".utf8)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Allowed for this session · swift test --filter AgentChatModelTests")
        // The tracker does not record it a second time.
        chat.refresh([snapshot(F.claudeBashDenied, inputBox: true)])
        XCTAssertEqual(chat.messages(.puck).filter { $0.role == .status }.count, 1)
    }

    func testSkippingAQuestionClosesTheCardAndRecordsIt() {
        let chat = model()
        let terminal = FakeTerminal(.claude, F.claudeQuestion)
        terminal.after = [F.claudeQuestionAnswered]
        let clock = answering(chat, through: terminal)
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.answerPrompt(.cancel, for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [[27]])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "Skipped")
    }

    func testAClosedQuestionDoesNotComeBackFromALateRedraw() {
        let chat = model()
        var now = Date(timeIntervalSince1970: 0)
        chat.now = { now }
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(F.claudeQuestion)])
        XCTAssertNotNil(chat.promptCards[.puck])
        chat.refresh([snapshot(nil, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        // The screen shows the same question again for a moment.
        now = now.addingTimeInterval(10)
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(nil, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).filter { $0.role == .status }.count, 1, "One record, not two")
        // Asked again later, it is a new question.
        now = now.addingTimeInterval(AgentPromptTracker.reopenQuiet)
        chat.refresh([snapshot(F.claudeQuestion)])
        chat.refresh([snapshot(F.claudeQuestion)])
        XCTAssertNotNil(chat.promptCards[.puck])
    }

    func testAMenuOpenedAgainByACommandComesBack() {
        let model = { AgentPrompt.parse(F.claudeModelPickerNarrow, style: .claude) }
        var tracker = AgentPromptTracker()
        let start = Date(timeIntervalSince1970: 0)
        _ = tracker.update(model(), readable: true, inputBoxShown: false, now: start)
        XCTAssertEqual(tracker.update(model(), readable: true, inputBoxShown: false, now: start).count, 1)
        XCTAssertEqual(tracker.update(nil, readable: true, inputBoxShown: true, now: start).count, 1, "Closed")
        // /model again a few seconds later.
        tracker.forgetClosed()
        _ = tracker.update(model(), readable: true, inputBoxShown: false, now: start.addingTimeInterval(5))
        _ = tracker.update(model(), readable: true, inputBoxShown: false, now: start.addingTimeInterval(5.1))
        XCTAssertNotNil(tracker.open, "The second /model opens its card")
    }

    func testAMenuCardOpensBetweenRefreshes() {
        let chat = model()
        var scheduled: [() -> Void] = []
        chat.schedule = { _, work in scheduled.append(work) }
        var screen: AgentPromptScreen? = F.claudeModelPickerNarrow
        chat.start { [unowned self] in [self.snapshot(screen)] }
        chat.refresh([snapshot(screen)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(scheduled.count, 1, "A half-read menu is read again before the next refresh")
        scheduled.removeFirst()()
        XCTAssertNotNil(chat.promptCards[.puck])
        XCTAssertTrue(scheduled.isEmpty, "No more quick reads once the card is open")
        screen = nil
    }

    func testTheTextBoxDeniesThenSaysWhatToDoInstead() throws {
        let link = Link()
        let chat = model(link)
        let terminal = FakeTerminal(.claude, F.claudeBash)
        terminal.after = [F.claudeBashDenied]
        let clock = answering(chat, through: terminal)
        chat.refresh([snapshot(F.claudeBash)])
        chat.refresh([snapshot(F.claudeBash)])
        chat.drafts[.puck] = "Run the view tests instead"
        XCTAssertTrue(chat.send(to: .puck))
        XCTAssertTrue(link.sent.isEmpty, "The message waits for the denial")
        clock.drain()
        XCTAssertEqual(terminal.sent, [Array("4".utf8)])
        XCTAssertEqual(chat.messages(.puck).map(\.text).suffix(2),
                       ["Denied · swift test --filter AgentChatModelTests", "Run the view tests instead"])
        guard case .utterance(let utterance) = try XCTUnwrap(link.sent.last) else { return XCTFail("No message sent") }
        XCTAssertEqual(utterance.text, "Run the view tests instead")
    }

    func testAStaleAnswerLeavesTheCardAndSaysSo() {
        let chat = model()
        let terminal = FakeTerminal(.claude, F.claudeEdit)
        let clock = answering(chat, through: terminal)
        chat.refresh([snapshot(F.claudeBash)])
        chat.refresh([snapshot(F.claudeBash)])
        chat.drafts[.puck] = "Try again"
        chat.send(to: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [])
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, false)
        XCTAssertNotNil(chat.promptCards[.puck]?.notice)
        XCTAssertEqual(chat.drafts[.puck], "Try again", "The words are kept for the next try")

        // The same for a question's answer typed in the text box.
        let asked = model()
        let questionTerminal = FakeTerminal(.claude, F.claudeBash)
        let questionClock = answering(asked, through: questionTerminal)
        asked.refresh([snapshot(F.claudeQuestion)])
        asked.refresh([snapshot(F.claudeQuestion)])
        asked.drafts[.puck] = "A sidebar instead"
        asked.send(to: .puck)
        questionClock.drain()
        XCTAssertEqual(questionTerminal.sent, [])
        XCTAssertEqual(asked.drafts[.puck], "A sidebar instead")
        XCTAssertEqual(asked.promptCards[.puck]?.otherDraft, "")
    }

    // MARK: The live terminal

    func testTheTerminalReadsTheScreenTheParserWasTestedOn() throws {
        let view = RelayTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.getTerminal().resize(cols: 100, rows: 40)
        let fixture = F.claudeSeveralQuestions
        var text = "\u{1B}[2J\u{1B}[H"
        for (index, row) in fixture.rows.enumerated() {
            var line = ""
            for (offset, character) in row.enumerated() {
                if fixture.inverse[index]?.contains(where: { $0.lowerBound == offset }) == true { line += "\u{1B}[7m" }
                if fixture.inverse[index]?.contains(where: { $0.upperBound == offset }) == true { line += "\u{1B}[27m" }
                line.append(character)
            }
            text += line + "\u{1B}[0m" + (index + 1 < fixture.rows.count ? "\r\n" : "")
        }
        text += "\u{1B}[\(fixture.cursor.row + 1);\(fixture.cursor.col + 1)H"
        view.feed(text: text)
        let screen = try XCTUnwrap(view.readPromptScreen())
        XCTAssertEqual(screen.rows, fixture.rows)
        XCTAssertEqual(screen.cursor, fixture.cursor)
        XCTAssertEqual(screen.inverse[33], fixture.inverse[33])
        XCTAssertEqual(AgentPrompt.parse(screen, style: .claude), claude(fixture))
    }
}
