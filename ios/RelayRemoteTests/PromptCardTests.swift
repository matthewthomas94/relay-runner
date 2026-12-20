import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import RelayRemote

/// RR-644: the card view model turns the Mac chat's card into what the
/// phone draws and each control into the answer the Mac's card takes.
@MainActor
final class PromptCardTests: XCTestCase {
    private let approval = PromptCard(
        agent: "sky", cardId: "c1", kind: .permission, title: "Sky wants to run a command", subtitle: "in ~/dev",
        subject: "swift test", permission: "command",
        field: PromptCardField(placeholder: "Or tell Sky what to do instead", action: "instead"),
        actions: [PromptCardAction(id: "allow", title: "Allow", primary: true),
                  PromptCardAction(id: "allow_session", title: "Don’t ask again"),
                  PromptCardAction(id: "deny", title: "Deny")])

    private let question = PromptCard(
        agent: "sky", cardId: "q1", kind: .question, title: "Tests", message: "Which suite?",
        tabs: [PromptCardTab(title: "Tests", done: true), PromptCardTab(title: "Order")], activeTab: 1,
        rows: [PromptCardRow(label: "Chat model", mark: "1"), PromptCardRow(label: "Chat view", mark: "2")],
        highlighted: 0, field: PromptCardField(label: "Something else", placeholder: "Type your own answer",
                                               action: "other"),
        actions: [PromptCardAction(id: "back", title: "Back"), PromptCardAction(id: "next", title: "Next", primary: true)])

    private let picker = PromptCard(
        agent: "sky", cardId: "p1", kind: .picker, title: "Trust this folder?",
        rows: [PromptCardRow(label: "Yes"), PromptCardRow(label: "No")], highlighted: 1,
        field: PromptCardField(placeholder: "Type to search", action: "search"),
        actions: [PromptCardAction(id: "cancel", title: "Close")])

    private let panel = PromptCard(
        agent: "sky", cardId: "m1", kind: .panel, title: "Select model",
        tabs: [PromptCardTab(title: "Status"), PromptCardTab(title: "Config")], activeTab: 0, tabsSelectable: true,
        rows: [PromptCardRow(label: "Opus 5.5", current: true), PromptCardRow(label: "Legacy", disabled: true)],
        highlighted: 0, field: PromptCardField(label: "Rule", action: "type"),
        chooser: PromptCardChooser(options: ["Low", "Medium", "High"], selected: 1),
        blocks: [PromptCardBlock(type: "heading", text: "Models"), PromptCardBlock(type: "row", index: 0),
                 PromptCardBlock(type: "row", index: 1), PromptCardBlock(type: "row", index: 7),
                 PromptCardBlock(type: "sparkline"), PromptCardBlock(type: "chooser"),
                 PromptCardBlock(type: "control", text: "◐ Medium effort",
                                 actions: [PromptCardAction(id: "control.0.0", title: "←")]),
                 PromptCardBlock(type: "rule")],
        actions: [PromptCardAction(id: "key.0", title: "Save", primary: true)])

    // MARK: What it draws

    func testEachKindDrawsItsParts() {
        let approval = PromptCardModel(card: approval)
        XCTAssertEqual(approval.items, [.field])
        XCTAssertEqual(approval.icon, .laptop)
        XCTAssertEqual(approval.footer(agentName: "Sky"), "Sky · waiting for your answer")
        XCTAssertEqual(approval.fieldSubmitTitle, "Deny and send")

        XCTAssertEqual(PromptCardModel(card: question).items, [.row(0), .row(1), .field])
        XCTAssertTrue(PromptCardModel(card: question).isHighlighted(0))
        XCTAssertNil(PromptCardModel(card: question).icon)

        // A panel draws its blocks in screen order; a row out of range and a
        // block type this build does not know are left out; its field, left
        // out of the blocks, is still there to type in.
        let panel = PromptCardModel(card: panel)
        XCTAssertEqual(panel.items, [.heading("Models"), .row(0), .row(1), .chooser,
                                     .control("◐ Medium effort", [PromptCardAction(id: "control.0.0", title: "←")]),
                                     .rule, .field])
        XCTAssertEqual(panel.footer(agentName: "Sky"), "Sky · Select model is open in the terminal")
    }

    func testTheNoticeIsTheMacsRefusalElseTheCardsOwn() {
        var card = approval
        card.notice = "Couldn't answer from the chat. Answer it in the terminal."
        XCTAssertEqual(PromptCardModel(card: card).notice, card.notice)
        XCTAssertEqual(PromptCardModel(card: card, refusal: "This changed on the Mac.").notice, "This changed on the Mac.")
        XCTAssertNil(PromptCardModel(card: approval).notice)
    }

    // MARK: What it sends

    func testEachControlSendsTheAnswerTheMacsCardTakes() {
        let approval = PromptCardModel(card: approval)
        XCTAssertEqual(approval.answer(action: "allow"), PromptAnswer(agent: "sky", cardId: "c1", action: "allow"))
        XCTAssertNil(approval.answer(action: "next"), "a button the card does not have")
        XCTAssertEqual(approval.answer(text: "  Run the view tests  "),
                       PromptAnswer(agent: "sky", cardId: "c1", action: "instead", text: "Run the view tests"))
        XCTAssertNil(approval.answer(text: "   "), "an empty message denies nothing")
        XCTAssertNil(approval.answer(row: 0))

        let question = PromptCardModel(card: question)
        XCTAssertEqual(question.answer(row: 1), PromptAnswer(agent: "sky", cardId: "q1", row: 1))
        XCTAssertEqual(question.answer(text: "Unit tests"),
                       PromptAnswer(agent: "sky", cardId: "q1", action: "other", text: "Unit tests"))
        XCTAssertNil(question.answer(tab: 0), "a question's steps only show where it is")
        XCTAssertEqual(question.answer(action: "next"), PromptAnswer(agent: "sky", cardId: "q1", action: "next"))

        XCTAssertEqual(PromptCardModel(card: picker).answer(row: 0), PromptAnswer(agent: "sky", cardId: "p1", row: 0))
        XCTAssertEqual(PromptCardModel(card: picker).answer(text: "y"),
                       PromptAnswer(agent: "sky", cardId: "p1", action: "search", text: "y"))

        let panel = PromptCardModel(card: panel)
        XCTAssertEqual(panel.answer(row: 0), PromptAnswer(agent: "sky", cardId: "m1", row: 0))
        XCTAssertNil(panel.answer(row: 1), "a muted row is not something to pick")
        XCTAssertEqual(panel.answer(tab: 1), PromptAnswer(agent: "sky", cardId: "m1", tab: 1))
        XCTAssertNil(panel.answer(tab: 0), "the tab showing already")
        XCTAssertEqual(panel.answer(option: 2), PromptAnswer(agent: "sky", cardId: "m1", option: 2))
        XCTAssertNil(panel.answer(option: 1))
        XCTAssertEqual(panel.answer(action: "control.0.0"), PromptAnswer(agent: "sky", cardId: "m1", action: "control.0.0"))
        XCTAssertEqual(panel.answer(action: "key.0"), PromptAnswer(agent: "sky", cardId: "m1", action: "key.0"))
        XCTAssertEqual(panel.answer(text: ""), PromptAnswer(agent: "sky", cardId: "m1", action: "type", text: ""),
                       "an empty panel field presses Return in it")
        XCTAssertEqual(panel.fieldSubmitTitle, "Enter")
    }

    func testNothingIsSentWhileAnAnswerIsOnItsWay() {
        let answering = PromptCardModel(card: approval, answering: true)
        XCTAssertTrue(answering.isBusy)
        XCTAssertNil(answering.answer(action: "allow"))
        var sending = approval
        sending.sending = true
        XCTAssertTrue(PromptCardModel(card: sending).isBusy)
        XCTAssertNil(PromptCardModel(card: sending).answer(text: "No"))
        XCTAssertNil(PromptCardModel(card: sending).answer(row: 0))
    }

    func testAnAnswerTypedInTheTerminalIsShownNotRetyped() {
        var typed = question
        typed.field?.text = "Typed on the Mac"
        let model = PromptCardModel(card: typed)
        XCTAssertFalse(model.fieldIsEditable)
        XCTAssertNil(model.answer(text: "Again"))
    }

    // MARK: The view

    /// Each kind renders in the chat at a phone's width.
    func testEachKindRendersInTheChat() throws {
        for card in [approval, question, picker, panel] {
            let view = PromptCardView(model: PromptCardModel(card: card), agentName: "Sky", answer: { _ in true })
                .frame(width: 393)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage, card.kind.rawValue)
            XCTAssertGreaterThan(image.size.height, 60, card.kind.rawValue)
        }
    }

    /// The live session's cards reach the chat for their agent only.
    func testTheSampleSourceShowsTheCardForItsAgent() {
        let source = AgentsSample.cardPanel.promptCardSource
        XCTAssertEqual(source.card("george")?.card.kind, .panel)
        XCTAssertNil(source.card("sky"))
        XCTAssertNil(AgentsSample.ready.promptCardSource.card("george"))
        for sample in [AgentsSample.cardApproval, .cardQuestion, .cardPicker, .cardPanel] {
            XCTAssertNoThrow(try FrameCodec.encode(.promptCard(XCTUnwrap(sample.promptCard))), sample.rawValue)
        }
    }

    // MARK: Slash command menus as sheets

    /// Pickers and panels go up as a sheet; questions and approvals stay in the chat.
    func testMenusAreThePickersAndPanels() {
        XCTAssertTrue(PromptCardModel(card: picker).isMenu)
        XCTAssertTrue(PromptCardModel(card: panel).isMenu)
        XCTAssertFalse(PromptCardModel(card: approval).isMenu)
        XCTAssertFalse(PromptCardModel(card: question).isMenu)
    }

    /// Close sends the key the Mac marks dismiss, else a picker's cancel, else
    /// one named like it; the rest are the sheet's buttons, the main one last.
    func testCloseSendsTheMenusDismissKey() throws {
        var card = AgentsSample.cardPanel.promptCard!
        var model = PromptCardModel(card: card)
        XCTAssertEqual(model.dismissAction?.id, "key.2")
        XCTAssertEqual(model.sheetActions.map(\.id), ["key.0", "key.1"])
        XCTAssertEqual(model.answerDismiss(), PromptAnswer(agent: "george", cardId: "sample", action: "key.2"))
        XCTAssertFalse(model.showsBack)

        XCTAssertEqual(PromptCardModel(card: picker).answerDismiss()?.action, "cancel")
        XCTAssertTrue(PromptCardModel(card: picker).sheetActions.isEmpty)

        // A Mac older than the role: found by its name.
        card.actions = [PromptCardAction(id: "key.0", title: "Save", primary: true),
                        PromptCardAction(id: "key.1", title: "Esc")]
        model = PromptCardModel(card: card)
        XCTAssertEqual(model.dismissAction?.id, "key.1")

        // Close works even while an answer is on its way.
        model.answering = true
        XCTAssertNil(model.answer(action: "key.0"))
        XCTAssertEqual(model.answerDismiss()?.action, "key.1")
        XCTAssertNil(PromptCardModel(card: approval).answerDismiss())
    }

    /// A menu inside another steps back from its header, with its Back row hidden from the list.
    func testANestedMenuGoesBackFromItsHeader() throws {
        let model = PromptCardModel(card: try XCTUnwrap(AgentsSample.cardMCPServer.promptCard))
        XCTAssertTrue(model.showsBack)
        XCTAssertEqual(model.backRow, 3)
        XCTAssertEqual(model.answerBack()?.row, 3)
        XCTAssertFalse(model.sheetItems.contains(.row(3)))
        XCTAssertTrue(model.sheetItems.contains(.row(0)))
        XCTAssertFalse(PromptCardModel(card: try XCTUnwrap(AgentsSample.cardMCP.promptCard)).showsBack)
    }

    /// A question's Skip is the X in its corner, not one of its buttons.
    func testAQuestionsSkipIsItsCornerX() throws {
        let model = PromptCardModel(card: try XCTUnwrap(AgentsSample.cardQuestion.promptCard))
        XCTAssertEqual(model.skipAction?.id, "cancel")
        XCTAssertEqual(model.cardActions.map(\.id), ["chat"])
        XCTAssertEqual(model.answer(action: "cancel")?.action, "cancel")
        XCTAssertNil(PromptCardModel(card: picker).skipAction, "a picker's cancel is its sheet's close")
    }

    /// The tab-style chooser's labels are short (user, 2026-12-20).
    func testChooserLabelsAreShort() {
        XCTAssertEqual(["low", "medium", "high", "xhigh", "max"].map(PromptCardModel.shortOption),
                       ["Low", "Med", "High", "XHigh", "Max"])
        XCTAssertEqual(PromptCardModel.controlLabel("◐ Medium effort (default)"), "Medium effort (default)")
    }

    /// `/status`'s "Key:   value" lines become two columns; prose stays prose.
    func testStatusLinesSplitIntoTwoColumns() {
        XCTAssertEqual(PromptCardModel.keyValue("Version:   2.1.353")?.key, "Version")
        XCTAssertEqual(PromptCardModel.keyValue("Version:   2.1.353")?.value, "2.1.353")
        XCTAssertNil(PromptCardModel.keyValue("Note: this is a sentence"))
        XCTAssertNil(PromptCardModel.keyValue("No colon here"))
    }

    /// Every menu sample renders as a sheet at a phone's width.
    func testEachMenuRendersAsASheet() throws {
        for sample in [AgentsSample.cardPicker, .cardPanel, .cardEffort, .cardMCP, .cardMCPServer, .cardStatus] {
            let model = PromptCardModel(card: try XCTUnwrap(sample.promptCard))
            let view = CommandMenuSheet(model: model, maxHeight: 800, answer: { _ in true }, dismiss: {},
                                        dragHandle: DragGesture())
                .frame(width: 386)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.uiImage, sample.rawValue)
            XCTAssertGreaterThan(image.size.height, 100, sample.rawValue)
            XCTAssertNoThrow(try FrameCodec.encode(.promptCard(XCTUnwrap(sample.promptCard))), sample.rawValue)
        }
    }

    /// `/work-style` on the phone: its own menu sheet, answered here, the
    /// pick saved as the header's switch saves it (user, 2026-12-20).
    func testWorkStyleCommandOpensItsOwnMenu() throws {
        XCTAssertEqual(WorkStyleCommand("/work-style"), .menu)
        XCTAssertEqual(WorkStyleCommand(" /work-style Orchestrated "), .set("orchestrated"))
        XCTAssertEqual(WorkStyleCommand("/work-style quick"), .menu)
        XCTAssertNil(WorkStyleCommand("/work-style direct now please"))
        XCTAssertNil(WorkStyleCommand("/model"))

        var chosen: [String] = []
        var closed = 0
        let menu = WorkStyleCommand.presentation(id: "w1", agent: "sky", agentName: "Sky", current: "direct",
                                                 choose: { chosen.append($0) }, close: { closed += 1 })
        XCTAssertTrue(menu.model.isMenu)
        XCTAssertEqual(menu.model.card.rows.map(\.label), ["Auto", "Direct", "Orchestrated"])
        XCTAssertEqual(menu.model.card.rows.map { $0.current == true }, [false, true, false])
        XCTAssertEqual(menu.model.card.highlighted, 1)
        XCTAssertTrue(menu.model.sheetActions.isEmpty, "Close is the header's X")
        XCTAssertTrue(menu.answer(try XCTUnwrap(menu.model.answer(row: 2))))
        XCTAssertEqual(chosen, ["orchestrated"])
        XCTAssertTrue(menu.answer(try XCTUnwrap(menu.model.answerDismiss())))
        XCTAssertEqual(chosen, ["orchestrated"], "closing picks nothing")
        XCTAssertEqual(closed, 2)
    }
}
