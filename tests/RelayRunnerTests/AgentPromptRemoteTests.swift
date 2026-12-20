import Foundation
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-644: the Mac chat's cards on the Relay Remote phone. Showing,
/// updating and collapsing a card publishes and clears its frame; a phone
/// answer goes through the same handler a click on the Mac card uses, so it
/// sends the same keys; an answer for a card that is no longer showing is
/// refused before any key is sent.
final class AgentPromptRemoteTests: XCTestCase {
    private typealias F = AgentPromptFixtures
    private typealias P = AgentPanelFixtures

    private final class FakeTerminal: AgentPromptTerminal {
        var promptStyle: RelayPromptLayout.Style? = .claude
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
        var sent: [Frame] = []
        func send(_ frame: Frame) -> Bool { sent.append(frame); return true }
        func connectIfNeeded() {}
        func close() {}
    }

    /// A chat answering through `terminal`, publishing to `sent`.
    private struct Harness {
        let chat: AgentChatModel
        let publisher: AgentPromptRemotePublisher
        let terminal: FakeTerminal
        let clock: Clock
        let link: Link
        let sent: Box

        final class Box { var frames: [Frame] = [] }

        var cards: [PromptCard] { sent.frames.compactMap { if case .promptCard(let card) = $0 { card } else { nil } } }
        var clears: [PromptCardClear] {
            sent.frames.compactMap { if case .promptCardClear(let clear) = $0 { clear } else { nil } }
        }
        var shown: PromptCard? { publisher.shownCard(for: .puck) }

        func show(_ screen: AgentPromptScreen, inputBox: Bool = false) {
            chat.refresh([AgentChatSessionSnapshot(agent: .puck, turnActive: true,
                                                   signals: .init(phase: .running, promptOnScreen: inputBox),
                                                   promptStyle: .claude, screen: screen)])
        }

        func answer(action: String? = nil, row: Int? = nil, tab: Int? = nil, option: Int? = nil, text: String? = nil,
                    cardId: String? = nil) -> PromptAnswerResult {
            publisher.answer(PromptAnswer(agent: "puck", cardId: cardId ?? shown?.cardId ?? "none", action: action,
                                          row: row, tab: tab, option: option, text: text))
        }
    }

    private func harness(_ screen: AgentPromptScreen) -> Harness {
        let link = Link()
        let chat = AgentChatModel(store: AgentChatStore(directory: nil), link: link)
        let terminal = FakeTerminal(screen)
        let clock = Clock()
        chat.promptTerminal = { _ in terminal }
        chat.makeResponder = { AgentPromptResponder(terminal: $0, fingerprint: $1, action: $2, now: { clock.now },
                                                    schedule: clock.schedule) }
        chat.makePanelDriver = { AgentPanelDriver(terminal: $0, action: $1, now: { clock.now }, schedule: clock.schedule) }
        chat.schedule = clock.schedule
        let publisher = AgentPromptRemotePublisher()
        var ids = 0
        publisher.makeID = { ids += 1; return "card-\(ids)" }
        let box = Harness.Box()
        publisher.broadcast = { box.frames.append($0) }
        publisher.chat = chat
        chat.onPromptCardChange = { publisher.update($1, for: $0) }
        let harness = Harness(chat: chat, publisher: publisher, terminal: terminal, clock: clock, link: link, sent: box)
        harness.show(screen)
        harness.show(screen)
        return harness
    }

    // MARK: Publishing

    func testShowingUpdatingAndCollapsingACardPublishesAndClearsIt() throws {
        let h = harness(F.claudeQuestion)
        let card = try XCTUnwrap(h.cards.last)
        XCTAssertEqual(h.cards.count, 1, "one frame when the card shows")
        XCTAssertEqual(card.agent, "puck")
        XCTAssertEqual(card.cardId, "card-1")
        XCTAssertEqual(card.kind, .question)
        XCTAssertEqual(card.title, "Tests")
        XCTAssertEqual(card.message, "Which suite should I run first?")
        XCTAssertEqual(card.rows.map(\.label), ["Chat model", "Chat view", "Terminal"])
        XCTAssertEqual(card.rows.first?.note, "AgentChatModelTests, the fastest")
        XCTAssertEqual(card.highlighted, 0)
        XCTAssertEqual(card.field?.action, "other")
        XCTAssertEqual(h.publisher.currentLines.count, 1, "a phone that connects now is offered it")
        XCTAssertNoThrow(try FrameCodec.decode(h.publisher.currentLines[0]))

        // The highlight moves in the terminal: the card updates, and every
        // answer still means the same, so its id stays.
        h.show(F.claudeQuestionSecond)
        XCTAssertEqual(h.cards.count, 2)
        XCTAssertEqual(h.cards.last?.highlighted, 1)
        XCTAssertEqual(h.cards.last?.cardId, "card-1")
        // Nothing changed: nothing is sent.
        h.show(F.claudeQuestionSecond)
        XCTAssertEqual(h.cards.count, 2)

        // Answered in the terminal: the card collapses in the chat and clears on the phone.
        h.show(F.claudeQuestionAnswered, inputBox: true)
        XCTAssertNil(h.chat.promptCards[.puck])
        XCTAssertEqual(h.clears, [PromptCardClear(agent: "puck", cardId: "card-1")])
        XCTAssertTrue(h.publisher.currentLines.isEmpty)

        // The next prompt is a new card with a new id.
        h.show(F.claudeBash)
        h.show(F.claudeBash)
        XCTAssertEqual(h.cards.last?.kind, .permission)
        XCTAssertEqual(h.cards.last?.cardId, "card-2")
        XCTAssertEqual(h.cards.last?.title, "Puck wants to run a command")
        XCTAssertEqual(h.cards.last?.subject, "swift test --filter AgentChatModelTests")
        XCTAssertEqual(h.cards.last?.actions.map(\.id), ["allow", "allow_session", "deny"])
    }

    // MARK: Answers drive the Mac card's own handlers

    func testAnApprovalFromThePhoneSendsTheKeysAMacClickSends() throws {
        let mac = harness(F.claudeBash)
        mac.terminal.after = [F.claudeBashDenied]
        mac.chat.answerPrompt(.allowForSession, for: .puck)
        mac.clock.drain()

        let phone = harness(F.claudeBash)
        phone.terminal.after = [F.claudeBashDenied]
        let result = phone.answer(action: "allow_session")
        XCTAssertTrue(result.accepted)
        XCTAssertEqual(phone.cards.last?.sending, true, "the phone sees the card sending")
        phone.clock.drain()
        XCTAssertEqual(phone.terminal.sent, [Array("2".utf8)])
        XCTAssertEqual(phone.terminal.sent, mac.terminal.sent)
        XCTAssertEqual(phone.chat.messages(.puck).last?.text, mac.chat.messages(.puck).last?.text)
        XCTAssertEqual(phone.clears.map(\.cardId), ["card-1"], "answered on the phone, the card goes from both")

        // Deny with what to do instead: the denial, then the message, as the Mac's text box sends it.
        let instead = harness(F.claudeBash)
        instead.terminal.after = [F.claudeBashDenied]
        XCTAssertTrue(instead.answer(action: "instead", text: "Run the view tests instead").accepted)
        instead.clock.drain()
        XCTAssertEqual(instead.terminal.sent, [Array("4".utf8)])
        guard case .utterance(let utterance) = try XCTUnwrap(instead.link.sent.last) else {
            return XCTFail("No message sent")
        }
        XCTAssertEqual(utterance.text, "Run the view tests instead")
    }

    func testAQuestionAnsweredWithTextOrARowSendsTheProvidersKeys() {
        let h = harness(F.claudeQuestion)
        h.terminal.after = [F.claudeQuestionSecond, F.claudeQuestionThird, F.claudeQuestionOther,
                            F.claudeQuestionOther, F.claudeQuestionAnswered]
        XCTAssertTrue(h.answer(action: "other", text: "Unit tests").accepted)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent, [AgentPromptPlan.down, AgentPromptPlan.down, AgentPromptPlan.down,
                                         Array("Unit tests".utf8), AgentPromptPlan.enter])
        XCTAssertEqual(h.chat.messages(.puck).last?.text, "Answered · Unit tests")
        XCTAssertEqual(h.clears.count, 1)

        let row = harness(F.claudeQuestion)
        row.terminal.after = [F.claudeQuestionAnswered]
        XCTAssertTrue(row.answer(row: 1).accepted)
        row.clock.drain()
        XCTAssertEqual(row.terminal.sent, [Array("2".utf8)])
    }

    func testAModelPickFromThePhoneDrivesThePanel() throws {
        let h = harness(P.model)
        let card = try XCTUnwrap(h.shown)
        XCTAssertEqual(card.kind, .panel)
        XCTAssertEqual(card.title, "Select model")
        XCTAssertEqual(card.rows.map(\.label),
                       ["Default (recommended)", "Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5", "More models"])
        XCTAssertEqual(card.highlighted, 2)
        XCTAssertEqual(card.actions.map(\.title), ["Use this session only", "Save", "Cancel"])
        XCTAssertEqual(card.actions.map(\.role), [nil, nil, "dismiss"], "the phone puts Cancel on its sheet's close")
        XCTAssertEqual(card.blocks?.first { $0.type == "control" }?.actions?.map(\.id), ["control.0.0", "control.0.1"])

        // Picking the highlighted model presses Enter, as a click on its row does.
        XCTAssertTrue(h.answer(row: 2).accepted)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent, [AgentPromptPlan.enter])
        XCTAssertEqual(h.chat.promptCards[.puck]?.panelChoice, "Fable 5.2")

        // The effort control's arrow sends its key.
        let effort = harness(P.model)
        XCTAssertTrue(effort.answer(action: "control.0.1").accepted)
        effort.clock.drain()
        XCTAssertEqual(effort.terminal.sent, [AgentPromptPlan.right])
    }

    func testALivePanelActionFromThePhoneDrivesThePanel() throws {
        let h = harness(P.mcp)
        h.terminal.after = [P.mcpSecond, P.mcpServer]
        XCTAssertTrue(h.answer(row: 1).accepted)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent, [AgentPromptPlan.down, AgentPromptPlan.enter])
        XCTAssertEqual(h.shown?.title, "relay-actions", "the phone's card follows the panel's next screen")
        XCTAssertNotEqual(h.shown?.cardId, "card-1", "a new screen is a new card")

        // Its footer's Back, by the button's id.
        let back = try XCTUnwrap(h.shown?.actions.first { $0.title == "Back" })
        XCTAssertEqual(back.role, "dismiss", "the phone puts Back in its sheet's header")
        h.terminal.after = [P.mcpBack]
        XCTAssertTrue(h.answer(action: back.id).accepted)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent.last, Array("n".utf8))
        XCTAssertEqual(h.shown?.title, "MCP servers")

        // A tab and the effort slider, by index.
        let tabs = harness(P.permissionsList)
        tabs.terminal.after = [P.permissionsAsk]
        XCTAssertTrue(tabs.answer(tab: 2).accepted)
        tabs.clock.drain()
        XCTAssertEqual(tabs.terminal.sent, [AgentPromptPlan.right])
        let slider = harness(P.effort)
        slider.terminal.after = [P.effortHigh]
        XCTAssertTrue(slider.answer(option: 2).accepted)
        slider.clock.drain()
        XCTAssertEqual(slider.terminal.sent, [AgentPromptPlan.right])
    }

    // MARK: Refusals

    func testAnAnswerForACardNoLongerShowingIsRefused() {
        let h = harness(F.claudeBash)
        let old = h.shown?.cardId
        let stale = h.answer(action: "allow", cardId: "card-0")
        XCTAssertFalse(stale.accepted)
        XCTAssertEqual(stale.reason, AgentPromptRemotePublisher.staleReason)
        XCTAssertTrue(h.terminal.sent.isEmpty)

        // Another prompt took the card's place: an answer for the old one is refused.
        h.show(F.claudeEdit)
        h.show(F.claudeEdit)
        XCTAssertNotEqual(h.shown?.cardId, old)
        XCTAssertFalse(h.answer(action: "allow", cardId: old).accepted)
        XCTAssertTrue(h.terminal.sent.isEmpty)

        // Gone altogether.
        h.show(F.claudeBashDenied, inputBox: true)
        XCTAssertFalse(h.answer(action: "allow", cardId: old).accepted)

        // While an answer is on its way, a second waits.
        let busy = harness(F.claudeBash)
        XCTAssertTrue(busy.answer(action: "deny").accepted)
        let second = busy.answer(action: "allow")
        XCTAssertFalse(second.accepted)
        XCTAssertEqual(second.reason, AgentPromptRemotePublisher.busyReason)

        // An answer the card does not offer.
        let unknown = harness(F.claudeBash)
        XCTAssertFalse(unknown.answer(action: "next").accepted)
        XCTAssertFalse(unknown.answer(row: 9).accepted)
        XCTAssertTrue(unknown.terminal.sent.isEmpty)
    }

    // MARK: The session-control socket

    func testPhonesAreShownCardsAndTheirAnswersAreTakenOnTheControlSocket() async throws {
        let directory = URL(fileURLWithPath: "/tmp/rrp-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let h = harness(F.claudeBash)
        let control = RelaySessionControl(host: RelaySessionControlHost(
            projects: { [] }, snapshot: { .init() }, start: { _, _ in false }, stop: {}, message: { nil }))
        let path = directory.appendingPathComponent("c.sock").path
        let server = RelaySessionControlServer(control: control, promptCards: h.publisher, path: path,
                                               bridgePath: directory.appendingPathComponent("b.sock").path,
                                               tickInterval: 0.05)
        try server.start()
        defer { server.stop() }

        // A phone that connects is shown the card already waiting.
        let phone = try PromptPhone(path: path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        guard case .promptCard(let card) = try await phone.next({ if case .promptCard = $0 { true } else { false } })
        else { return XCTFail("expected the waiting card") }
        XCTAssertEqual(card.kind, .permission)

        // A stale answer is refused and nothing is sent.
        phone.send(.promptAnswer(PromptAnswer(agent: "puck", cardId: "old", action: "allow")))
        guard case .promptAnswerResult(let refused) = try await phone.next({
            if case .promptAnswerResult = $0 { true } else { false }
        }) else { return XCTFail("expected a result") }
        XCTAssertFalse(refused.accepted)
        XCTAssertTrue(h.terminal.sent.isEmpty)

        // Answered on the Mac: the phone's card is cleared.
        h.terminal.after = [F.claudeBashDenied]
        h.chat.answerPrompt(.allow, for: .puck)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent, [Array("1".utf8)])
        guard case .promptCardClear(let clear) = try await phone.next({
            if case .promptCardClear = $0 { true } else { false }
        }) else { return XCTFail("expected the card to clear") }
        XCTAssertEqual(clear.cardId, card.cardId)

        // A new card reaches the connected phone, and its answer is taken.
        h.terminal.screen = F.claudeEdit
        h.show(F.claudeEdit)
        h.show(F.claudeEdit)
        guard case .promptCard(let edit) = try await phone.next({
            if case .promptCard(let next) = $0 { next.permission == "edit" } else { false }
        }) else { return XCTFail("expected the new card") }
        phone.send(.promptAnswer(PromptAnswer(agent: "puck", cardId: edit.cardId, action: "deny")))
        guard case .promptAnswerResult(let taken) = try await phone.next({
            if case .promptAnswerResult = $0 { true } else { false }
        }) else { return XCTFail("expected a result") }
        XCTAssertTrue(taken.accepted)
        h.clock.drain()
        XCTAssertEqual(h.terminal.sent.last, Array("3".utf8))
    }
}

/// The helper's side of a phone's session-control connection.
private final class PromptPhone {
    private let fd: Int32
    private var buffer = Data()

    init(path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in path.utf8.enumerated() { raw[i] = b }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { throw POSIXError(.ECONNREFUSED) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    deinit { close(fd) }

    func send(raw line: String) {
        let data = Data((line + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    }

    func send(_ frame: Frame) {
        let data = try! FrameCodec.encode(frame)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    }

    /// The next frame `matching`, polling so the main thread keeps serving the server.
    @MainActor
    func next(timeout: Double = 5, _ matching: (Frame) -> Bool) async throws -> Frame {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                let frame = try FrameCodec.decode(line)
                if matching(frame) { return frame }
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]); continue }
            if n == 0 { throw POSIXError(.ECONNRESET) }
            guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}
