import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-644: the session keeps the Mac chat's card per agent, sends the
/// phone's answer for the card showing, and drops the card when the Mac
/// clears it, refuses an answer, or the channel ends.
@MainActor
final class PromptCardSessionTests: XCTestCase {
    private func card(_ id: String, agent: String = "sky", version: Int = PromptCard.currentVersion) -> PromptCard {
        PromptCard(agent: agent, cardId: id, cardVersion: version, kind: .permission, title: "Sky wants to run a command",
                   subject: "swift test", permission: "command",
                   actions: [PromptCardAction(id: "allow", title: "Allow", primary: true),
                             PromptCardAction(id: "deny", title: "Deny")])
    }

    func testCardsAreKeptAnsweredAndCleared() async throws {
        let transport = FakeTransport(mac: FakeMac())
        let session = Fixtures.session(transport: transport, clock: TestClock())
        session.start()
        await eventually { session.state == .connected }
        let connection = try XCTUnwrap(transport.lastConnection)
        func answers() -> [PromptAnswer] {
            connection.sentFrames.compactMap { if case .promptAnswer(let answer) = $0 { answer } else { nil } }
        }

        connection.deliver(.promptCard(card("c1")))
        await eventually { session.promptCards["sky"]?.cardId == "c1" }
        XCTAssertNil(session.promptCards["puck"])

        // An answer for a card that is not showing never leaves the phone.
        XCTAssertFalse(session.answerPrompt(PromptAnswer(agent: "sky", cardId: "c0", action: "allow")))
        XCTAssertTrue(session.answerPrompt(PromptAnswer(agent: "sky", cardId: "c1", action: "allow")))
        XCTAssertEqual(session.promptAnswering["sky"], "c1")
        XCTAssertFalse(session.answerPrompt(PromptAnswer(agent: "sky", cardId: "c1", action: "deny")),
                       "one answer at a time")
        await eventually { answers() == [PromptAnswer(agent: "sky", cardId: "c1", action: "allow")] }

        // The Mac took it: the card stays until the Mac clears it.
        connection.deliver(.promptAnswerResult(PromptAnswerResult(agent: "sky", cardId: "c1", accepted: true)))
        await eventually { session.promptAnswering["sky"] == nil }
        XCTAssertNotNil(session.promptCards["sky"])
        // A clear for another card leaves this one; its own clear takes it.
        connection.deliver(.promptCardClear(PromptCardClear(agent: "sky", cardId: "c0")))
        connection.deliver(.promptCardClear(PromptCardClear(agent: "sky", cardId: "c1")))
        await eventually { session.promptCards["sky"] == nil }

        // A refused answer says why on the card.
        connection.deliver(.promptCard(card("c2")))
        await eventually { session.promptCards["sky"]?.cardId == "c2" }
        XCTAssertTrue(session.answerPrompt(PromptAnswer(agent: "sky", cardId: "c2", action: "deny")))
        connection.deliver(.promptAnswerResult(PromptAnswerResult(agent: "sky", cardId: "c2", accepted: false,
                                                                  reason: "This changed on the Mac, so nothing was sent.")))
        await eventually { session.promptRefusals["sky"] != nil }
        XCTAssertNil(session.promptAnswering["sky"])
        XCTAssertEqual(session.promptRefusals["sky"], "This changed on the Mac, so nothing was sent.")

        // A card in a layout this build does not know stays on the Mac.
        connection.deliver(.promptCard(card("c3", agent: "puck", version: PromptCard.currentVersion + 1)))
        connection.deliver(.promptCard(card("c4", agent: "george")))
        await eventually { session.promptCards["george"] != nil }
        XCTAssertNil(session.promptCards["puck"])

        // The channel ending takes the cards with it.
        session.stop()
        XCTAssertTrue(session.promptCards.isEmpty)
        XCTAssertTrue(session.promptRefusals.isEmpty)
    }

    /// A phone built before RR-644 does not know the frames: it logs each
    /// line and carries on, so an older phone ignores the cards.
    func testAnOlderCodecIgnoresTheCardFrames() async throws {
        let transport = FakeTransport(mac: FakeMac())
        let session = Fixtures.session(transport: transport, clock: TestClock())
        session.start()
        await eventually { session.state == .connected }
        let connection = try XCTUnwrap(transport.lastConnection)
        connection.deliver(line: #"{"agent":"sky","card_id":"c1","type":"prompt_card_from_the_future"}"#)
        connection.deliver(.promptCard(card("c1")))
        await eventually { session.promptCards["sky"] != nil }
        XCTAssertEqual(session.state, .connected)
        session.stop()
    }
}
