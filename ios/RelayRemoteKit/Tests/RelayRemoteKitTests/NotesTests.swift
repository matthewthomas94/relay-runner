import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-669: the notes library on the phone's side, against a scripted Mac.
@MainActor
final class NotesTests: XCTestCase {
    private let library = NotesState(notes: [NoteEntry(id: "note-1", code: "N1", title: "Planning",
                                                       startedAt: "2026-12-25T09:00:00Z", durationSeconds: 1920,
                                                       recordingState: .completed)])

    private func connected(_ mac: FakeMac, sessionRunning: Bool = true, clock: TestClock = TestClock()) async -> RemoteSession {
        mac.sessionRunning = sessionRunning
        let session = Fixtures.session(transport: FakeTransport(mac: mac), clock: clock)
        session.start()
        await eventually { session.state == (sessionRunning ? .connected : .connectedToApp) && session.macSession != nil }
        return session
    }

    /// What `work` throws.
    private func failure(_ work: () async throws -> Void) async -> NotesFailure? {
        do {
            try await work()
            return nil
        } catch {
            return error as? NotesFailure
        }
    }

    func testTheListIsAskedForOnEachChannelAndUpdatedByPushes() async throws {
        for sessionRunning in [true, false] {
            let mac = FakeMac()
            mac.sessionRunning = sessionRunning
            mac.notesReply = { [library] _ in [.notesState(library)] }
            let session = Fixtures.session(transport: FakeTransport(mac: mac), clock: TestClock())
            XCTAssertFalse(session.requestNotes(), "no channel yet")
            session.start()
            await eventually { session.notes == self.library }
            XCTAssertEqual(mac.notesCommands.map(\.action), [.list])
            XCTAssertFalse(session.notesUnsupported)

            mac.push(.notesState(NotesState(notes: [])))
            await eventually { session.notes?.notes.isEmpty == true }
            // An error after a good list keeps that list, marked stale.
            mac.push(.notesState(library))
            mac.push(.notesState(NotesState(notes: [], error: "Not now.")))
            await eventually { session.notes?.stale == true }
            XCTAssertEqual(session.notes?.notes, library.notes)
            XCTAssertNil(session.notes?.error)

            mac.dropConnection()
            await eventually { mac.notesCommands.count == 2 }
            XCTAssertFalse(session.records.contains { $0.frame.typeName.hasPrefix("note") }, "notes are not kept in the record")
            session.stop()
        }
    }

    /// A Mac from before RR-669 is known by its `session_state`, on either
    /// kind of channel, and is not sent the frame.
    func testAnOlderMacIsKnownAtOnceAndNotAsked() async throws {
        for sessionRunning in [true, false] {
            let mac = FakeMac()
            let session = await connected(mac, sessionRunning: sessionRunning)
            session.requestNotes()
            await eventually { session.notesUnsupported }
            let thrown = await failure { _ = try await session.noteDetail("note-1") }
            XCTAssertEqual(thrown, .unsupported)
            XCTAssertEqual(mac.notesCommands, [])
            XCTAssertNil(session.notes)

            // Updated while the phone is connected: the list comes by itself.
            mac.notesReply = { [library] _ in [.notesState(library)] }
            mac.pushSessionState()
            await eventually { session.notes == self.library }
            XCTAssertFalse(session.notesUnsupported)
            session.stop()
        }
    }

    func testRequestsAboutANoteGetTheirOwnAnswers() async throws {
        let mac = FakeMac()
        mac.notesReply = { command in
            let id = command.clientId, note = command.noteId ?? ""
            switch command.action {
            case .list, .text: return []
            case .get: return [.noteDetail(NoteDetail(clientId: id, noteId: note, summary: "About \(note)", hasMarkdown: true, hasTranscript: false))]
            case .delete where note == "note-1": return [.noteDeleted(NoteDeleted(clientId: id, noteId: note, deleted: true))]
            case .delete: return [.noteDeleted(NoteDeleted(clientId: id, noteId: note, deleted: false, error: "Still recording."))]
            case .ask: return [.noteAnswer(NoteAnswer(clientId: id, noteId: note, text: "Answer to \(command.messages?.last?.text ?? "")"))]
            }
        }
        let session = await connected(mac)
        async let first = session.noteDetail("note-1")
        async let second = session.noteDetail("note-2")
        let summaries = try await [first.summary, second.summary]
        XCTAssertEqual(summaries, ["About note-1", "About note-2"])
        try await session.deleteNote("note-1")
        let refused = await failure { try await session.deleteNote("note-2") }
        XCTAssertEqual(refused, .refused("Still recording."))
        let turns = [NoteTurn(role: .user, text: "What?"), NoteTurn(role: .assistant, text: "A plan."), NoteTurn(role: .user, text: "Whose?")]
        let answer = try await session.askNote("note-1", messages: turns)
        XCTAssertEqual(answer.text, "Answer to Whose?")
        XCTAssertEqual(mac.notesCommands.last?.messages, turns)
        session.stop()
    }

    func testALongTextIsPulledWholeAndADamagedOneRefused() async throws {
        let text = String(repeating: "\"é\\☕\n", count: 30_000)
        let mac = FakeMac()
        var damaged = false
        mac.notesReply = { command in
            let transfer = NoteTextTransfer(command: command, format: command.format ?? .markdown, text: text)
            return (0..<transfer.parts).map { part in
                var frame = transfer.frame(part: part)
                if damaged, part == 1 { frame.data = Data("oops".utf8).base64EncodedString() }
                return .noteText(frame)
            }
        }
        let session = await connected(mac)
        let copied = try await session.noteText("note-1", format: .transcript)
        XCTAssertEqual(copied, text)
        XCTAssertEqual(mac.notesCommands.last?.format, .transcript)
        await eventually { mac.mediaAcks.last?.received == true }
        XCTAssertEqual(mac.mediaAcks.map(\.nextPart), (1..<mac.mediaAcks.count).map { $0 } + [nil])
        XCTAssertEqual(Set(mac.mediaAcks.map(\.mediaId)), [mac.notesCommands.last?.clientId])

        damaged = true
        let thrown = await failure { _ = try await session.noteText("note-1", format: .markdown) }
        XCTAssertEqual(thrown, .refused(NotesFailure.damaged))
        mac.notesReply = { [.noteText(NoteText(clientId: $0.clientId, noteId: "note-1", format: .markdown, error: "Gone."))] }
        let gone = await failure { _ = try await session.noteText("note-1", format: .markdown) }
        XCTAssertEqual(gone, .refused("Gone."))
        session.stop()
    }

    /// Nothing waits forever: no answer, a lost connection, Relay Runner not
    /// running, and a bridge that does not know the frame.
    func testEveryRequestEnds() async throws {
        let clock = TestClock()
        let mac = FakeMac()
        mac.notesReply = { _ in [] }
        let session = await connected(mac, clock: clock)
        let ask = { _ = try await session.askNote("note-1", messages: [NoteTurn(role: .user, text: "Whose?")]) }

        func ending(_ count: Int, _ end: @escaping () -> Void) async -> NotesFailure? {
            let watcher = Task { @MainActor in
                while mac.notesCommands.count < count { try? await Task.sleep(nanoseconds: 1_000_000) }
                end()
            }
            defer { watcher.cancel() }
            return await failure(ask)
        }
        let unknown = await ending(1) { mac.push(.error(ErrorFrame(code: "unknown_type", message: "Frame rejected"))) }
        XCTAssertEqual(unknown, .unsupported)
        let notRunning = await ending(2) { mac.push(.error(ErrorFrame(code: "app_unavailable", message: "Not running"))) }
        XCTAssertEqual(notRunning, .refused(NotesFailure.appNotRunning))
        let lost = await ending(3) { mac.dropConnection() }
        XCTAssertEqual(lost, .offline)

        await eventually { session.state == .connected }
        clock.notesTimeoutElapses = true
        let late = await failure(ask)
        XCTAssertEqual(late, .noAnswer)
        session.requestNotes()
        await eventually { session.notes?.error == NotesFailure.noAnswer.message }
        session.stop()
        let offline = await failure(ask)
        XCTAssertEqual(offline, .offline)
    }

    func testAListTheHelperCouldNotPassOnIsAskedForAgain() async throws {
        let clock = TestClock()
        clock.notesRetriesReturn = true
        let mac = FakeMac()
        var refusals = 2
        mac.notesReply = { [library] _ in
            refusals -= 1
            return [refusals >= 0 ? .error(ErrorFrame(code: "app_unavailable", message: "Not running")) : .notesState(library)]
        }
        let session = await connected(mac, clock: clock)
        session.requestNotes()
        await eventually { session.notes == self.library }
        XCTAssertEqual(mac.notesCommands.count, 3)
        refusals = 100
        session.requestNotes()
        await eventually { session.notes?.stale == true }
        XCTAssertEqual(session.notes?.notes, library.notes)
        session.stop()
    }

    func testAConversationTooLongForAFrameKeepsItsNewestTurns() throws {
        let long = String(repeating: "é\"", count: 6_000)
        let turns = (0..<20).map { NoteTurn(role: $0 % 2 == 0 ? .user : .assistant, text: "\($0) \(long)") }
            + [NoteTurn(role: .user, text: "Whose?")]
        let command = NotesCommand(clientId: UUID().uuidString, action: .ask, noteId: "note-1", messages: turns)
        let kept = try XCTUnwrap(NotesRequests.fitting(command)?.messages)
        XCTAssertEqual(kept, Array(turns.suffix(kept.count)))
        XCTAssertGreaterThan(kept.count, 1)
        XCTAssertLessThan(kept.count, 11)
        let short = NotesCommand(clientId: command.clientId, action: .ask, noteId: "note-1",
                                 messages: turns.map { NoteTurn(role: $0.role, text: "Short") })
        XCTAssertEqual(NotesRequests.fitting(short)?.messages?.count, 11)
        var huge = command
        huge.messages = [NoteTurn(role: .user, text: String(repeating: "x", count: RelayRemoteProtocol.maxLineBytes))]
        XCTAssertNil(NotesRequests.fitting(huge))
    }
}
