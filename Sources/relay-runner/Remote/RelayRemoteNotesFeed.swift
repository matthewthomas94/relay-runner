import Foundation
import RelayRemoteProtocol

/// The notes library for the phone (RR-669): the one the Mac's Notetaker tab
/// shows, read, copied, deleted and asked about through the same calls
/// (docs/specs/relay-remote.md, "Notes"). The list carries no summary,
/// transcript or path; those of one note go only to the phone that asked.
/// Every failure is a sentence of this file's own, never the daemon's text,
/// which can name a path.
struct RelayRemoteNotesFeed {
    static let unavailable = "Notes are not available from the phone on this Mac."
    static let daemonDown = "Relay Runner's notes service is not running on this Mac."
    static let timedOut = "The Mac's notes service did not answer in time."
    static let unreadable = "Your notes could not be read on this Mac right now."
    static let unknownNote = "That note no longer exists."
    static let noMarkdown = "That note has no text to copy yet."
    static let noTranscript = "That note has no transcript yet."
    static let stillRecording = "Stop and save this note before deleting it."
    static let notDeleted = "That note could not be deleted. Please try again."
    static let questionTooLong = "That question is too long. Shorten it and ask again."
    static let noAnswerInTime = "No answer arrived in time. Try again."
    static let noAnswer = "Your Mac couldn't get an answer. Try again."
    static let notSignedIn = "Claude is not signed in with a subscription on this Mac. Sign in inside Relay Runner, then ask again."
    static let noProvider = "The Claude or Codex CLI is not available on this Mac. Check Relay Runner's Settings, then ask again."

    /// Titles are cut to this many characters.
    static let titleLimit = 120
    /// The list stays well inside `RelayRemoteProtocol.maxLineBytes`.
    static let frameBudget = 60 * 1024
    /// The longest question the daemon's chat takes.
    static let questionLimit = 8000

    /// One page of the global library: limit and cursor.
    var fetchPage: (Int, String?) async throws -> RelayProjectNoteListResponse
    var fetchNote: (RelayProjectNoteCard) async throws -> RelayProjectNoteResponse
    var deleteNote: (RelayProjectNoteCard) async throws -> Void
    var answer: (RelayProjectNoteCard, [NoteChatMessage]) async throws -> String
    var timeout: TimeInterval = 8
    var deleteTimeout: TimeInterval = 30
    /// The daemon stops the provider itself after 120 seconds.
    var askTimeout: TimeInterval = 140
    private let lastGood = LastGood()

    /// The last list read without an error, shared by every copy of this feed.
    private final class LastGood: @unchecked Sendable {
        private let lock = NSLock()
        private var state: NotesState?

        var value: NotesState? {
            get { lock.withLock { state } }
            set { lock.withLock { state = newValue } }
        }

        func remove(_ id: String) {
            lock.withLock { state?.notes.removeAll { $0.id == id } }
        }
    }

    init(fetchPage: @escaping (Int, String?) async throws -> RelayProjectNoteListResponse,
         fetchNote: @escaping (RelayProjectNoteCard) async throws -> RelayProjectNoteResponse,
         deleteNote: @escaping (RelayProjectNoteCard) async throws -> Void,
         answer: @escaping (RelayProjectNoteCard, [NoteChatMessage]) async throws -> String) {
        self.fetchPage = fetchPage
        self.fetchNote = fetchNote
        self.deleteNote = deleteNote
        self.answer = answer
    }

    static func live() -> RelayRemoteNotesFeed {
        let library = GlobalNoteStore.repositoryPath
        return RelayRemoteNotesFeed(
            fetchPage: { limit, after in
                try await OrchestratorClient.fetchProjectNotes(
                    repoPath: library, projectScopeToken: nil, limit: limit, after: after)
            },
            fetchNote: { try await OrchestratorClient.fetchProjectNote($0.noteID, repoPath: library, projectScopeToken: nil) },
            deleteNote: {
                try await OrchestratorClient.deleteProjectNote(
                    $0.noteID, artifactID: $0.artifactID, repoPath: library, projectScopeToken: nil)
            },
            answer: {
                try await OrchestratorClient.chatAboutNotes(
                    note: $0.noteID, messages: $1, repoPath: library, projectScopeToken: nil).reply
            }
        )
    }

    // MARK: The list

    /// The library as the Notetaker tab lists it. Never throws and never waits
    /// longer than `timeout`. After one good read, a failed one sends that
    /// list again marked `stale`.
    func list() async -> NotesState {
        do {
            let state = Self.state(try await notes())
            lastGood.value = state
            return state
        } catch {
            if var last = lastGood.value {
                last.stale = true
                return last
            }
            return NotesState(notes: [], error: Self.message(for: error))
        }
    }

    static func state(_ items: [ProgramBoardNoteItem]) -> NotesState {
        var state = NotesState(notes: items.map { item in
            NoteEntry(id: item.card.artifactID, code: item.code, title: String(item.title.prefix(titleLimit)),
                      startedAt: item.card.createdAt, durationSeconds: item.card.durationSeconds,
                      recordingState: NoteRecordingState(item.card.recordingState),
                      status: item.card.metadata?.statusLabel)
        })
        // A list past the line limit does not encode at all.
        while (try? FrameCodec.encode(.notesState(state)).count).map({ $0 > frameBudget }) ?? !state.notes.isEmpty {
            state.notes.removeLast(max(1, state.notes.count / 20))
            state.truncated = true
        }
        return state
    }

    /// Every note, in the Notetaker tab's order.
    private func notes() async throws -> [ProgramBoardNoteItem] {
        let fetchPage = fetchPage
        return try await RelayRemoteWorkspaceFeed.withTimeout(timeout) {
            var failure: Error?
            let result = await ProgramBoardOverlayController.fetchProjectNotes(
                repoPaths: [GlobalNoteStore.repositoryPath], scopeTokenProvider: { _ in nil },
                fetchPage: { _, _, limit, after in
                    do {
                        return try await fetchPage(limit, after)
                    } catch {
                        failure = error
                        throw error
                    }
                })
            if result.errorMessage != nil { throw failure ?? Unreadable() }
            return result.notes.sorted(by: ProgramBoardNoteItem.newestFirst)
        }
    }

    // MARK: One note

    private struct Unreadable: Error {}
    private struct Gone: Error {}

    private func card(_ id: String) async throws -> RelayProjectNoteCard {
        guard let item = try await notes().first(where: { $0.card.artifactID == id }) else { throw Gone() }
        return item.card
    }

    /// The note as the Mac shows it once it is open.
    private func open(_ id: String) async throws -> ProgramBoardNoteDetail {
        let card = try await card(id)
        let fetchNote = fetchNote
        do {
            let response = try await RelayRemoteWorkspaceFeed.withTimeout(timeout) { try await fetchNote(card) }
            let item = ProgramBoardNoteItem(card: card, projectName: "", projectPath: "", sync: response.sync)
            return ProgramBoardNoteDetail(item: item, response: response)
        } catch OrchestratorClientError.badStatus(422, _) {
            // It was deleted since the list was read.
            throw Gone()
        }
    }

    func detail(_ command: NotesCommand) async -> NoteDetail {
        let id = command.noteId ?? ""
        do {
            let note = try await open(id)
            return NoteDetail(clientId: command.clientId, noteId: id, summary: note.item.card.metadata?.summary,
                              hasMarkdown: note.canCopyNote, hasTranscript: note.canCopyTranscript)
        } catch {
            return NoteDetail(clientId: command.clientId, noteId: id, error: Self.message(for: error))
        }
    }

    enum Text {
        case transfer(NoteTextTransfer)
        case failed(NoteText)
    }

    /// Exactly what the Mac's Copy note or Copy transcript puts on the clipboard.
    func text(_ command: NotesCommand) async -> Text {
        let id = command.noteId ?? ""
        let format = command.format ?? .markdown
        func failed(_ message: String) -> Text {
            .failed(NoteText(clientId: command.clientId, noteId: id, format: format, error: message))
        }
        do {
            let note = try await open(id)
            let text: String?
            switch format {
            case .markdown: text = note.canCopyNote ? note.markdown : nil
            case .transcript: text = note.canCopyTranscript ? note.transcript : nil
            }
            guard let text else { return failed(format == .markdown ? Self.noMarkdown : Self.noTranscript) }
            return .transfer(NoteTextTransfer(command: command, format: format, text: text))
        } catch {
            return failed(Self.message(for: error))
        }
    }

    /// Deletes a saved note. One that is already gone counts as deleted, as
    /// the daemon counts it, so a retry after a lost answer succeeds.
    func delete(_ command: NotesCommand) async -> NoteDeleted {
        let id = command.noteId ?? ""
        func refused(_ message: String) -> NoteDeleted {
            NoteDeleted(clientId: command.clientId, noteId: id, deleted: false, error: message)
        }
        do {
            let card = try await card(id)
            guard card.recordingState == .completed else { return refused(Self.stillRecording) }
            let deleteNote = deleteNote
            try await RelayRemoteWorkspaceFeed.withTimeout(deleteTimeout) { try await deleteNote(card) }
        } catch is Gone {
        } catch OrchestratorClientError.badStatus {
            return refused(Self.notDeleted)
        } catch {
            return refused(Self.message(for: error))
        }
        lastGood.remove(id)
        return NoteDeleted(clientId: command.clientId, noteId: id, deleted: true)
    }

    func ask(_ command: NotesCommand) async -> NoteAnswer {
        let id = command.noteId ?? ""
        func failed(_ message: String) -> NoteAnswer {
            NoteAnswer(clientId: command.clientId, noteId: id, error: message)
        }
        let messages = (command.messages ?? []).map {
            NoteChatMessage(role: $0.role == .user ? .user : .assistant, text: $0.text)
        }
        guard (messages.last?.text.unicodeScalars.count ?? 0) <= Self.questionLimit else { return failed(Self.questionTooLong) }
        let card: RelayProjectNoteCard
        do {
            card = try await self.card(id)
        } catch {
            return failed(Self.message(for: error))
        }
        do {
            let answer = answer
            let reply = try await RelayRemoteWorkspaceFeed.withTimeout(askTimeout) { try await answer(card, messages) }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reply.isEmpty else { return failed(Self.noAnswer) }
            return Self.fitting(NoteAnswer(clientId: command.clientId, noteId: id, text: reply))
        } catch {
            return failed(Self.askMessage(for: error))
        }
    }

    /// The answer, cut and marked `truncated` when it is longer than a frame.
    private static func fitting(_ answer: NoteAnswer) -> NoteAnswer {
        var answer = answer
        let text = answer.text ?? ""
        var limit = RelayRemoteProtocol.maxLineBytes
        while (try? FrameCodec.encode(.noteAnswer(answer))) == nil, limit > 0 {
            limit -= 2048
            answer.text = RelayRemoteWorkspaceFeed.cap(text, bytes: limit).0
            answer.truncated = true
        }
        return answer
    }

    // MARK: Failure

    static func message(for error: Error) -> String {
        if error is Gone { return unknownNote }
        if error is RelayRemoteWorkspaceFeed.TimedOut || (error as? URLError)?.code == .timedOut { return timedOut }
        if OrchestratorClient.isTransientDaemonConnectionError(error) { return daemonDown }
        return unreadable
    }

    /// Why a question got no answer, from the chat route's status and
    /// `error_code`, never its text.
    static func askMessage(for error: Error) -> String {
        guard case OrchestratorClientError.badStatus(let status, let body) = error else {
            let message = message(for: error)
            return message == timedOut ? noAnswerInTime : message == daemonDown ? daemonDown : noAnswer
        }
        if status == 422 { return unknownNote }
        let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        switch object?["error_code"] as? String {
        case "timeout": return noAnswerInTime
        case "subscription_unverified": return notSignedIn
        case "cli_unavailable", "provider_unavailable", "model_unavailable": return noProvider
        default: return noAnswer
        }
    }
}

private extension NoteRecordingState {
    init(_ state: RelayProjectNoteRecordingState) {
        switch state {
        case .recording: self = .recording
        case .paused: self = .paused
        case .completed: self = .completed
        }
    }
}
