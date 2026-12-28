import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import UIKit

/// What the open note asks of the Mac: the session's calls about one note
/// (RR-669), or a sample's. Each throws a `NotesFailure`.
struct NotesService {
    var detail: (String) async throws -> NoteDetail
    var text: (String, NoteTextFormat) async throws -> String
    var delete: (String) async throws -> Void
    var ask: (String, [NoteTurn]) async throws -> NoteAnswer

    @MainActor
    static func live(_ session: RemoteSession) -> NotesService {
        NotesService(detail: { try await session.noteDetail($0) },
                     text: { try await session.noteText($0, format: $1) },
                     delete: { try await session.deleteNote($0) },
                     ask: { try await session.askNote($0, messages: $1) })
    }
}

/// RR-670: the note open over the Notetaker tab, what is being done with it,
/// and one conversation per note for the life of the app, as on the Mac
/// (`NoteChatModel`). Nothing here is stored.
@MainActor
@Observable
final class NotesModel {
    struct Message: Identifiable, Equatable {
        let id = UUID()
        let role: NoteTurnRole
        let text: String
        let date: Date
        /// The answer was too long for one frame, so the Mac cut it.
        var isCut = false
    }

    struct Conversation: Equatable {
        var messages: [Message] = []
        var draft = ""
        /// When the question now waiting for its answer was sent.
        var pendingSince: Date?
        /// Why the last question got no answer; the question stays in `messages`.
        var failure: String?

        var isPending: Bool { pendingSince != nil }
        var canSend: Bool { !isPending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var canRetry: Bool { !isPending && failure != nil }
    }

    enum CopyPhase: Equatable { case fetching, copied }

    @ObservationIgnored var service: NotesService?
    @ObservationIgnored private let pasteboard: UIPasteboard
    @ObservationIgnored private let now: () -> Date

    /// The open note. It stays set while the sheet leaves, so it keeps its text.
    private(set) var shown: NoteEntry?
    private(set) var isOpen = false
    private(set) var detail: NoteDetail?
    /// Why `detail` could not be read.
    private(set) var detailFailure: String?
    private(set) var copies: [NoteTextFormat: CopyPhase] = [:]
    /// Why a copy or a delete of the open note failed.
    private(set) var notice: String?
    private(set) var deleting: Set<String> = []
    /// Notes deleted here, hidden at once: the Mac's shorter list comes a
    /// moment later.
    private(set) var deleted: Set<String> = []
    private(set) var conversations: [String: Conversation] = [:]
    /// Counts the opens, so an answer for an earlier one changes nothing.
    @ObservationIgnored private var opening = 0

    /// How long a copy button says "Copied", as the chat's snippets do.
    static let copiedDuration: Duration = .seconds(1.6)

    init(pasteboard: UIPasteboard = .general, now: @escaping () -> Date = Date.init) {
        self.pasteboard = pasteboard
        self.now = now
    }

    // MARK: Opening

    func open(_ note: NoteEntry) {
        opening += 1
        shown = note
        isOpen = true
        detail = nil
        detailFailure = nil
        copies = [:]
        notice = nil
        load()
    }

    func close() { isOpen = false }

    /// Another Mac, or none: nothing of the last one's notes stays.
    func reset() {
        opening += 1
        service = nil
        isOpen = false
        shown = nil
        detail = nil
        deleting = []
        deleted = []
        conversations = [:]
    }

    /// Reads the open note's summary, again when it changed or the Mac is
    /// back. What is shown stays until the answer.
    @discardableResult
    func load() -> Task<Void, Never>? {
        guard isOpen, let note = shown else { return nil }
        guard let service else {
            detailFailure = NotesFailure.offline.message
            return nil
        }
        detailFailure = nil
        let opening = opening
        return Task {
            do {
                let answer = try await service.detail(note.id)
                if opening == self.opening { detail = answer }
            } catch {
                if opening == self.opening, detail == nil { detailFailure = Self.message(error) }
            }
        }
    }

    // MARK: Copy and delete

    /// Puts the whole Markdown or transcript on the clipboard, as the Mac does.
    @discardableResult
    func copy(_ format: NoteTextFormat) -> Task<Void, Never>? {
        guard let note = shown, let service, copies[format] != .fetching else { return nil }
        copies[format] = .fetching
        notice = nil
        let opening = opening
        return Task {
            do {
                let text = try await service.text(note.id, format)
                // Closed, or another note since: the clipboard is left alone.
                guard opening == self.opening, isOpen else { return }
                SnippetBubble.copy(text, to: pasteboard)
                RelayHaptics.tap()
                AccessibilityNotification.Announcement("Copied").post()
                copies[format] = .copied
                try? await Task.sleep(for: Self.copiedDuration)
                if opening == self.opening, copies[format] == .copied { copies[format] = nil }
            } catch {
                guard opening == self.opening else { return }
                copies[format] = nil
                fail(error)
            }
        }
    }

    /// Deletes the open note on the Mac; then the sheet closes and the note
    /// leaves the list.
    @discardableResult
    func delete() -> Task<Void, Never>? {
        guard let note = shown, let service, !deleting.contains(note.id) else { return nil }
        deleting.insert(note.id)
        notice = nil
        return Task {
            defer { deleting.remove(note.id) }
            do {
                try await service.delete(note.id)
                deleted.insert(note.id)
                if shown?.id == note.id { close() }
            } catch {
                if shown?.id == note.id { fail(error) }
            }
        }
    }

    private func fail(_ error: Error) {
        notice = Self.message(error)
        if isOpen { RelayHaptics.failure() }
    }

    // MARK: Asking

    func conversation(_ noteID: String) -> Conversation { conversations[noteID] ?? Conversation() }

    func setDraft(_ draft: String, for noteID: String) {
        conversations[noteID, default: Conversation()].draft = draft
    }

    /// Sends the note's draft: the question shows at once and its answer
    /// under it when it comes. Held while one is on its way.
    @discardableResult
    func ask(_ noteID: String) -> Task<Void, Never>? {
        var conversation = conversation(noteID)
        guard conversation.canSend else { return nil }
        conversation.messages.append(Message(role: .user, text: conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines),
                                             date: now()))
        conversation.draft = ""
        conversations[noteID] = conversation
        return request(noteID)
    }

    /// Asks the failed question again.
    @discardableResult
    func retry(_ noteID: String) -> Task<Void, Never>? {
        guard conversation(noteID).canRetry else { return nil }
        return request(noteID)
    }

    private func request(_ noteID: String) -> Task<Void, Never> {
        conversations[noteID, default: Conversation()].failure = nil
        conversations[noteID]?.pendingSince = now()
        let turns = conversation(noteID).messages.map { NoteTurn(role: $0.role, text: $0.text) }
        let service = service
        return Task {
            do {
                guard let service else { throw NotesFailure.offline }
                let answer = try await service.ask(noteID, turns)
                conversations[noteID]?.messages.append(
                    Message(role: .assistant, text: answer.text ?? "No answer came back.", date: now(),
                            isCut: answer.truncated == true))
            } catch {
                conversations[noteID]?.failure = Self.message(error)
            }
            conversations[noteID]?.pendingSince = nil
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? NotesFailure ?? .noAnswer).message
    }

    #if DEBUG
    /// A sample's conversation, for a screenshot.
    func setSample(_ conversation: Conversation, copies: [NoteTextFormat: CopyPhase] = [:], notice: String? = nil) {
        guard let shown else { return }
        conversations[shown.id] = conversation
        self.copies = copies
        self.notice = notice
    }
    #endif
}
