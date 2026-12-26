import Foundation
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-668: the Mac's chat is what the phone's chat shows. Each row becomes a
/// `ChatRow`, only rows that changed are sent, and a phone that connects gets
/// the recent ones.
@MainActor
final class AgentChatRemoteTests: XCTestCase {
    private var directory: URL!

    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    override func setUp() async throws {
        // Short enough for a socket's path.
        directory = URL(fileURLWithPath: "/tmp/rr668-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func model(_ messages: [AgentChatMessage] = []) -> AgentChatModel {
        let store = AgentChatStore(directory: directory.appendingPathComponent("chats"))
        store.save(messages, for: .sky)
        return AgentChatModel(store: store, link: FakeLink())
    }

    private func publisher(_ chat: AgentChatModel) -> (AgentChatRowPublisher, () -> [ChatRowFrame]) {
        final class Box { var frames: [ChatRowFrame] = [] }
        let publisher = AgentChatRowPublisher()
        publisher.chat = chat
        let box = Box()
        publisher.broadcast = { if case .chatRow(let row) = $0 { box.frames.append(row) } }
        return (publisher, { defer { box.frames = [] }; return box.frames })
    }

    // MARK: Rows

    func testEachKindOfMessageBecomesItsRow() {
        // Filed by the transcript itself, so its way of telling them apart is tested too.
        func filed(_ events: AgentChatEvent...) -> ChatRowKind {
            var transcript = AgentChatTranscript()
            for event in events { transcript.apply(event) }
            return transcript.messages.last!.rowKind
        }
        var kinds: [ChatRowKind: ChatRowKind] = [
            .messageVoice: filed(.userTurn(text: "a", source: .voice, commandSeq: 1, date: date)),
            .messagePhone: filed(.userTurn(text: "a", source: .phone, commandSeq: 1, date: date)),
            .messageTerminal: filed(.userTurn(text: "a", source: .terminal, commandSeq: nil, date: date)),
            .messageChat: filed(.userTurn(text: "a", source: .chat, commandSeq: 1, date: date)),
            .reply: filed(.finalMessage(text: "# Done", date: date)),
            .question: filed(.question(text: "Which one?", date: date)),
            .commandOutput: filed(.commandOutput(text: "Set model to Fable 5.2", date: date)),
            .media: filed(.media(AgentChatMedia(id: "m", kind: .image, filename: "a.png"), text: nil, date: date)),
            .tools: filed(.toolStarted(AgentChatToolStep(id: "t", tool: "Bash", verb: "Ran", target: "ls"), date: date)),
        ]
        for (status, kind) in [(AgentChatMessage.StatusKind.progress, ChatRowKind.progress), (.ticket, .ticket),
                               (.worker, .worker), (.notice, .notice), (.allowed, .allowed), (.denied, .denied),
                               (.answered, .answered), (.compaction, .compaction)] {
            kinds[kind] = filed(.status(text: "a", kind: status, date: date))
        }
        for (expected, kind) in kinds { XCTAssertEqual(kind, expected) }
        XCTAssertEqual(Set(kinds.keys), Set(ChatRowKind.allCases).subtracting([.other]),
                       "every kind the phone can draw is one the Mac sends")
        XCTAssertEqual(filed(.spoken(text: "a", commandSeq: 1, date: date)), .reply)
        XCTAssertEqual(filed(.acknowledgement(text: "a", commandSeq: 1, date: date)), .reply)
        // Every quiet row's icon is one the Mac can draw.
        for icon in ChatRowKind.allCases.compactMap(\.statusIcon) {
            XCTAssertNotNil(LucideIcon(rawValue: icon), icon)
        }
    }

    /// The guard. A field added to a chat row, its media or its tool calls
    /// fails here until it is carried to the phone, with a change that shows
    /// it is, or left out with a reason.
    func testEveryFieldOfARowReachesThePhoneOrIsLeftOutForAReason() {
        var message = AgentChatMessage(role: .agent, text: "text", date: date, commandSeq: 4, isFullMessage: false)
        message.media = AgentChatMedia(id: "m", kind: .image, filename: "a.png")
        message.tools = [AgentChatToolStep(id: "t", tool: "Bash", verb: "Ran", target: "ls")]

        let carried: [String: (inout AgentChatMessage) -> Void] = [
            "id": { $0.id = UUID() },
            "role": { $0 = AgentChatMessage(id: $0.id, role: .user, text: $0.text, date: $0.date) },
            "text": { $0.text = "other" },
            "date": { $0 = AgentChatMessage(id: $0.id, role: $0.role, text: $0.text, date: .distantPast) },
            "source": { $0 = AgentChatMessage(id: $0.id, role: .user, text: $0.text, date: $0.date, source: .voice) },
            "files": { $0.files = ["a.txt"] },
            "commandSeq": { $0.commandSeq = 5 },
            "isAcknowledgement": { $0.isAcknowledgement = true },
            "acknowledgement": { $0.acknowledgement = "On it." },
            "status": { $0 = AgentChatMessage(id: $0.id, role: .status, text: $0.text, date: $0.date, status: .denied) },
            "media": { $0.media = nil },
            "tools": { $0.tools = nil },
            "report": { $0.report = CommandReport(parts: [.markdown("x")]) },
        ]
        let leftOut: [String: (reason: String, change: (inout AgentChatMessage) -> Void)] = [
            "isFullMessage": ("The phone never puts a spoken text over a row's.", { $0.isFullMessage = true }),
            "pending": ("Only on messages waiting outside the chat, which are not rows yet.", { $0.pending = true }),
            "sentImages": ("Previews stay on the Mac; the phone shows the file names.", {
                $0.sentImages = [AgentChatMedia(id: "p", kind: .image, filename: "p.png")]
            }),
        ]
        check(message, carried: carried, leftOut: leftOut) { $0.chatRow() }

        check(message.media!, carried: [
            "id": { $0 = AgentChatMedia(id: "n", kind: .image, filename: "a.png") },
            "kind": { $0 = AgentChatMedia(id: "m", kind: .gif, filename: "a.png") },
            "filename": { $0.filename = "b.png" },
            "caption": { $0.caption = "c" },
            "language": { $0.language = "bash" },
            "width": { $0.width = 1 },
            "height": { $0.height = 1 },
            "durationMs": { $0.durationMs = 1 },
        ], leftOut: ["path": ("Where this Mac keeps the file.", { $0.path = "/a.png" })]) { media in
            var row = message
            row.media = media
            return row.chatRow()
        }

        check(message.tools![0], carried: [
            "id": { $0 = AgentChatToolStep(id: "u", tool: "Bash", verb: "Ran", target: "ls") },
            "verb": { $0 = AgentChatToolStep(id: "t", tool: "Bash", verb: "Read", target: "ls") },
            "target": { $0 = AgentChatToolStep(id: "t", tool: "Bash", verb: "Ran", target: "pwd") },
            "state": { $0.state = .failed },
            "diff": { $0.diff = [AgentChatDiffLine(kind: .added, text: "x")] },
            "added": { $0.added = 1 },
            "removed": { $0.removed = 1 },
        ], leftOut: ["tool": ("The chat shows the verb.", {
            $0 = AgentChatToolStep(id: "t", tool: "Shell", verb: "Ran", target: "ls")
        })]) { step in
            var row = message
            row.tools = [step]
            return row.chatRow()
        }
    }

    private func check<Value>(_ value: Value, carried: [String: (inout Value) -> Void],
                              leftOut: [String: (reason: String, change: (inout Value) -> Void)],
                              row: (Value) -> ChatRow) {
        let fields = Set(Mirror(reflecting: value).children.compactMap(\.label))
        XCTAssertEqual(fields, Set(carried.keys).union(leftOut.keys),
                       "\(Value.self): carry a new field in ChatRow, or say here why the phone does without it")
        for (field, change) in carried {
            var changed = value
            change(&changed)
            XCTAssertNotEqual(row(changed), row(value), "\(Value.self).\(field) does not reach the phone")
        }
        for (field, omission) in leftOut {
            var changed = value
            omission.change(&changed)
            XCTAssertEqual(row(changed), row(value), "\(Value.self).\(field) is carried; it is listed as left out")
        }
    }

    // MARK: Publishing

    func testOnlyRowsThatChangedAreSent() throws {
        let chat = model()
        let (publisher, sent) = publisher(chat)
        chat.apply(.userTurn(text: "Look into it", source: .phone, commandSeq: 7, date: date), to: .sky)
        chat.apply(.acknowledgement(text: "On it.", commandSeq: 7, date: date), to: .sky)
        publisher.refresh()
        let first = sent()
        XCTAssertEqual(first.map(\.row?.kind), [.messagePhone, .reply])
        XCTAssertEqual(first[1].after, first[0].rowId)
        XCTAssertEqual(first[1].row?.isAcknowledgement, true)

        publisher.refresh()
        XCTAssertEqual(sent(), [], "nothing changed")

        chat.apply(.finalMessage(text: "| a | b |\n|---|---|\n| 1 | 2 |", date: date), to: .sky)
        publisher.refresh()
        let second = sent()
        XCTAssertEqual(second.map(\.rowId), [first[1].rowId], "the row the acknowledgement had, and no other")
        XCTAssertEqual(second[0].row?.text, "| a | b |\n|---|---|\n| 1 | 2 |")
        XCTAssertEqual(second[0].row?.acknowledgement, "On it.")
        XCTAssertNil(second[0].row?.isAcknowledgement)
        XCTAssertEqual(second[0].row?.commandSeq, 7)

        // A turn filed above a row that is there already is sent with its place.
        let acknowledged = model()
        let (other, sentThere) = self.publisher(acknowledged)
        acknowledged.apply(.acknowledgement(text: "On it.", commandSeq: 8, date: date), to: .sky)
        other.refresh()
        _ = sentThere()
        acknowledged.apply(.userTurn(text: "Go", source: .voice, commandSeq: 8, date: date), to: .sky)
        other.refresh()
        XCTAssertEqual(sentThere().map { [$0.row?.text, $0.after] }, [["Go", nil]])
        XCTAssertEqual(try lines(other).map(\.row?.text), ["Go", "On it."])
    }

    func testAToolCallsPathIsRelativeOnceTheFolderIsKnown() throws {
        let chat = model()
        let (publisher, sent) = publisher(chat)
        var folder: String?
        publisher.workingDirectory = { _ in folder }
        chat.apply(.toolStarted(AgentChatToolStep(id: "t", tool: "Read", verb: "Read", target: "/repo/a.swift"),
                                date: date), to: .sky)
        chat.apply(.question(text: "Which?", date: date), to: .sky)
        publisher.refresh()
        XCTAssertEqual(sent().first?.row?.steps?.first?.target, "/repo/a.swift")
        folder = "/repo"
        publisher.refresh()
        XCTAssertEqual(sent().map(\.row?.steps?.first?.target), ["a.swift"], "only the row it changes")
        folder = nil
        publisher.refresh()
        XCTAssertEqual(sent(), [], "a session that ended changes nothing")
    }

    private func lines(_ publisher: AgentChatRowPublisher) throws -> [ChatRowFrame] {
        try publisher.currentLines.map {
            guard case .chatRow(let row) = try FrameCodec.decode($0) else { throw POSIXError(.EINVAL) }
            return row
        }
    }

    func testAPhoneThatConnectsGetsTheRecentRowsInOrder() throws {
        let messages = (0..<60).map { AgentChatMessage(role: .agent, text: "Reply \($0)", date: date, isFullMessage: true) }
        let chat = model(messages)
        let (publisher, _) = publisher(chat)
        XCTAssertEqual(publisher.currentLines, [])
        publisher.refresh()
        let rows = try lines(publisher)
        XCTAssertEqual(rows.map(\.row?.text), (20..<60).map { "Reply \($0)" })
        XCTAssertEqual(rows.map(\.after), [nil] + rows.dropLast().map(\.rowId))
        XCTAssertEqual(rows.map(\.agent), Array(repeating: "sky", count: ChatRowFrame.recentRows))
    }

    /// Four chats of rows as long as may travel whole stay under the point
    /// where the Mac drops a client that has not read them yet.
    func testTheRowsOnConnectFitWhatAClientMayLeaveUnread() throws {
        let row = ChatRow(id: UUID().uuidString.lowercased(), kind: .reply, date: 0, text: "")
        let spare = try JSONEncoder().encode(row).count
        let longest = ChatRow(id: row.id, kind: .reply, date: 0,
                              text: String(repeating: "x", count: ChatRowFrame.inlineBytes - spare))
        XCTAssertNil(ChatRowTransfer(agent: "isabella", row: longest))
        let line = try FrameCodec.encode(.chatRow(ChatRowFrame(agent: "isabella", rowId: row.id, after: row.id, row: longest)))
        XCTAssertLessThan(line.count * ChatRowFrame.recentRows * SessionAgent.allCases.count,
                          RelaySessionControlServer.maxPendingBytes * 3 / 4)
    }

    // MARK: Long rows, over the socket

    private func server(_ rows: AgentChatRowPublisher) throws -> (RelaySessionControlServer, String) {
        let control = RelaySessionControl(host: RelaySessionControlHost(
            projects: { [] }, snapshot: { .init() }, start: { _, _ in false }, stop: {}, message: { nil }))
        let path = directory.appendingPathComponent("c.sock").path
        let server = RelaySessionControlServer(control: control, chatRows: rows, path: path,
                                               bridgePath: directory.appendingPathComponent("b.sock").path,
                                               tickInterval: 0.05)
        try server.start()
        return (server, path)
    }

    private func nextRow(_ phone: PhoneClient, timeout: Double = 5) async throws -> ChatRowFrame {
        guard case .chatRow(let row) = try await phone.next(timeout: timeout, {
            if case .chatRow = $0 { true } else { false }
        }) else { throw POSIXError(.EINVAL) }
        return row
    }

    /// The most the journal keeps, in characters JSON escapes and characters
    /// of several bytes, so a part can end inside one.
    func testTheLongestMessageIsSentInPartsWithinAWindow() async throws {
        let text = String(repeating: "\"é\\✓\n", count: 25_000)
        XCTAssertEqual(text.utf8.count, 200_000)
        let chat = model()
        let (publisher, _) = publisher(chat)
        let (server, path) = try server(publisher)
        defer { server.stop() }
        let phone = try PhoneClient(path: path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        _ = try await phone.next { if case .sessionState = $0 { true } else { false } }
        chat.apply(.finalMessage(text: text, date: date), to: .sky)
        publisher.refresh()

        let offer = try await nextRow(phone)
        XCTAssertNil(offer.row, "nothing of a long row is sent unasked")
        let id = try XCTUnwrap(offer.transferId)
        let parts = try XCTUnwrap(offer.parts)
        XCTAssertGreaterThan(parts, 8)

        // `next` decodes each line, which refuses one over the line limit.
        phone.send(.mediaAck(MediaAck(mediaId: id, received: false, nextPart: 0)))
        var json = Data()
        for part in 0..<RelayRemoteProtocol.mediaWindow {
            let frame = try await nextRow(phone)
            XCTAssertEqual(frame.part, part)
            json += try XCTUnwrap(Data(base64Encoded: frame.data ?? ""))
        }
        do {
            _ = try await nextRow(phone, timeout: 0.3)
            XCTFail("more than the window was sent unacknowledged")
        } catch {}
        for part in RelayRemoteProtocol.mediaWindow..<parts {
            phone.send(.mediaAck(MediaAck(mediaId: id, received: false, nextPart: part)))
            if part == RelayRemoteProtocol.mediaWindow {
                // This ack opens the window whole again.
                for _ in 0..<min(RelayRemoteProtocol.mediaWindow, parts - part) {
                    let frame = try await nextRow(phone)
                    json += try XCTUnwrap(Data(base64Encoded: frame.data ?? ""))
                }
            } else if part + RelayRemoteProtocol.mediaWindow <= parts {
                let frame = try await nextRow(phone)
                json += try XCTUnwrap(Data(base64Encoded: frame.data ?? ""))
            }
        }
        XCTAssertEqual(ChatRowTransfer.row(from: json, id: id)?.text, text)

        // The same content is offered under the same id on the next connection.
        let again = try PhoneClient(path: path)
        again.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        let reoffered = try await nextRow(again)
        XCTAssertEqual(reoffered.transferId, id)
    }

    /// A row being pulled stays available when newer rows push it out of the
    /// recent ones, or it changes.
    func testALongRowBeingPulledIsKeptWhenTheChatMovesOn() throws {
        let chat = model()
        let (publisher, sent) = publisher(chat)
        chat.apply(.finalMessage(text: String(repeating: "long ", count: 2000), date: date), to: .sky)
        publisher.refresh()
        let id = try XCTUnwrap(sent().first?.transferId)
        for index in 0..<60 { chat.apply(.status(text: "Step \(index)", kind: .progress, date: date), to: .sky) }
        publisher.refresh()
        XCTAssertEqual(try lines(publisher).filter { $0.transferId != nil }.count, 0)
        XCTAssertEqual(publisher.transfer(id)?.id, id)
        XCTAssertNil(publisher.transfer(UUID().uuidString.lowercased()))
    }
}
