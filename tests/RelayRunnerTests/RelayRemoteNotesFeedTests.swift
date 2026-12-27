import AppKit
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// A notes library as the daemon serves it, which a test edits while a feed
/// reads it from another thread (RR-669).
private final class NotesLibrary: @unchecked Sendable {
    struct Note {
        var number: Int
        var title: String? = "Planning"
        var summary: String? = "Secret summary"
        var createdAt = "2026-12-25T09:00:00Z"
        var state = RelayProjectNoteRecordingState.completed
        var duration: Int? = 1920
        var segments = ["Secret transcript."]
        var metadataState = "ready"

        var id: String { "note-\(number)" }
        var markdown: String { "---\nid: RR-N\(number)\n---\n\n## Transcript\n\n" + segments.joined(separator: "\n\n") + "\n" }

        var card: RelayProjectNoteCard {
            RelayProjectNoteCard(
                noteID: "RR-N\(number)", artifactID: id, projectID: "global-notes", createdAt: createdAt,
                updatedAt: createdAt, recordingState: state, segmentCount: segments.count, materialized: true,
                archivedAt: nil,
                reference: RelayProjectNoteReference(
                    path: "secret/path/RR-N\(number).md", artifactRef: "personal/files", commit: "c", revision: "r",
                    historyReference: "h", verified: true, catalogCommit: "c"),
                metadata: RelayProjectNoteMetadata(
                    title: title, summary: summary, origin: "generated", state: metadataState, sourceSHA256: nil,
                    generatedSourceSHA256: nil, provider: "claude", model: nil, generatedAt: nil, errorCode: nil),
                repositoryPath: "/secret/path", globalCode: "N\(number)", durationSeconds: duration)
        }
    }

    static let sync = RelayProjectNoteSyncState(mode: "local_only", state: "local_only", recovery: nil)
    private let lock = NSLock()
    private var stored: [Note]
    private var storedFailure: Error?
    private var storedDeleted: [String] = []

    init(_ notes: [Note]) { stored = notes }

    var notes: [Note] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    /// What every call to the daemon fails with.
    var failure: Error? {
        get { lock.withLock { storedFailure } }
        set { lock.withLock { storedFailure = newValue } }
    }
    var deleted: [String] { lock.withLock { storedDeleted } }

    func page(limit: Int, after: String?) throws -> RelayProjectNoteListResponse {
        if let failure { throw failure }
        let all = notes
        let start = after.flatMap(Int.init) ?? 0
        let end = min(all.count, start + limit)
        return RelayProjectNoteListResponse(
            notes: all[start..<end].map(\.card), artifactCommit: "c", limit: limit, hasMore: end < all.count,
            nextCursor: end < all.count ? String(end) : nil, totalCount: all.count, sync: Self.sync)
    }

    func response(_ card: RelayProjectNoteCard) throws -> RelayProjectNoteResponse {
        if let failure { throw failure }
        guard let note = notes.first(where: { $0.id == card.artifactID }) else {
            throw OrchestratorClientError.badStatus(422, #"{"error":"No unique global note at /secret/path"}"#)
        }
        return RelayProjectNoteResponse(
            note: RelayProjectNoteUpdate(
                identity: RelayProjectNoteIdentity(noteID: card.noteID, artifactID: note.id, projectID: "global-notes",
                                                   createdAt: note.createdAt, captureStartedAt: note.createdAt),
                capturedAt: note.createdAt, recordingState: note.state, checkpointReason: .complete,
                segments: note.segments.enumerated().map {
                    RelayProjectNoteSegment(segmentID: "s\($0.offset)", capturedAt: note.createdAt, text: $0.element)
                },
                captureEndedAt: note.createdAt),
            markdownBase64: Data(note.markdown.utf8).base64EncodedString(), materialized: true, artifactCommit: "c",
            reference: card.reference, idempotent: true, sync: Self.sync)
    }

    func delete(_ card: RelayProjectNoteCard) throws {
        if let failure { throw failure }
        lock.withLock {
            stored.removeAll { $0.id == card.artifactID }
            storedDeleted.append(card.noteID)
        }
    }

    func feed(answer: @escaping (RelayProjectNoteCard, [NoteChatMessage]) async throws -> String = { _, _ in "Yes." })
        -> RelayRemoteNotesFeed {
        RelayRemoteNotesFeed(fetchPage: { try self.page(limit: $0, after: $1) }, fetchNote: { try self.response($0) },
                             deleteNote: { try self.delete($0) }, answer: answer)
    }
}

final class RelayRemoteNotesFeedTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/tmp/rsn-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func command(_ action: NotesAction, _ note: String? = nil, format: NoteTextFormat? = nil,
                         _ messages: [NoteTurn]? = nil) -> NotesCommand {
        NotesCommand(clientId: UUID().uuidString.lowercased(), action: action, noteId: note, format: format, messages: messages)
    }

    private let question = [NoteTurn(role: .user, text: "Who owns it?")]

    // MARK: The list

    @MainActor
    func testTheListIsTheNotetakerTabsInItsOrder() async throws {
        var notes = (1...130).map { NotesLibrary.Note(number: $0, title: "Note \($0)") }
        notes[4].createdAt = "2026-12-26T09:00:00Z"
        notes[9].createdAt = "2026-12-01T09:00:00Z"
        notes[129] = .init(number: 130, title: nil, summary: nil, state: .recording, duration: nil, metadataState: "pending")
        let library = NotesLibrary(notes)
        let state = await library.feed().list()

        let model = ProgramBoardViewModel()
        model.setNoteFetcher { _ in
            await ProgramBoardOverlayController.fetchProjectNotes(
                repoPaths: [GlobalNoteStore.repositoryPath], scopeTokenProvider: { _ in nil },
                fetchPage: { try library.page(limit: $2, after: $3) })
        }
        await model.refreshNotes()
        XCTAssertEqual(state.notes.map(\.code), model.visibleNotes.map(\.code))
        XCTAssertEqual(state.notes.map(\.title), model.visibleNotes.map(\.title))
        XCTAssertEqual(state.notes.count, 130)
        XCTAssertNil(state.error)
        XCTAssertNil(state.truncated)
        XCTAssertEqual(state.notes[0], NoteEntry(id: "note-5", code: "N5", title: "Note 5", startedAt: "2026-12-26T09:00:00Z",
                                                 durationSeconds: 1920, recordingState: .completed))
        XCTAssertEqual(state.notes[1], NoteEntry(id: "note-130", code: "N130", title: "Meeting transcript",
                                                 startedAt: "2026-12-25T09:00:00Z", recordingState: .recording,
                                                 status: "Preparing title and summary…"))

        let line = String(decoding: try FrameCodec.encode(.notesState(state)), as: UTF8.self).lowercased()
        for secret in ["secret", "summary\"", "transcript.", "path"] { XCTAssertFalse(line.contains(secret), secret) }
    }

    func testAListTooLongForAFrameDropsTheOldestAndSaysSo() async throws {
        let library = NotesLibrary((1...900).map { .init(number: $0, title: String(repeating: "é", count: 200)) })
        let state = await library.feed().list()
        XCTAssertEqual(state.truncated, true)
        XCTAssertEqual(state.notes.first?.code, "N900")
        XCTAssertGreaterThan(state.notes.count, 100)
        XCTAssertLessThanOrEqual(try FrameCodec.encode(.notesState(state)).count, RelayRemoteNotesFeed.frameBudget)
    }

    /// RR-585's rule: an error only until there has been one good list.
    func testAFailedReadIsAnErrorFirstAndAStaleListAfterAGoodOne() async {
        let library = NotesLibrary([.init(number: 1)])
        let feed = library.feed()
        let failures: [(Error, String)] = [
            (URLError(.cannotConnectToHost), RelayRemoteNotesFeed.daemonDown),
            (URLError(.timedOut), RelayRemoteNotesFeed.timedOut),
            (OrchestratorClientError.badStatus(500, #"{"error":"locked: /Users/me/notes"}"#), RelayRemoteNotesFeed.unreadable),
        ]
        for (failure, message) in failures {
            library.failure = failure
            let state = await feed.list()
            XCTAssertEqual(state, NotesState(notes: [], error: message))
        }
        library.failure = nil
        let good = await feed.list()
        library.failure = URLError(.cannotConnectToHost)
        let stale = await feed.list()
        XCTAssertEqual(stale, NotesState(notes: good.notes, stale: true))
    }

    func testAHungServiceTimesOut() async {
        var feed = NotesLibrary([]).feed()
        feed.fetchPage = { _, _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            throw URLError(.cannotConnectToHost)
        }
        feed.timeout = 0.1
        let state = await feed.list()
        XCTAssertEqual(state.error, RelayRemoteNotesFeed.timedOut)
        let detail = await feed.detail(command(.get, "note-1"))
        XCTAssertEqual(detail.error, RelayRemoteNotesFeed.timedOut)
        let deleted = await feed.delete(command(.delete, "note-1"))
        XCTAssertEqual(deleted.error, RelayRemoteNotesFeed.timedOut)
        XCTAssertFalse(deleted.deleted)
    }

    // MARK: One note

    func testDetailCarriesTheSummaryAndWhatCanBeCopied() async {
        let library = NotesLibrary([.init(number: 1), .init(number: 2, summary: nil, segments: [])])
        let get = command(.get, "note-1")
        let detail = await library.feed().detail(get)
        XCTAssertEqual(detail, NoteDetail(clientId: get.clientId, noteId: "note-1", summary: "Secret summary",
                                          hasMarkdown: true, hasTranscript: true))
        let empty = await library.feed().detail(command(.get, "note-2"))
        XCTAssertNil(empty.summary)
        XCTAssertEqual(empty.hasTranscript, false)
        guard case .failed(let text) = await library.feed().text(command(.text, "note-2", format: .transcript)) else {
            return XCTFail("nothing to copy")
        }
        XCTAssertEqual(text.error, RelayRemoteNotesFeed.noTranscript)
    }

    func testAMissingNoteIsSaidToBeGone() async {
        let library = NotesLibrary([.init(number: 1)])
        // Gone from the list, and gone between the list and the read.
        var racing = library.feed()
        racing.fetchNote = { _ in throw OrchestratorClientError.badStatus(422, #"{"error":"none at /secret"}"#) }
        for (feed, id) in [(library.feed(), "note-9"), (racing, "note-1")] {
            let detail = await feed.detail(command(.get, id))
            XCTAssertEqual(detail.error, RelayRemoteNotesFeed.unknownNote)
            guard case .failed(let text) = await feed.text(command(.text, id, format: .markdown)) else {
                return XCTFail("no such note")
            }
            XCTAssertEqual(text.error, RelayRemoteNotesFeed.unknownNote)
        }
        let answer = await library.feed().ask(command(.ask, "note-9", question))
        XCTAssertEqual(answer.error, RelayRemoteNotesFeed.unknownNote)
        library.failure = URLError(.cannotConnectToHost)
        let down = await library.feed().detail(command(.get, "note-1"))
        XCTAssertEqual(down.error, RelayRemoteNotesFeed.daemonDown)
    }

    func testDeleteRemovesASavedNoteAndRefusesOneStillRecording() async {
        let library = NotesLibrary([.init(number: 1), .init(number: 2, state: .recording), .init(number: 3, state: .paused)])
        let feed = library.feed()
        _ = await feed.list()
        for id in ["note-2", "note-3"] {
            let refused = await feed.delete(command(.delete, id))
            XCTAssertFalse(refused.deleted)
            XCTAssertEqual(refused.error, RelayRemoteNotesFeed.stillRecording)
        }
        let delete = command(.delete, "note-1")
        for _ in 0..<2 {  // the second is a retry after a lost answer
            let deleted = await feed.delete(delete)
            XCTAssertEqual(deleted, NoteDeleted(clientId: delete.clientId, noteId: "note-1", deleted: true))
        }
        XCTAssertEqual(library.deleted, ["RR-N1"])
        library.failure = URLError(.cannotConnectToHost)
        let stale = await feed.list()
        XCTAssertEqual(stale.notes.map(\.id), ["note-3", "note-2"], "a stale list does not bring it back")

        var failing = NotesLibrary([.init(number: 1)]).feed()
        failing.deleteNote = { _ in throw OrchestratorClientError.badStatus(500, #"{"error":"disk full at /secret"}"#) }
        let failed = await failing.delete(command(.delete, "note-1"))
        XCTAssertEqual(failed.error, RelayRemoteNotesFeed.notDeleted)
        XCTAssertFalse(failed.deleted)
    }

    func testAskSendsTheConversationAboutThatNote() async {
        let library = NotesLibrary([.init(number: 1), .init(number: 2)])
        let asked = LockedList()
        let feed = library.feed { card, messages in
            asked.append(([card.noteID] + messages.map { "\($0.role.rawValue): \($0.text)" }).joined(separator: "\n"))
            return " Alice.\n"
        }
        let ask = command(.ask, "note-2", [NoteTurn(role: .user, text: "What?"), NoteTurn(role: .assistant, text: "A plan.")] + question)
        let answer = await feed.ask(ask)
        XCTAssertEqual(answer, NoteAnswer(clientId: ask.clientId, noteId: "note-2", text: "Alice."))
        XCTAssertEqual(asked.items, ["RR-N2\nuser: What?\nassistant: A plan.\nuser: Who owns it?"])
    }

    func testAQuestionWithNoAnswerSaysWhyInTheMacsOwnWords() async throws {
        let library = NotesLibrary([.init(number: 1)])
        func body(_ code: String) -> String { #"{"error":"failed in /secret/path","error_code":"\#(code)"}"# }
        let failures: [(Error, String)] = [
            (OrchestratorClientError.badStatus(504, body("timeout")), RelayRemoteNotesFeed.noAnswerInTime),
            (OrchestratorClientError.badStatus(503, body("subscription_unverified")), RelayRemoteNotesFeed.notSignedIn),
            (OrchestratorClientError.badStatus(503, body("cli_unavailable")), RelayRemoteNotesFeed.noProvider),
            (OrchestratorClientError.badStatus(502, body("provider_failed")), RelayRemoteNotesFeed.noAnswer),
            (OrchestratorClientError.badStatus(422, "{}"), RelayRemoteNotesFeed.unknownNote),
            (URLError(.timedOut), RelayRemoteNotesFeed.noAnswerInTime),
            (URLError(.cannotConnectToHost), RelayRemoteNotesFeed.daemonDown),
        ]
        for (failure, message) in failures {
            let answer = await library.feed { _, _ in throw failure }.ask(command(.ask, "note-1", question))
            XCTAssertEqual(answer.error, message)
            XCTAssertNil(answer.text)
        }
        var hung = library.feed { _, _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return "Late."
        }
        hung.askTimeout = 0.1
        let late = await hung.ask(command(.ask, "note-1", question))
        XCTAssertEqual(late.error, RelayRemoteNotesFeed.noAnswerInTime)
        let empty = await library.feed { _, _ in " \n" }.ask(command(.ask, "note-1", question))
        XCTAssertEqual(empty.error, RelayRemoteNotesFeed.noAnswer)
        let long = await library.feed().ask(command(.ask, "note-1", [NoteTurn(role: .user, text: String(repeating: "x", count: 8001))]))
        XCTAssertEqual(long.error, RelayRemoteNotesFeed.questionTooLong)

        let endless = await library.feed { _, _ in String(repeating: "\"é", count: 60_000) }.ask(command(.ask, "note-1", question))
        XCTAssertEqual(endless.truncated, true, "an answer over a frame is cut and says so")
        XCTAssertGreaterThan(endless.text?.utf8.count ?? 0, 30_000)
        XCTAssertNoThrow(try FrameCodec.encode(.noteAnswer(endless)))
    }

    // MARK: Over the socket

    private func server(_ feed: RelayRemoteNotesFeed?) throws -> RelaySessionControlServer {
        let control = RelaySessionControl(host: RelaySessionControlHost(
            projects: { [] }, snapshot: { .init() }, start: { _, _ in false }, stop: {}, message: { nil }))
        let server = RelaySessionControlServer(
            control: control, notes: feed, path: directory.appendingPathComponent("c.sock").path,
            bridgePath: directory.appendingPathComponent("b.sock").path, tickInterval: 0.05, notesInterval: 0.2)
        try server.start()
        return server
    }

    private func phone(_ id: String = "phone-1") async throws -> PhoneClient {
        let phone = try PhoneClient(path: directory.appendingPathComponent("c.sock").path)
        phone.send(raw: #"{"device_id":"\#(id)","type":"identify"}"#)
        guard case .sessionState(let state) = try await phone.next({ $0.typeName == "session_state" }) else { return phone }
        XCTAssertEqual(state.notes, true, "the phone can tell this Mac has notes")
        return phone
    }

    private func nextNotes(_ phone: PhoneClient, timeout: Double = 5) async throws -> NotesState {
        guard case .notesState(let state) = try await phone.next(timeout: timeout, { $0.typeName == "notes_state" }) else {
            throw POSIXError(.EINVAL)
        }
        return state
    }

    private func assertNoFrame(_ type: String, _ phone: PhoneClient, _ reason: String) async {
        do {
            _ = try await phone.next(timeout: 0.7) { $0.typeName == type }
            XCTFail(reason)
        } catch {}
    }

    func testASubscribedPhoneGetsOneListForEachChange() async throws {
        let library = NotesLibrary([.init(number: 1)])
        let server = try server(library.feed())
        defer { server.stop() }
        let phone = try await phone()
        let other = try await self.phone("phone-2")
        phone.send(.notesCommand(command(.list)))
        let first = try await nextNotes(phone)
        XCTAssertEqual(first.notes.map(\.code), ["N1"])
        await assertNoFrame("notes_state", phone, "nothing changed")

        library.notes.append(.init(number: 2))
        let added = try await nextNotes(phone)
        XCTAssertEqual(added.notes.map(\.code), ["N2", "N1"])
        await assertNoFrame("notes_state", phone, "one list for one change")

        library.notes[0].title = "Renamed"
        let renamed = try await nextNotes(phone)
        XCTAssertEqual(renamed.notes.last?.title, "Renamed")
        await assertNoFrame("notes_state", phone, "one list for one change")

        let delete = command(.delete, "note-1")
        phone.send(.notesCommand(delete))
        let result = try await phone.next { $0.typeName == "note_deleted" }
        XCTAssertEqual(result, .noteDeleted(NoteDeleted(clientId: delete.clientId, noteId: "note-1", deleted: true)))
        let shorter = try await nextNotes(phone)
        XCTAssertEqual(shorter.notes.map(\.code), ["N2"])
        await assertNoFrame("notes_state", phone, "one list for one change")
        await assertNoFrame("notes_state", other, "a phone that never asked is sent nothing")
    }

    func testAListIsAnsweredWhileAQuestionWaits() async throws {
        let library = NotesLibrary([.init(number: 1)])
        let gate = LockedList()
        let server = try server(library.feed { _, _ in
            while gate.items.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
            return "Alice."
        })
        defer { server.stop() }
        let phone = try await phone()
        let other = try await self.phone("phone-2")
        let ask = command(.ask, "note-1", question)
        phone.send(.notesCommand(ask))
        phone.send(.notesCommand(command(.list)))
        // `next` skips other frames, so an early answer would be missed below.
        _ = try await nextNotes(phone)
        gate.append("open")
        let answer = try await phone.next { $0.typeName == "note_answer" }
        XCTAssertEqual(answer, .noteAnswer(NoteAnswer(clientId: ask.clientId, noteId: "note-1", text: "Alice.")))
        await assertNoFrame("note_answer", other, "an answer goes only to the phone that asked")
    }

    /// Both texts of a long meeting arrive as the Mac copies them, a window of
    /// parts at a time, and only on the connection that asked.
    @MainActor
    func testLongTextsArriveWholeAsTheMacCopiesThem() async throws {
        let note = NotesLibrary.Note(number: 1, segments: ["", String(repeating: "\"é\\☕\n", count: 30_000), "The end."])
        let library = NotesLibrary([note])
        let server = try server(library.feed())
        defer { server.stop() }
        let phone = try await phone()
        let other = try await self.phone("phone-2")

        let item = ProgramBoardNoteItem(card: note.card, projectName: "", projectPath: "", sync: NotesLibrary.sync)
        let model = ProgramBoardViewModel()
        model.beginNoteDetail(item)
        model.finishNoteDetail(try library.response(note.card), for: item)
        let mac = try XCTUnwrap(model.selectedNoteDetail)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        for format in [NoteTextFormat.markdown, .transcript] {
            XCTAssertTrue(format == .markdown ? mac.copyNote(to: pasteboard) : mac.copyTranscript(to: pasteboard))
            let copied = try XCTUnwrap(pasteboard.string(forType: .string))
            XCTAssertGreaterThan(copied.utf8.count, 200 * 1024)

            let ask = command(.text, "note-1", format: format)
            phone.send(.notesCommand(ask))
            var bytes = Data()
            var sha256 = ""
            var next = 0
            var parts = Int.max
            while next < parts {
                guard case .noteText(let text) = try await phone.next({ $0.typeName == "note_text" }) else { return }
                XCTAssertEqual(text.part, next)
                XCTAssertEqual(text.clientId, ask.clientId)
                if next == RelayRemoteProtocol.mediaWindow - 1, bytes.count < RelayRemoteProtocol.mediaChunkBytes * 4 {
                    await assertNoFrame("note_text", phone, "more than the window was sent unacknowledged")
                    other.send(.mediaAck(MediaAck(mediaId: ask.clientId, received: false, nextPart: 0)))
                    await assertNoFrame("note_text", other, "another phone cannot pull it")
                }
                bytes += try XCTUnwrap(Data(base64Encoded: text.data ?? ""))
                sha256 = text.sha256 ?? ""
                parts = text.parts ?? 0
                next += 1
                if next >= RelayRemoteProtocol.mediaWindow, next < parts {
                    phone.send(.mediaAck(MediaAck(mediaId: ask.clientId, received: false, nextPart: next)))
                }
            }
            phone.send(.mediaAck(MediaAck(mediaId: ask.clientId, received: true)))
            XCTAssertEqual(NoteTextTransfer.text(from: bytes, sha256: sha256), copied)
        }
    }

    func testAMacWithoutTheFeedAndABadCommandAreAnswered() async throws {
        let server = try server(nil)
        defer { server.stop() }
        let phone = try await phone()
        phone.send(.notesCommand(command(.list)))
        let state = try await nextNotes(phone)
        XCTAssertEqual(state.error, RelayRemoteNotesFeed.unavailable)
        phone.send(.notesCommand(command(.ask, "note-1", question)))
        guard case .noteAnswer(let answer) = try await phone.next({ $0.typeName == "note_answer" }) else { return }
        XCTAssertEqual(answer.error, RelayRemoteNotesFeed.unavailable)
        phone.send(raw: #"{"type":"notes_command","client_id":"3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10","action":"get"}"#)
        guard case .error(let error) = try await phone.next({ $0.typeName == "error" }) else { return }
        XCTAssertEqual(error.code, "invalid_field")
    }
}
