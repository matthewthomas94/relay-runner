import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-556: the Workspace chat's data: session events mapped to rows, the
/// store, and sending through the bridge link.
final class AgentChatModelTests: XCTestCase {
    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        var sent: [Frame] = []
        var reachable = true
        var connects = 0

        func send(_ frame: Frame) -> Bool {
            guard reachable else { return false }
            sent.append(frame)
            return true
        }

        func connectIfNeeded() { connects += 1 }
        func close() {}
    }

    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agent-chat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "agent-chat-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private func model(_ link: FakeLink = FakeLink()) -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: directory.appendingPathComponent("chats")),
                                   link: link)
        model.now = { Date(timeIntervalSince1970: 2_000) }
        return model
    }

    private let date = Date(timeIntervalSince1970: 1_000)

    // MARK: Journal lines

    func testJournalLinesMapEachSourceOfAUserTurn() throws {
        func event(_ json: String) -> AgentChatEvent? { AgentChatEvent.journalLine(Data(json.utf8)) }

        XCTAssertEqual(
            event(#"{"at":1000,"kind":"user","origin":"relay","relay_command_seq":7,"text":"ship it"}"#),
            .userTurn(text: "ship it", source: .voice, commandSeq: 7, date: date))
        XCTAssertEqual(
            event(#"{"at":1000,"device_id":"PHONE-1","input_source":"remote","kind":"user","origin":"relay","relay_command_seq":8,"text":"from the phone"}"#),
            .userTurn(text: "from the phone", source: .phone, commandSeq: 8, date: date))
        XCTAssertEqual(
            event(#"{"at":1000,"device_id":"mac-workspace-chat","input_source":"remote","kind":"user","origin":"relay","relay_command_seq":9,"text":"from the chat"}"#),
            .userTurn(text: "from the chat", source: .chat, commandSeq: 9, date: date))
        XCTAssertEqual(
            event(#"{"at":1000,"kind":"user","origin":"manual","text":"typed in the terminal"}"#),
            .userTurn(text: "typed in the terminal", source: .terminal, commandSeq: nil, date: date))
        XCTAssertEqual(event(##"{"at":1000,"kind":"final","text":"# Done\n\nAll of it."}"##),
                       .finalMessage(text: "# Done\n\nAll of it.", date: date))
        XCTAssertNil(event(#"{"at":1000,"kind":"user","origin":"manual","text":"  "}"#))
        XCTAssertNil(event(#"{"at":1000,"kind":"user","origin":"manual","text":"<task-notification>\n<task-id>b5kovb11q</task-id>\n</task-notification>"}"#))
        XCTAssertNil(event(#"{"kind":"other"}"#))
        XCTAssertNil(event("not json"))
    }

    func testJournalReaderReturnsOnlyCompleteNewLines() throws {
        let path = directory.appendingPathComponent("relay_chat_events.jsonl").path
        var reader = AgentChatJournalReader()
        XCTAssertEqual(reader.read(path), [], "A journal that does not exist yet has no lines")

        FileManager.default.createFile(atPath: path, contents: Data("{\"a\":1}\n{\"b\":".utf8))
        XCTAssertEqual(reader.read(path).map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":1}"])
        XCTAssertEqual(reader.read(path), [], "The half-written line waits")

        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("2}\n{\"c\":3}\n".utf8))
        try handle.close()
        XCTAssertEqual(reader.read(path).map { String(decoding: $0, as: UTF8.self) }, ["{\"b\":2}", "{\"c\":3}"])

        // A replaced, shorter file and another session's file both start over.
        try Data("{\"d\":4}\n".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(reader.read(path).map { String(decoding: $0, as: UTF8.self) }, ["{\"d\":4}"])
        XCTAssertEqual(reader.read(nil), [])
        XCTAssertEqual(reader.read(path).count, 1)
    }

    // MARK: Work style

    /// `/work-style` is the app's own menu: it never reaches the provider,
    /// and a pick saves the agent's Settings style (user, 2026-12-20).
    func testWorkStyleOpensTheAppsMenuAndSavesThePick() {
        XCTAssertEqual(AgentChatWorkStyleCommand("/work-style"), .menu)
        XCTAssertEqual(AgentChatWorkStyleCommand("  /work-style  "), .menu)
        XCTAssertEqual(AgentChatWorkStyleCommand("/work-style Direct"), .set(.direct))
        XCTAssertEqual(AgentChatWorkStyleCommand("/work-style fast"), .menu)
        XCTAssertNil(AgentChatWorkStyleCommand("/work-style direct please now"))
        XCTAssertNil(AgentChatWorkStyleCommand("/model"))
        XCTAssertNil(AgentChatWorkStyleCommand("change my /work-style"))

        let link = FakeLink()
        let model = model(link)
        var style = ProjectWorkStyle.direct
        var saved: [(ProjectWorkStyle, SessionAgent)] = []
        model.currentWorkStyle = { _ in style }
        model.changeWorkStyle = { next, agent in saved.append((next, agent)); style = next }

        model.drafts[.sky] = "/work-style"
        XCTAssertTrue(model.send(to: .sky))
        XCTAssertTrue(link.sent.isEmpty, "the provider never sees it")
        XCTAssertEqual(model.drafts[.sky], "")
        let menu = try? XCTUnwrap(model.workStyleMenus[.sky])
        XCTAssertEqual(menu?.options.map(\.label), ["Auto", "Direct", "Orchestrated"])
        XCTAssertEqual(menu?.options.map(\.current), [false, true, false])
        XCTAssertEqual(menu?.highlighted, 2)
        XCTAssertNil(model.workStyleMenus[.puck], "each agent has its own")

        model.moveWorkStyleHighlight(by: 1, for: .sky)
        XCTAssertEqual(model.workStyleMenus[.sky]?.highlighted, 3)
        model.moveWorkStyleHighlight(by: 1, for: .sky)
        XCTAssertEqual(model.workStyleMenus[.sky]?.highlighted, 1, "wraps around")
        model.chooseWorkStyle(3, for: .sky)
        XCTAssertNil(model.workStyleMenus[.sky])
        XCTAssertEqual(saved.map(\.0), [.orchestrated])
        XCTAssertEqual(saved.map(\.1), [.sky])
        XCTAssertEqual(model.messages(.sky).last?.text, "Work style · Orchestrated")

        // With a style, it is set straight away; any other message closes the menu.
        model.drafts[.sky] = "/work-style auto"
        XCTAssertTrue(model.send(to: .sky))
        XCTAssertEqual(saved.last?.0, .auto)
        XCTAssertNil(model.workStyleMenus[.sky])
        model.openWorkStyleMenu(for: .sky)
        model.drafts[.sky] = "carry on"
        XCTAssertTrue(model.send(to: .sky))
        XCTAssertNil(model.workStyleMenus[.sky])
        XCTAssertEqual(link.sent.count, 1)
    }

    // MARK: Rows

    func testTheFullFinalMessageIsPreferredOverTheSpokenText() {
        // The usual order: the hook's full message, then Relay's spoken version.
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "status?", source: .voice, commandSeq: 4, date: date))
        chat.apply(.finalMessage(text: "## Status\n\n- all **green**", date: date))
        XCTAssertFalse(chat.apply(.spoken(text: "Everything is green.", commandSeq: 4, date: date)))
        XCTAssertEqual(chat.messages.map(\.role), [.user, .agent])
        XCTAssertEqual(chat.messages[1].text, "## Status\n\n- all **green**")
        XCTAssertEqual(chat.messages[1].isFullMessage, true)
        XCTAssertEqual(chat.messages[1].commandSeq, 4)

        // The other order: the spoken text shows until the full message replaces it.
        var late = AgentChatTranscript()
        late.apply(.userTurn(text: "status?", source: .voice, commandSeq: 4, date: date))
        late.apply(.spoken(text: "Everything is green.", commandSeq: 4, date: date))
        XCTAssertEqual(late.messages[1].text, "Everything is green.")
        XCTAssertEqual(late.messages[1].isFullMessage, false)
        late.apply(.finalMessage(text: "## Status\n\n- all **green**", date: date))
        XCTAssertEqual(late.messages.count, 2)
        XCTAssertEqual(late.messages[1].text, "## Status\n\n- all **green**")
        XCTAssertEqual(late.messages[1].isFullMessage, true)
    }

    func testOnlyTheSpokenTextShowsWhenNoFullMessageCame() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "hello", source: .phone, commandSeq: 2, date: date))
        chat.apply(.finalMessage(text: "", date: date)) // a turn that ended without a final message
        chat.apply(.spoken(text: "Hello from the reply helper.", commandSeq: 2, date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["hello", "Hello from the reply helper."])
        XCTAssertFalse(chat.apply(.spoken(text: "Hello from the reply helper.", commandSeq: 2, date: date)),
                       "A replay speaks a reply that is already shown")
    }

    func testTurnsFromEverySourceAndDuplicates() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "one", source: .voice, commandSeq: 1, date: date))
        XCTAssertFalse(chat.apply(.userTurn(text: "one", source: .voice, commandSeq: 1, date: date)),
                       "The same command is one row")
        chat.apply(.finalMessage(text: "First.", date: date))
        XCTAssertFalse(chat.apply(.finalMessage(text: "First.", date: date)), "A second Stop repeats the message")
        chat.apply(.userTurn(text: "typed", source: .terminal, commandSeq: nil, date: date))
        chat.apply(.finalMessage(text: "Second.", date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["one", "First.", "typed", "Second."])
        XCTAssertEqual(chat.messages.map(\.source), [.voice, nil, .terminal, nil])
        XCTAssertEqual(chat.messages[3].commandSeq, nil)
    }

    // MARK: RR-638: a voice turn is one reply

    private func handoff(_ text: String, seq: Int) -> AgentChatEvent {
        AgentChatEvent.speech(Speech(seq: 1, kind: .handoff, source: .messenger, text: text, relayCommandSeq: seq),
                              date: date)!
    }

    /// The messenger's answer stays in the bubble, above the agent's reply.
    func testAcknowledgementThenFinalIsOneBubbleWithBoth() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "fix it", source: .voice, commandSeq: 4, date: date))
        chat.apply(handoff("On it.", seq: 4))
        XCTAssertEqual(chat.messages.map(\.text), ["fix it", "On it."])
        // A tool call lands between the turn and its reply.
        chat.apply(.toolStarted(AgentChatToolStep(id: "t1", tool: "Read", verb: "Read", target: "a.swift"), date: date))
        chat.apply(.finalMessage(text: "Fixed.", date: date))
        let agentRows = chat.messages.filter { $0.role == .agent }
        XCTAssertEqual(agentRows.map(\.text), ["Fixed."])
        XCTAssertEqual(agentRows[0].acknowledgement, "On it.")
        XCTAssertNil(agentRows[0].isAcknowledgement)
        XCTAssertEqual(agentRows[0].commandSeq, 4)
    }

    func testACorrectingFinalKeepsTheAcknowledgementAsAMutedLine() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "where", source: .voice, commandSeq: 4, date: date))
        chat.apply(handoff("Checking the History tab.", seq: 4))
        chat.apply(.finalMessage(text: "It was the Notes tab.", date: date, correcting: true))
        let reply = chat.messages.last!
        XCTAssertEqual(chat.messages.count, 2)
        XCTAssertEqual(reply.text, "It was the Notes tab.")
        XCTAssertEqual(reply.acknowledgement, "Checking the History tab.")
    }

    func testASpokenFinalReplacesTheAcknowledgementToo() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "go", source: .voice, commandSeq: 4, date: date))
        chat.apply(handoff("On it.", seq: 4))
        chat.apply(.spoken(text: "All done.", commandSeq: 4, date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["go", "All done."])
        chat.apply(.finalMessage(text: "All done, in full.", date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["go", "All done, in full."])
        XCTAssertEqual(chat.messages.last?.acknowledgement, "On it.")
    }

    func testAnAcknowledgementAfterItsReplyJoinsTheReply() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "go", source: .voice, commandSeq: 4, date: date))
        chat.apply(.spoken(text: "Done.", commandSeq: 4, date: date))
        XCTAssertTrue(chat.apply(handoff("On it.", seq: 4)))
        XCTAssertEqual(chat.messages.map(\.text), ["go", "Done."])
        XCTAssertEqual(chat.messages.last?.acknowledgement, "On it.")
        XCTAssertFalse(chat.apply(handoff("On it.", seq: 4)), "A replay changes nothing")
    }

    func testAnAcknowledgementAloneStaysAndASpokenFirstOneGoesBelowItsTurn() {
        var chat = AgentChatTranscript()
        chat.apply(handoff("Looking at it.", seq: 5))
        chat.apply(.userTurn(text: "look", source: .voice, commandSeq: 5, date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["look", "Looking at it."])
        XCTAssertFalse(chat.apply(handoff("Looking at it.", seq: 5)), "A replay is not a second bubble")
        XCTAssertEqual(chat.messages.count, 2)
    }

    func testRepliesForDifferentCommandsNeverMerge() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "one", source: .voice, commandSeq: 1, date: date))
        chat.apply(handoff("First ack.", seq: 1))
        chat.apply(.finalMessage(text: "First done.", date: date))
        chat.apply(.userTurn(text: "two", source: .voice, commandSeq: 2, date: date))
        chat.apply(handoff("Second ack.", seq: 2))
        XCTAssertEqual(chat.messages.map(\.text), ["one", "First done.", "two", "Second ack."])
        chat.apply(.finalMessage(text: "Second done.", date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["one", "First done.", "two", "Second done."])
    }

    func testTheJournalMarksACorrectingFinal() throws {
        let line = try JSONSerialization.data(withJSONObject: ["kind": "final", "text": "Nope.",
                                                               "corrects_acknowledgement": true])
        guard case .finalMessage(let text, _, let correcting)? = AgentChatEvent.journalLine(line) else {
            return XCTFail("a final")
        }
        XCTAssertEqual(text, "Nope.")
        XCTAssertTrue(correcting)
    }

    func testAQuestionIsNeverReplacedByTheFinalMessage() {
        var chat = AgentChatTranscript()
        chat.apply(.userTurn(text: "deploy", source: .voice, commandSeq: 3, date: date))
        chat.apply(.question(text: "Which environment?", date: date))
        chat.apply(.finalMessage(text: "Waiting on your answer.", date: date))
        XCTAssertEqual(chat.messages.map(\.text), ["deploy", "Which environment?", "Waiting on your answer."])
    }

    func testStatusRowsAndTraces() {
        var chat = AgentChatTranscript()
        let created = AgentChatTrace(kind: "ticket-created", message: "Created RR-600")
        let progress = AgentChatTrace(kind: "reasoning-summary", message: "Reading the terminal surface")
        let dispatched = AgentChatTrace(kind: "dispatch-started", message: "Dispatched RR-600")
        for trace in [progress, progress, created, dispatched] {
            if let event = trace.event(date: date) { chat.apply(event) }
        }
        XCTAssertEqual(chat.messages.map(\.text),
                       ["Reading the terminal surface", "Created RR-600", "Dispatched RR-600"])
        XCTAssertEqual(chat.messages.map(\.status), [.progress, .ticket, .worker])
        XCTAssertTrue(chat.messages.allSatisfy { $0.role == .status })
        XCTAssertNil(AgentChatTrace(kind: "clarification-request", message: "Which one?").event(date: date),
                     "A clarification arrives as the spoken question")
    }

    func testTraceReadsThePublicFieldsOfAStateDatagram() {
        let json: [String: Any] = [
            "source": "orchestrator", "state": "working", "text": "Worker finished",
            "trace_event": [
                "kind": "run-succeeded", "message": "Worker finished",
                "lifecycle_detail": "RR-600 finished: the tab strip has a GUI | TUI tab",
                "command": ["relay_command_seq": 12, "relay_command_id": "1-2-12"],
            ],
        ]
        XCTAssertEqual(AgentChatTrace(json),
                       AgentChatTrace(kind: "run-succeeded",
                                      message: "RR-600 finished: the tab strip has a GUI | TUI tab", commandSeq: 12))
        XCTAssertNil(AgentChatTrace(["source": "bridge", "state": "working", "text": "no trace event"]))
    }

    func testSpeechFramesKeepRepliesAndQuestionsOnly() {
        func speech(_ kind: SpeechKind) -> Speech {
            Speech(seq: 1, kind: kind, source: .orchestrator, text: " said ", relayCommandSeq: 5, agent: "puck")
        }
        XCTAssertEqual(AgentChatEvent.speech(speech(.final), date: date),
                       .spoken(text: "said", commandSeq: 5, date: date))
        XCTAssertEqual(AgentChatEvent.speech(speech(.fallback), date: date),
                       .spoken(text: "said", commandSeq: 5, date: date))
        XCTAssertEqual(AgentChatEvent.speech(speech(.clarification), date: date), .question(text: "said", date: date))
        XCTAssertEqual(AgentChatEvent.speech(speech(.handoff), date: date),
                       .acknowledgement(text: "said", commandSeq: 5, date: date))
        for kind in [SpeechKind.progress, .control] {
            XCTAssertNil(AgentChatEvent.speech(speech(kind), date: date), "\(kind)")
        }
    }

    // MARK: Store

    func testHistorySurvivesARelaunchWithTheNewest200PerAgent() {
        let link = FakeLink()
        let first = model(link)
        for index in 0..<230 {
            first.apply(.userTurn(text: "message \(index)", source: .voice, commandSeq: index, date: date), to: .george)
        }
        first.apply(.finalMessage(text: "For Puck only.", date: date), to: .puck)

        let relaunched = model(link)
        XCTAssertEqual(AgentChatStore.limit, 200)
        XCTAssertEqual(relaunched.messages(.george).count, 200)
        XCTAssertEqual(relaunched.messages(.george).first?.text, "message 30")
        XCTAssertEqual(relaunched.messages(.george).last?.text, "message 229")
        XCTAssertEqual(relaunched.messages(.puck).map(\.text), ["For Puck only."])
        XCTAssertEqual(relaunched.messages(.puck).first?.isFullMessage, true)
        XCTAssertEqual(relaunched.messages(.sky), [])
    }

    // MARK: Sending

    func testSendingGoesThroughTheBridgeAsAnUtteranceForThatAgent() throws {
        let link = FakeLink()
        let model = model(link)
        model.drafts[.george] = "  move RR-120 to ready\nthen dispatch it  "
        XCTAssertTrue(model.send(to: .george))

        guard case .utterance(let utterance) = try XCTUnwrap(link.sent.first) else { return XCTFail("not an utterance") }
        XCTAssertEqual(utterance.agent, "george")
        XCTAssertEqual(utterance.text, "move RR-120 to ready\nthen dispatch it")
        XCTAssertNotNil(UUID(uuidString: utterance.clientId))
        XCTAssertEqual(model.drafts[.george], "")
        XCTAssertEqual(model.messages(.george).map(\.text), ["move RR-120 to ready\nthen dispatch it"])
        XCTAssertEqual(model.messages(.george).first?.source, .chat)
        XCTAssertTrue(model.isWorking(.george), "A sent message shows as working until its provider takes it")
        XCTAssertEqual(model.messages(.puck), [], "Another agent's chat is untouched")

        // The bridge's receipt binds the row to its Relay command, so the
        // journal's copy of the same turn is not a second row.
        link.onFrame?(.accepted(Accepted(clientId: utterance.clientId, relayCommandSeq: 41,
                                         relayCommandId: "1-2-41", agent: "george")))
        XCTAssertEqual(model.messages(.george).first?.commandSeq, 41)
        model.apply(.userTurn(text: utterance.text, source: .chat, commandSeq: 41, date: date), to: .george)
        XCTAssertEqual(model.messages(.george).count, 1)

        // The reply appears in the same chat, and a trace naming the command
        // is filed under its agent whichever agent is active.
        model.activeAgent = { .puck }
        model.receive(AgentChatTrace(kind: "ticket-created", message: "Created RR-601", commandSeq: 41))
        link.onFrame?(.speech(Speech(seq: 3, kind: .final, source: .orchestrator, text: "Done.",
                                     relayCommandSeq: 41, agent: "george")))
        XCTAssertEqual(model.messages(.george).map(\.text),
                       ["move RR-120 to ready\nthen dispatch it", "Created RR-601", "Done."])
        XCTAssertEqual(model.messages(.puck), [])
    }

    func testAttachmentsAreNamedInTheChatAndTheirPathsSentToTheAgent() throws {
        let link = FakeLink()
        let model = model(link)
        let shot = URL(fileURLWithPath: "/tmp/screens/shot one.png")
        let notes = URL(fileURLWithPath: "/tmp/notes.md")
        model.attach([shot, notes, shot, URL(string: "https://example.com/x")!], to: .puck)
        XCTAssertEqual(model.attachments[.puck]?.map(\.name), ["shot one.png", "notes.md"])
        model.removeAttachment(try XCTUnwrap(model.attachments[.puck]?.last?.id), from: .puck)
        model.drafts[.puck] = "what is wrong here?"
        XCTAssertTrue(model.send(to: .puck))

        guard case .utterance(let utterance) = try XCTUnwrap(link.sent.first) else { return XCTFail("not an utterance") }
        XCTAssertEqual(utterance.text,
                       "what is wrong here?\n\nI attached a file. It is on this Mac at:\n- /tmp/screens/shot one.png")
        XCTAssertEqual(model.messages(.puck).first?.text, "what is wrong here?")
        XCTAssertEqual(model.messages(.puck).first?.files, ["shot one.png"])
        // The image shows as a preview in the user's own message.
        XCTAssertEqual(model.messages(.puck).first?.sentImages?.map(\.filename), ["shot one.png"])
        XCTAssertEqual(model.messages(.puck).first?.sentImages?.first?.path, shot.path)
        XCTAssertNil(AgentChatMedia.sentImage(notes))
        XCTAssertEqual(model.attachments[.puck], [])

        let files = [AgentChatAttachment(url: shot), AgentChatAttachment(url: notes)]
        XCTAssertEqual(AgentChatModel.messageText("", files: files),
                       "I attached files. They are on this Mac at:\n- /tmp/screens/shot one.png\n- /tmp/notes.md")
    }

    func testNothingIsSentWhenEmptyOrTheBridgeIsUnreachable() {
        let link = FakeLink()
        let model = model(link)
        model.drafts[.sky] = "   \n "
        XCTAssertFalse(model.send(to: .sky))
        XCTAssertEqual(link.sent, [])

        link.reachable = false
        model.drafts[.sky] = "hello"
        XCTAssertFalse(model.send(to: .sky))
        XCTAssertEqual(model.drafts[.sky], "hello", "The message stays in the text box")
        XCTAssertEqual(model.messages(.sky).map(\.role), [.status])
        XCTAssertEqual(model.messages(.sky).first?.status, .notice)
        XCTAssertFalse(model.isWorking(.sky))
    }

    func testStopSendsTheInterruptControlForThatAgent() throws {
        let link = FakeLink()
        let model = model(link)
        model.drafts[.isabella] = "long job"
        model.send(to: .isabella)
        model.stop(.isabella)
        guard case .control(let control) = try XCTUnwrap(link.sent.last) else { return XCTFail("not a control") }
        XCTAssertEqual(control.action, .interrupt)
        XCTAssertEqual(control.agent, "isabella")
        XCTAssertFalse(model.isWorking(.isabella))
    }

    func testARefusalIsReportedInTheChatOfTheMessageWaiting() {
        let link = FakeLink()
        let model = model(link)
        model.drafts[.sky] = "hello"
        model.send(to: .sky)
        link.onFrame?(.error(ErrorFrame(code: "agent_unavailable", message: "Sky did not start in time.")))
        XCTAssertEqual(model.messages(.sky).map(\.text), ["hello", "Sky did not start in time."])
        XCTAssertFalse(model.isWorking(.sky))
    }

    // MARK: Refresh

    func testRefreshFilesTheJournalAndFollowsWorkingAndTheTerminalNeed() throws {
        let link = FakeLink()
        let model = model(link)
        var clock = Date(timeIntervalSince1970: 5_000)
        model.now = { clock }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl").path
        func append(_ line: String) throws {
            if !FileManager.default.fileExists(atPath: journal) { FileManager.default.createFile(atPath: journal, contents: nil) }
            let handle = try XCTUnwrap(FileHandle(forWritingAtPath: journal))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        func session(turnActive: Bool = false, promptOnScreen: Bool? = true) -> AgentChatSessionSnapshot {
            AgentChatSessionSnapshot(agent: .puck, journalPath: journal, turnActive: turnActive,
                                     signals: .init(phase: .running, promptOnScreen: promptOnScreen))
        }

        model.refresh([session()])
        XCTAssertEqual(link.connects, 1, "A live session connects the link, so replies arrive unasked")
        try append(#"{"at":5001,"kind":"user","origin":"relay","relay_command_seq":3,"text":"build it"}"#)
        model.refresh([session(turnActive: true)])
        XCTAssertEqual(model.messages(.puck).map(\.text), ["build it"])
        XCTAssertTrue(model.isWorking(.puck))

        try append(#"{"at":5002,"kind":"final","text":"Built. See `Package.swift`."}"#)
        model.refresh([session()])
        XCTAssertEqual(model.messages(.puck).map(\.text), ["build it", "Built. See `Package.swift`."])
        XCTAssertFalse(model.isWorking(.puck))
        model.refresh([session()])
        XCTAssertEqual(model.messages(.puck).count, 2, "Lines are read once")

        // The prompt box leaves the screen and stays away: the banner shows,
        // and clears as soon as the box is back.
        XCTAssertNil(model.terminalNeeds[.puck])
        model.refresh([session(promptOnScreen: false)])
        XCTAssertNil(model.terminalNeeds[.puck])
        clock = clock.addingTimeInterval(AgentTerminalNeed.promptHold + 0.1)
        model.refresh([session(promptOnScreen: false)])
        XCTAssertEqual(model.terminalNeeds[.puck], .prompt)
        model.refresh([session()])
        XCTAssertNil(model.terminalNeeds[.puck])

        // A provider that stopped mid-turn is not working, and says so.
        model.refresh([AgentChatSessionSnapshot(agent: .puck, journalPath: journal, turnActive: true,
                                                signals: .init(phase: .stopped))])
        XCTAssertFalse(model.isWorking(.puck))
        XCTAssertEqual(model.terminalNeeds[.puck], .stopped)

        // The session ends: nothing is working and nothing is needed.
        model.refresh([session(turnActive: true, promptOnScreen: false)])
        model.refresh([])
        XCTAssertFalse(model.isWorking(.puck))
        XCTAssertNil(model.terminalNeeds[.puck])
    }

    func testAJournalSeenForTheFirstTimeDoesNotRepeatTurnsAlreadyFiled() throws {
        let link = FakeLink()
        let first = model(link)
        first.apply(.userTurn(text: "before the relaunch", source: .voice, commandSeq: nil,
                              date: Date(timeIntervalSince1970: 900)), to: .puck)
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl").path
        try Data("""
        {"at":900,"kind":"user","origin":"relay","text":"before the relaunch"}
        {"at":950,"kind":"final","text":"A reply the chat has not seen."}

        """.utf8).write(to: URL(fileURLWithPath: journal))

        let relaunched = model(link)
        relaunched.refresh([AgentChatSessionSnapshot(agent: .puck, journalPath: journal,
                                                     signals: .init(phase: .running))])
        XCTAssertEqual(relaunched.messages(.puck).map(\.text),
                       ["before the relaunch", "A reply the chat has not seen."])
    }
}
