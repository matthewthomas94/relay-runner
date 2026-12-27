import CryptoKit
import Foundation

// RR-669: the Mac's notes library on the phone (docs/specs/relay-remote.md,
// "Notes"). The Rust twin is in rust/relay-rs/src/remote/protocol.rs.

public enum NotesAction: String, Codable, Sendable {
    /// The library, answered with `notes_state`, and again whenever it changes.
    case list
    /// One note's summary, answered with `note_detail`.
    case get
    /// One note's Markdown or transcript, answered with `note_text` parts.
    case text
    /// Answered with `note_deleted`.
    case delete
    /// A question about one note, answered with `note_answer`.
    case ask
}

/// What a `text` copies: what the Mac's Copy note or Copy transcript does.
public enum NoteTextFormat: String, Codable, Sendable {
    case markdown, transcript
}

public enum NoteTurnRole: String, Codable, Sendable {
    case user, assistant
}

/// One turn of a conversation about a note (not a frame).
public struct NoteTurn: Codable, Equatable, Sendable {
    public var role: NoteTurnRole
    public var text: String

    public init(role: NoteTurnRole, text: String) {
        self.role = role
        self.text = text
    }
}

/// Asks the Mac about its notes library. Every action but `list` names a note
/// by its `id` in `notes_state`, and its answer repeats `client_id`, so
/// several can wait at once.
public struct NotesCommand: Codable, Equatable, Sendable {
    public var clientId: String
    public var action: NotesAction
    public var noteId: String?
    /// `text` only.
    public var format: NoteTextFormat?
    /// `ask` only: the conversation so far, oldest first, ending with the question.
    public var messages: [NoteTurn]?

    public init(clientId: String, action: NotesAction = .list, noteId: String? = nil, format: NoteTextFormat? = nil,
                messages: [NoteTurn]? = nil) {
        self.clientId = clientId
        self.action = action
        self.noteId = noteId
        self.format = format
        self.messages = messages
    }

    /// The field that is missing or wrong for `action`, if one is.
    var invalidField: String? {
        if action != .list, noteId?.isEmpty != false { return "note_id" }
        if action == .text, format == nil { return "format" }
        if action == .ask {
            guard let messages, messages.last?.role == .user, messages.allSatisfy({ !$0.text.isEmpty }) else {
                return "messages"
            }
        }
        return nil
    }
}

public enum NoteRecordingState: String, Codable, Sendable {
    case recording, paused, completed
}

/// A note inside `notes_state.notes` (not a frame). It carries no summary,
/// transcript or path.
public struct NoteEntry: Codable, Equatable, Sendable {
    public var id: String
    /// Its code as the Mac shows it, for example `N19`.
    public var code: String
    public var title: String
    /// ISO 8601, when the note was started.
    public var startedAt: String
    /// From start to end, pauses included; absent while it records, or when
    /// the Mac does not know it.
    public var durationSeconds: Int?
    public var recordingState: NoteRecordingState
    /// The line the Mac shows while the title and summary are being prepared
    /// or could not be.
    public var status: String?

    public init(id: String, code: String, title: String, startedAt: String, durationSeconds: Int? = nil,
                recordingState: NoteRecordingState, status: String? = nil) {
        self.id = id
        self.code = code
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.recordingState = recordingState
        self.status = status
    }
}

/// The notes library, newest first. `error`, `truncated` and `stale` mean
/// what they do in `workspace_state`.
public struct NotesState: Codable, Equatable, Sendable {
    public var notes: [NoteEntry]
    public var error: String?
    public var truncated: Bool?
    public var stale: Bool?

    public init(notes: [NoteEntry], error: String? = nil, truncated: Bool? = nil, stale: Bool? = nil) {
        self.notes = notes
        self.error = error
        self.truncated = truncated
        self.stale = stale
    }
}

/// The answer to `get`: the note's summary, when it has one, and whether
/// there is text to copy; or only an `error`.
public struct NoteDetail: Codable, Equatable, Sendable {
    public var clientId: String
    public var noteId: String
    public var summary: String?
    public var hasMarkdown: Bool?
    public var hasTranscript: Bool?
    public var error: String?

    public init(clientId: String, noteId: String, summary: String? = nil, hasMarkdown: Bool? = nil,
                hasTranscript: Bool? = nil, error: String? = nil) {
        self.clientId = clientId
        self.noteId = noteId
        self.summary = summary
        self.hasMarkdown = hasMarkdown
        self.hasTranscript = hasTranscript
        self.error = error
    }
}

/// The answer to `text`: one part of the text, or only an `error`. The Mac
/// sends the first `mediaWindow` parts at once; the phone acknowledges each
/// with `media_ack`, whose `media_id` is the command's `client_id`, and the
/// Mac sends the next ones as it does.
public struct NoteText: Codable, Equatable, Sendable {
    public var clientId: String
    public var noteId: String
    public var format: NoteTextFormat
    public var part: Int?
    public var parts: Int?
    /// Lowercase hex SHA-256 of the whole text, in every part.
    public var sha256: String?
    /// Base64 of at most `mediaChunkBytes` of the text's UTF-8.
    public var data: String?
    public var error: String?

    public init(clientId: String, noteId: String, format: NoteTextFormat, part: Int? = nil, parts: Int? = nil,
                sha256: String? = nil, data: String? = nil, error: String? = nil) {
        self.clientId = clientId
        self.noteId = noteId
        self.format = format
        self.part = part
        self.parts = parts
        self.sha256 = sha256
        self.data = data
        self.error = error
    }

    var invalidField: String? {
        if error != nil { return part == nil && parts == nil && sha256 == nil && data == nil ? nil : "error" }
        guard let parts, parts > 0 else { return "parts" }
        guard let part, (0..<parts).contains(part) else { return "part" }
        guard let sha256, RelayRemoteProtocol.isSHA256(sha256) else { return "sha256" }
        guard let data, data.utf8.count <= RelayRemoteProtocol.maxAudioDataBytes else { return "data" }
        return nil
    }
}

/// The answer to `delete`. A refusal has `deleted: false` and an `error`.
public struct NoteDeleted: Codable, Equatable, Sendable {
    public var clientId: String
    public var noteId: String
    public var deleted: Bool
    public var error: String?

    public init(clientId: String, noteId: String, deleted: Bool, error: String? = nil) {
        self.clientId = clientId
        self.noteId = noteId
        self.deleted = deleted
        self.error = error
    }
}

/// The answer to `ask`: the reply, or only an `error`. `truncated` is true
/// when the reply was too long for one frame and was cut.
public struct NoteAnswer: Codable, Equatable, Sendable {
    public var clientId: String
    public var noteId: String
    public var text: String?
    public var truncated: Bool?
    public var error: String?

    public init(clientId: String, noteId: String, text: String? = nil, truncated: Bool? = nil, error: String? = nil) {
        self.clientId = clientId
        self.noteId = noteId
        self.text = text
        self.truncated = truncated
        self.error = error
    }
}

/// A note's text cut into the `note_text` parts that answer one command.
public struct NoteTextTransfer: Equatable, Sendable {
    private let command: NotesCommand
    private let format: NoteTextFormat
    private let bytes: Data
    private let sha256: String

    public init(command: NotesCommand, format: NoteTextFormat, text: String) {
        self.command = command
        self.format = format
        bytes = Data(text.utf8)
        sha256 = Self.digest(bytes)
    }

    public var parts: Int {
        max(1, (bytes.count + RelayRemoteProtocol.mediaChunkBytes - 1) / RelayRemoteProtocol.mediaChunkBytes)
    }

    public func frame(part: Int) -> NoteText {
        let size = RelayRemoteProtocol.mediaChunkBytes
        let slice = bytes[part * size..<min(bytes.count, (part + 1) * size)]
        return NoteText(clientId: command.clientId, noteId: command.noteId ?? "", format: format, part: part,
                        parts: parts, sha256: sha256, data: slice.base64EncodedString())
    }

    /// The text whose joined parts are `bytes`; nil when they are not what
    /// the Mac read.
    public static func text(from bytes: Data, sha256: String) -> String? {
        digest(bytes) == sha256 ? String(data: bytes, encoding: .utf8) : nil
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
