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
}
