import Foundation
import Network
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import RelayRemote

/// RR-668: the phone's chat is a copy of the Mac's. The Mac's rows and the
/// phone's own frames (what it sent, heard and received) come on two
/// channels, so each turn is replayed in every order the two can interleave.
@MainActor
final class ChatCopyTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString)")
        suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let full = "# Results\n\n| Model | Price |\n|---|---|\n| A | $5 |\n\nSee https://example.com/a."

    private func model(keeping: Bool = false) -> AgentsModel {
        let agents = AgentsModel(store: ChatStore(directory: keeping ? directory : nil), defaults: defaults)
        agents.now = { self.start.addingTimeInterval(1) }
        return agents
    }

    /// Ids of the Mac's rows are UUIDs; `1` is short for one of them.
    private func id(_ number: Int) -> String { String(format: "00000000-0000-0000-0000-%012d", number) }

    private func row(_ number: Int, _ kind: ChatRowKind, _ text: String, after: Int? = nil, command: Int? = nil,
                     at offset: Double = 0, _ edit: (inout ChatRow) -> Void = { _ in }) -> Frame {
        var row = ChatRow(id: id(number), kind: kind, date: start.timeIntervalSince1970 + offset, text: text,
                          commandSeq: command)
        edit(&row)
        return .chatRow(ChatRowFrame(agent: "sky", rowId: row.id, after: after.map(id), row: row))
    }

    private func speech(_ seq: Int, _ kind: SpeechKind, _ text: String, command: Int?) -> Frame {
        .speech(Speech(seq: seq, kind: kind, source: kind == .handoff ? .messenger : .orchestrator, text: text,
                       relayCommandSeq: command, agent: "sky"))
    }

    /// What the chat shows of a message, apart from its own id and time.
    private struct Shown: Equatable {
        var kind: ChatRowKind
        var text: String
        var acknowledgement: String?
        var seq: Int?
        var row: String?
        var steps: [WorkStep.State]?
        var isAcknowledgement: Bool?
    }

    private func shown(_ agents: AgentsModel) -> [Shown] {
        agents.fileQueuedRows()
        return agents.chat("sky").map {
            Shown(kind: $0.kind, text: $0.text, acknowledgement: $0.acknowledgement, seq: $0.seq, row: $0.macRowId,
                  steps: $0.tools?.map(\.state), isAcknowledgement: $0.isAcknowledgement)
        }
    }

    /// Every way to take from `a` and `b` keeping each in its own order.
    private func interleavings(_ a: ArraySlice<Frame>, _ b: ArraySlice<Frame>) -> [[Frame]] {
        guard let first = a.first else { return [Array(b)] }
        guard let second = b.first else { return [Array(a)] }
        return interleavings(a.dropFirst(), b).map { [first] + $0 } + interleavings(a, b.dropFirst()).map { [second] + $0 }
    }

    /// Plays both channels in every order over a chat that has a row of the
    /// Mac's, or over what `before` sets up, and expects the same chat.
    private func everyOrder(bridge: [Frame], app: [Frame], before: (AgentsModel) -> Void = { _ in },
                            expect expected: [Shown], file: StaticString = #filePath, line: UInt = #line) {
        let orders = interleavings(bridge[...], app[...])
        XCTAssertGreaterThan(orders.count, 1)
        for (index, order) in orders.enumerated() {
            let agents = model()
            agents.receive(row(1, .worker, "RR-1 finished", at: -60))
            agents.fileQueuedRows()
            before(agents)
            for frame in order { agents.receive(frame) }
            let chat = Array(shown(agents).dropFirst())
            guard chat == expected else {
                return XCTFail("order \(index): \(order.map(\.typeName))\n\(chat)", file: file, line: line)
            }
            // Everything again, as after a reconnect, changes nothing.
            for frame in order { agents.receive(frame) }
            XCTAssertEqual(Array(shown(agents).dropFirst()), expected, "again, order \(index)", file: file, line: line)
        }
    }

    // MARK: Two frames, one row

    func testAMessageFromThisPhoneAndItsReplyAreOneRowEachInAnyOrder() {
        let sent = UUID()
        let steps = { (state: WorkStep.State) in [WorkStep(id: "t", verb: "Ran", target: "ls", state: state)] }
        let work = { (state: WorkStep.State, working: Bool) in
            Frame.agentWork(AgentWork(agent: "sky", rowId: self.id(4), steps: steps(state), working: working))
        }
        everyOrder(
            bridge: [.accepted(Accepted(clientId: sent.uuidString.lowercased(), relayCommandSeq: 7, relayCommandId: "c7")),
                     speech(11, .handoff, "On it.", command: 7), speech(12, .final, "Two models fit.", command: 7)],
            app: [row(2, .messagePhone, "Compare them", after: 1, command: 7),
                  row(3, .reply, "On it.", after: 2, command: 7) { $0.isAcknowledgement = true },
                  row(4, .tools, "", after: 3) { $0.steps = steps(.running) }, work(.running, true),
                  row(3, .reply, Self.full, after: 2, command: 7) { $0.acknowledgement = "On it." },
                  row(4, .tools, "", after: 3) { $0.steps = steps(.done) }, work(.done, false)],
            before: { agents in
                agents.setSample(activities: [:], marked: [], reachability: .reachable, chats: ["sky": agents.chat("sky") + [
                    ChatMessage(id: sent, role: .user, text: "Compare them", date: self.start),
                ]])
            },
            expect: [Shown(kind: .messagePhone, text: "Compare them", row: id(2)),
                     Shown(kind: .reply, text: Self.full, acknowledgement: "On it.", seq: 12, row: id(3)),
                     Shown(kind: .tools, text: "", row: id(4), steps: [.done])])
    }

    func testAReplyToAMessageFromElsewhereIsOneRowInAnyOrder() {
        // Spoken to the Mac.
        everyOrder(bridge: [speech(11, .handoff, "On it.", command: 8), speech(12, .final, "Done.", command: 8)],
                   app: [row(2, .reply, "On it.", after: 1, command: 8) { $0.isAcknowledgement = true },
                         row(3, .messageVoice, "Do it", after: 1, command: 8),
                         row(2, .reply, Self.full, after: 3, command: 8) { $0.acknowledgement = "On it." }],
                   expect: [Shown(kind: .messageVoice, text: "Do it", row: id(3)),
                            Shown(kind: .reply, text: Self.full, acknowledgement: "On it.", seq: 12, row: id(2))])
        // Typed in the terminal: nothing names a command.
        everyOrder(bridge: [speech(11, .final, "Done.", command: nil)],
                   app: [row(2, .messageTerminal, "Do it", after: 1), row(3, .reply, Self.full, after: 2)],
                   expect: [Shown(kind: .messageTerminal, text: "Do it", row: id(2)),
                            Shown(kind: .reply, text: Self.full, seq: 11, row: id(3))])
        // Typed in the Mac's chat, with nothing said aloud.
        everyOrder(bridge: [.pong(Pong(t: 1))],
                   app: [row(2, .messageChat, "Do it", after: 1, command: 9), row(3, .reply, Self.full, after: 2, command: 9)],
                   expect: [Shown(kind: .messageChat, text: "Do it", row: id(2)),
                            Shown(kind: .reply, text: Self.full, row: id(3))])
    }

    func testAQuestionIsARowOfItsOwnInAnyOrder() {
        everyOrder(bridge: [speech(11, .handoff, "On it.", command: 8), speech(12, .clarification, "Which one?", command: 8),
                            speech(13, .progress, "Halfway there.", command: 8), speech(14, .final, "Done.", command: 8)],
                   app: [row(2, .messageVoice, "Do it", after: 1, command: 8),
                         row(3, .reply, "On it.", after: 2, command: 8) { $0.isAcknowledgement = true },
                         row(4, .question, "Which one?", after: 3),
                         row(3, .reply, "Done, *all* of it.", after: 2, command: 8) { $0.acknowledgement = "On it." }],
                   expect: [Shown(kind: .messageVoice, text: "Do it", row: id(2)),
                            Shown(kind: .reply, text: "Done, *all* of it.", acknowledgement: "On it.", seq: 14, row: id(3)),
                            Shown(kind: .question, text: "Which one?", seq: 12, row: id(4))])
    }

    func testMediaAndItsRowAreOneInAnyOrder() {
        let media = Media(seq: 1, mediaId: id(90), agent: "sky", kind: .snippet, mime: "text/plain", filename: "snippet.txt",
                          byteSize: 2, sha256: String(repeating: "0", count: 64), caption: "/context", language: "bash",
                          report: CommandReport(parts: [.markdown("49.9k")]))
        everyOrder(bridge: [.media(media)],
                   app: [row(2, .media, "ls", after: 1) {
                       $0.media = ChatRowMedia(id: media.mediaId, kind: .snippet, filename: "snippet.txt",
                                               caption: "/context", language: "bash")
                   }],
                   expect: [Shown(kind: .media, text: "/context", row: id(2))])
        for frames in [[Frame.media(media)], []] {
            let agents = model()
            for frame in frames { agents.receive(frame) }
            agents.receive(row(2, .media, "ls") { $0.media = ChatRowMedia(id: media.mediaId, kind: .snippet, filename: "s") })
            agents.fileQueuedRows()
            let message = agents.chat("sky")[0]
            XCTAssertEqual(message.media?.report, frames.isEmpty ? nil : media.report, "a command's report comes with the item")
            XCTAssertEqual(message.snippet, "ls", "its text shows without the file")
        }
    }

    // MARK: Order and history

    func testRowsStandInTheMacsOrder() {
        let agents = model()
        // Two messages sent at once; the Mac takes the second after the first is answered.
        for (number, text) in [(1, "First"), (2, "Second")] {
            agents.setSample(activities: [:], marked: [], reachability: .reachable, chats: ["sky": agents.chat("sky") + [
                ChatMessage(role: .user, text: text, date: start.addingTimeInterval(Double(number)), commandSeq: number),
            ]])
        }
        agents.receive(speech(11, .final, "One.", command: 1))
        agents.receive(row(1, .messagePhone, "First", command: 1, at: 1))
        agents.receive(row(2, .reply, "One, in full.", after: 1, command: 1, at: 2))
        agents.receive(row(3, .messagePhone, "Second", after: 2, command: 2, at: 3))
        XCTAssertEqual(shown(agents).map(\.text), ["First", "One, in full.", "Second"])
        // A row whose place is not known yet goes by its time, and moves
        // nothing when the long row above it arrives.
        agents.receive(row(5, .ticket, "Created RR-9", after: 4, at: 5))
        agents.receive(row(4, .reply, "Two, in full.", after: 3, command: 2, at: 4))
        XCTAssertEqual(shown(agents).map(\.text), ["First", "One, in full.", "Second", "Two, in full.", "Created RR-9"])
        // Older rows on connect go above.
        agents.receive(row(9, .worker, "RR-8 finished", at: -100))
        XCTAssertEqual(shown(agents).first?.text, "RR-8 finished")
    }

    /// Command numbers start again with each bridge.
    func testANumberUsedBeforeIsAnotherTurn() {
        let agents = model()
        agents.receive(row(1, .messageVoice, "Yesterday", command: 1, at: -90_000))
        agents.receive(row(2, .reply, "Then.", after: 1, command: 1, at: -90_000))
        agents.receive(row(3, .messageVoice, "Today", after: 2, command: 1))
        agents.receive(speech(5, .final, "Now.", command: 1))
        XCTAssertEqual(shown(agents).map(\.text), ["Yesterday", "Then.", "Today", "Now."])
        agents.receive(row(4, .reply, "Now, in full.", after: 3, command: 1))
        XCTAssertEqual(shown(agents).map(\.text), ["Yesterday", "Then.", "Today", "Now, in full."])
        XCTAssertEqual(shown(agents).map(\.seq), [nil, nil, nil, 5])
    }

    /// A chat an earlier version saved: its rows are found again, once.
    func testAChatFromBeforeTheRowsIsJoined() throws {
        let saved = """
        [{"id":"\(id(70))","role":"user","text":"Look at this","date":\(start.timeIntervalSinceReferenceDate),"files":["a.pdf"]},
         {"id":"\(id(71))","role":"agent","text":"Done.","date":\(start.timeIntervalSinceReferenceDate),"seq":4,"commandSeq":3}]
        """
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(saved.utf8).write(to: directory.appendingPathComponent("sky.json"))
        let agents = model(keeping: true)
        XCTAssertEqual(agents.chat("sky").count, 2)
        let read = AgentsModel.messageText("Look at this", files: [SentFile(name: "a.pdf", path: "/tmp/a.pdf")])
        agents.receive(row(1, .messagePhone, read, command: 3))
        agents.receive(row(2, .reply, Self.full, after: 1, command: 3))
        XCTAssertEqual(shown(agents).map(\.text), ["Look at this", Self.full])
        XCTAssertEqual(agents.chat("sky")[0].files, ["a.pdf"], "it keeps its own words and files")
        XCTAssertNil(agents.chat("sky")[0].rowKind?.sender, "and reads You")

        // A relaunch and the same rows again add nothing.
        let relaunched = model(keeping: true)
        XCTAssertEqual(shown(relaunched), shown(agents))
        relaunched.receive(row(1, .messagePhone, read, command: 3))
        relaunched.receive(row(2, .reply, Self.full, after: 1, command: 3))
        relaunched.receive(speech(4, .final, "Done.", command: 3))
        XCTAssertEqual(shown(relaunched), shown(agents))
    }

    // MARK: What does not change

    func testAReplyKeepsItsPlaybackAndAReplayAddsNothing() {
        let agents = model()
        agents.receive(speech(12, .final, "Two models fit.", command: 7))
        agents.receive(row(3, .reply, Self.full, command: 7))
        XCTAssertEqual(shown(agents).map(\.seq), [12], "Play, Stop and the beam find it")
        XCTAssertEqual(agents.agent(ofSeq: 12), "sky")
        agents.replayRequested(for: "sky")
        agents.receive(speech(13, .final, "Two models fit.", command: 7))
        XCTAssertEqual(shown(agents).map(\.text), [Self.full], "the replay speaks the short version")
        XCTAssertEqual(agents.agent(ofSeq: 13), "sky")
    }

    func testARowNeverMarksAnAgentUnread() {
        let agents = model()
        agents.select("puck")
        agents.receive(row(1, .messageVoice, "Do it", command: 7))
        agents.receive(row(2, .reply, Self.full, after: 1, command: 7))
        agents.receive(row(3, .media, "", after: 2) { $0.media = ChatRowMedia(id: self.id(90), kind: .image, filename: "a.png") })
        agents.fileQueuedRows()
        XCTAssertEqual(agents.marked, [])
        // What the phone hears and receives still does, once.
        agents.receive(speech(12, .final, "Two models fit.", command: 7))
        XCTAssertEqual(agents.marked, ["sky"])
        agents.select("sky")
        agents.select("puck")
        agents.receive(speech(12, .final, "Two models fit.", command: 7))
        XCTAssertEqual(agents.marked, [])
        let media = Media(seq: 1, mediaId: id(90), agent: "sky", kind: .image, mime: "image/png", filename: "a.png",
                          byteSize: 2, sha256: String(repeating: "0", count: 64))
        agents.receive(.media(media))
        XCTAssertEqual(agents.marked, ["sky"])
        agents.select("sky")
        agents.select("puck")
        agents.receive(.media(media))
        XCTAssertEqual(agents.marked, [], "offered again until it is received")
        XCTAssertEqual(shown(agents).count, 3)
    }

    /// A Mac that never sends a row leaves the chat as it was before them.
    func testAnOlderMacsChatIsThePhonesOwn() {
        let agents = model()
        agents.receive(speech(1, .handoff, "On it.", command: 8))
        agents.receive(speech(2, .clarification, "Which *one*?", command: 8))
        agents.receive(speech(3, .progress, "Halfway.", command: 9))
        agents.receive(speech(4, .final, "Done.", command: nil))
        agents.receive(speech(4, .final, "Done.", command: nil))
        XCTAssertEqual(shown(agents), [
            Shown(kind: .reply, text: "Which *one*?", acknowledgement: "On it.", seq: 2),
            Shown(kind: .reply, text: "Halfway.", seq: 3),
            Shown(kind: .reply, text: "Done.", seq: 4),
        ])
    }

    func testARowForAnAgentThisPhoneDoesNotKnowIsLeftOut() {
        let agents = model()
        guard case .chatRow(var frame) = row(1, .reply, "Hello") else { return }
        frame.agent = "oberon"
        agents.receive(.chatRow(frame))
        agents.fileQueuedRows()
        XCTAssertTrue(AgentsModel.slugs.allSatisfy { agents.chat($0).isEmpty })
    }

    // MARK: Long rows, over a connection that drops

    private final class Connection: RemoteConnection, @unchecked Sendable {
        let lines: AsyncThrowingStream<Data, Error>
        private let continuation: AsyncThrowingStream<Data, Error>.Continuation
        private let lock = NSLock()
        private var sent: [Data] = []

        init() { (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream() }
        func send(_ line: Data) { lock.withLock { sent.append(line) } }
        func close() { continuation.finish() }
        func deliver(_ frame: Frame) { continuation.yield(try! FrameCodec.encode(frame).dropLast()) }
        var acks: [MediaAck] {
            lock.withLock { sent }.compactMap {
                if case .mediaAck(let ack)? = try? FrameCodec.decode($0) { return ack } else { return nil }
            }
        }
    }

    private final class Transport: RemoteTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var made: [Connection] = []
        var connections: [Connection] { lock.withLock { made } }

        func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
            let connection = Connection()
            lock.withLock { made.append(connection) }
            return connection
        }
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    func testALongMessageArrivesWholeAndOneCutOffCompletesAfterAReconnect() async throws {
        let transport = Transport()
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore(), secureEnclaveAvailable: false)
        let session = RemoteSession(
            configuration: SessionConfiguration(deviceID: "p", deviceName: "p", appVersion: "0", credentials: SSHCredentials(
                user: "me", privateKey: key.privateKey, pinnedHostKeys: [])),
            transport: transport, endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]))
        let agents = model()
        agents.session = session
        session.onInbound = { agents.receive($0) }
        session.start()
        defer { session.stop() }

        func connected(_ index: Int) async -> Connection {
            await eventually("connection \(index)") { transport.connections.count > index }
            let mac = transport.connections[index]
            mac.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, dropped: false)))
            return mac
        }
        let text = String(repeating: "\"é\\✓\n", count: 25_000)
        let long = ChatRow(id: id(3), kind: .reply, date: start.timeIntervalSince1970, text: text, commandSeq: 7)
        let transfer = try XCTUnwrap(ChatRowTransfer(agent: "sky", row: long))
        func asked(_ part: Int) -> MediaAck { MediaAck(mediaId: transfer.id, received: false, nextPart: part) }

        let first = await connected(0)
        first.deliver(speech(12, .final, "The short version.", command: 7))
        first.deliver(.chatRow(transfer.offer(after: nil)))
        await eventually("the phone pulls it") { first.acks.last == asked(0) }
        for part in 0..<3 { first.deliver(.chatRow(transfer.frame(part: part))) }
        await eventually("each part is acknowledged") { first.acks.last == asked(3) }
        XCTAssertEqual(shown(agents).map(\.text), ["The short version."], "nothing half-arrived shows")
        first.close()

        await eventually("the session reconnects") { session.retryNow(); return transport.connections.count > 1 }
        let second = await connected(1)
        XCTAssertEqual(shown(agents).map(\.text), ["The short version."])
        second.deliver(.chatRow(transfer.offer(after: nil)))
        await eventually("it starts again") { second.acks.last == asked(0) }
        for part in 0..<transfer.parts { second.deliver(.chatRow(transfer.frame(part: part))) }
        await eventually("it is confirmed") { second.acks.last == MediaAck(mediaId: transfer.id, received: true) }
        XCTAssertEqual(shown(agents), [Shown(kind: .reply, text: text, seq: 12, row: id(3))])

        // Offered once more, as on every connection: the chat has it.
        let answered = second.acks.count
        second.deliver(.chatRow(transfer.offer(after: nil)))
        second.deliver(speech(14, .final, "Another.", command: 8))
        await eventually("the next frame") { agents.chat("sky").count == 2 }
        XCTAssertEqual(second.acks.count, answered, "and does not pull it again")
        XCTAssertTrue(session.records.allSatisfy { if case .chatRow = $0.frame { false } else { true } })
    }

    // MARK: The guard

    /// One row of every kind: each draws something, and no two kinds that say
    /// different things draw the same.
    func testEveryKindOfRowDrawsSomethingOfItsOwn() throws {
        var drawn: [Data: ChatRowKind] = [:]
        for kind in ChatRowKind.allCases {
            let agents = model()
            agents.receive(row(1, kind, "Same words") {
                switch kind {
                case .tools: $0.steps = [WorkStep(id: "t", verb: "Ran", target: "swift test", state: .done)]
                case .media: $0.media = ChatRowMedia(id: "m", kind: .snippet, filename: "s", caption: "Same words")
                case .messageChat, .messageVoice, .messagePhone, .messageTerminal, .reply, .question, .commandOutput,
                     .progress, .ticket, .worker, .notice, .allowed, .denied, .answered, .compaction, .other: break
                }
            })
            agents.fileQueuedRows()
            let message = try XCTUnwrap(agents.chat("sky").first)
            XCTAssertEqual(message.kind, kind)
            if let icon = kind.statusIcon { XCTAssertNotNil(LucideIcon(rawValue: icon), "this phone has no icon \(icon)") }
            let feed = AgentChatFeed(name: "Sky", messages: [])
            let renderer = ImageRenderer(content: feed.row(message, speaking: false, waiting: false)
                .frame(width: 360).background(.black))
            let image = try XCTUnwrap(renderer.uiImage?.pngData(), kind.rawValue)
            let blank = ImageRenderer(content: Color.black.frame(width: 360, height: renderer.uiImage!.size.height))
            XCTAssertNotEqual(image, blank.uiImage?.pngData(), "\(kind) draws nothing")
            if let other = drawn.updateValue(kind, forKey: image) {
                // The Mac draws a question as it draws a reply.
                XCTAssertEqual(Set([kind, other]), [.reply, .question], "\(kind) and \(other) look the same")
            }
        }
    }
}
