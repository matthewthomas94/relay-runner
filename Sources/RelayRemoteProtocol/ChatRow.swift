import CryptoKit
import Foundation

// RR-668: a row of an agent's chat on the Mac, for the phone to show the same
// chat. The Mac turns each of its rows into a `ChatRow` and the phone draws
// it, both with an exhaustive `switch` over `ChatRowKind`: a new kind of row
// does not compile on either side until both handle it.

/// Every kind of row an agent's chat can show. A new kind of row is added
/// here, never as a new frame.
public enum ChatRowKind: String, Codable, CaseIterable, Sendable {
    /// A message of the user's, by where it came from.
    case messageChat = "message_chat"
    case messageVoice = "message_voice"
    case messagePhone = "message_phone"
    case messageTerminal = "message_terminal"
    /// The agent's reply to a turn, or its acknowledgement while the turn runs.
    case reply
    /// A question the agent asked aloud.
    case question
    /// What a command for the CLI itself printed.
    case commandOutput = "command_output"
    /// An image, GIF, video or snippet the agent sent.
    case media
    /// The agent's tool calls in a row of its turn.
    case tools
    case progress, ticket, worker, notice, allowed, denied, answered, compaction
    /// A kind a later Mac added: its text shows as a quiet row.
    case other

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }

    /// The Lucide icon a quiet row draws, the same on both devices; nil for a
    /// kind that is not one, or whose icon this build does not know.
    public var statusIcon: String? {
        switch self {
        case .progress: return "sparkles"
        case .ticket: return "ticket"
        case .worker: return "git-branch"
        case .notice: return "info"
        case .allowed: return "circle-check"
        case .denied: return "circle-x"
        case .answered: return "message-circle"
        case .compaction: return "layers"
        case .messageChat, .messageVoice, .messagePhone, .messageTerminal, .reply, .question, .commandOutput,
             .media, .tools, .other: return nil
        }
    }

    /// Who a message of the user's reads as on the phone; nil for other rows.
    /// The phone's own messages read "You".
    public var sender: String? {
        switch self {
        case .messageChat: return "You · Mac"
        case .messageVoice: return "You · voice"
        case .messagePhone: return "You · phone"
        case .messageTerminal: return "You · terminal"
        case .reply, .question, .commandOutput, .media, .tools, .progress, .ticket, .worker, .notice, .allowed,
             .denied, .answered, .compaction, .other: return nil
        }
    }
}

/// What a `media` row shows (not a frame). The file itself comes as a `media`
/// item with the same id.
public struct ChatRowMedia: Codable, Equatable, Sendable {
    public var id: String
    public var kind: MediaKind
    public var filename: String
    /// The caption of an image, GIF or video; the title of a snippet.
    public var caption: String?
    public var language: String?
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?

    public init(id: String, kind: MediaKind, filename: String, caption: String? = nil, language: String? = nil,
                width: Int? = nil, height: Int? = nil, durationMs: Int? = nil) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.caption = caption
        self.language = language
        self.width = width
        self.height = height
        self.durationMs = durationMs
    }
}

/// One row of an agent's chat as the Mac shows it.
public struct ChatRow: Codable, Equatable, Sendable {
    /// The Mac row's id; a row sent again replaces the phone's by it.
    public var id: String
    public var kind: ChatRowKind
    /// Seconds since 1970.
    public var date: Double
    /// Markdown for a reply; a command's output as a fenced block.
    public var text: String
    /// The Relay command the row belongs to. It starts again with each bridge.
    public var commandSeq: Int?
    /// `text` is still only the acknowledgement of a voice turn.
    public var isAcknowledgement: Bool?
    /// The acknowledgement the reply took the place of, a muted line above it.
    public var acknowledgement: String?
    /// The names of the files sent with a message of the user's.
    public var files: [String]?
    public var steps: [WorkStep]?
    /// What a `media` row shows; a snippet's text is `text`.
    public var media: ChatRowMedia?
    /// A command's output as the parts the chat draws.
    public var report: CommandReport?

    public init(id: String, kind: ChatRowKind, date: Double, text: String, commandSeq: Int? = nil,
                isAcknowledgement: Bool? = nil, acknowledgement: String? = nil, files: [String]? = nil,
                steps: [WorkStep]? = nil, media: ChatRowMedia? = nil, report: CommandReport? = nil) {
        self.id = id
        self.kind = kind
        self.date = date
        self.text = text
        self.commandSeq = commandSeq
        self.isAcknowledgement = isAcknowledgement
        self.acknowledgement = acknowledgement
        self.files = files
        self.steps = steps
        self.media = media
        self.report = report
    }
}

/// `chat_row`: a row of an agent's chat, Mac to phone, in one of three forms.
/// A short row comes whole in `row`. A longer one is offered with
/// `transfer_id` and `parts`; the phone pulls it with `media_ack`, as it pulls
/// media, and each part comes with `part` and `data`. A phone before RR-668
/// ignores the frame, so it is never sent a long row.
public struct ChatRowFrame: Codable, Equatable, Sendable {
    public var agent: String
    public var rowId: String
    /// The id of the row above it in the Mac's chat; absent for the first.
    public var after: String?
    public var row: ChatRow?
    /// Names this version of the row's content: the same content has the same
    /// id, so a phone that holds it does not pull it again.
    public var transferId: String?
    public var parts: Int?
    public var part: Int?
    /// Base64 of a slice of the row's JSON, at most `mediaChunkBytes` before encoding.
    public var data: String?

    /// The most bytes of JSON a row may take to travel whole. With
    /// `recentRows` for four agents it bounds what a phone is sent on connect
    /// to 640 KiB, under the 1 MiB at which the Mac drops a slow client.
    public static let inlineBytes = 4 * 1024
    /// How many of each agent's newest rows a phone gets when it connects:
    /// two of the phone's pages of 20, so what it opens on and the first
    /// scroll up match the Mac without holding up the first reply.
    public static let recentRows = 40

    public init(agent: String, rowId: String, after: String? = nil, row: ChatRow? = nil, transferId: String? = nil,
                parts: Int? = nil, part: Int? = nil, data: String? = nil) {
        self.agent = agent
        self.rowId = rowId
        self.after = after
        self.row = row
        self.transferId = transferId
        self.parts = parts
        self.part = part
        self.data = data
    }

    var isValid: Bool {
        guard !agent.isEmpty, !rowId.isEmpty else { return false }
        if let row { return row.id == rowId && transferId == nil && parts == nil && part == nil && data == nil }
        guard let transferId, UUID(uuidString: transferId) != nil, let parts, parts > 0 else { return false }
        guard let part, let data else { return self.part == nil && self.data == nil }
        return (0..<parts).contains(part) && data.utf8.count <= RelayRemoteProtocol.mediaChunkBytes / 3 * 4
    }
}

/// A row too long to travel whole, cut into the parts the phone pulls.
public struct ChatRowTransfer: Equatable, Sendable {
    public let id: String
    public let agent: String
    public let rowId: String
    private let json: Data

    /// Nil when `row` is short enough to travel whole.
    public init?(agent: String, row: ChatRow) {
        guard let json = try? Self.encoder.encode(row), json.count > ChatRowFrame.inlineBytes else { return nil }
        self.agent = agent
        self.rowId = row.id
        self.json = json
        id = Self.id(of: json)
    }

    private static func id(of json: Data) -> String {
        SHA256.hash(data: json).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            .uuidString.lowercased()
    }

    public var parts: Int {
        (json.count + RelayRemoteProtocol.mediaChunkBytes - 1) / RelayRemoteProtocol.mediaChunkBytes
    }

    public func offer(after: String?) -> ChatRowFrame {
        ChatRowFrame(agent: agent, rowId: rowId, after: after, transferId: id, parts: parts)
    }

    public func frame(part: Int) -> ChatRowFrame {
        let size = RelayRemoteProtocol.mediaChunkBytes
        let slice = json[part * size..<min(json.count, (part + 1) * size)]
        return ChatRowFrame(agent: agent, rowId: rowId, transferId: id, parts: parts, part: part,
                            data: slice.base64EncodedString())
    }

    /// The row whose parts, joined, are `json`; nil when they are not
    /// exactly what `id` was offered as.
    public static func row(from json: Data, id: String) -> ChatRow? {
        guard Self.id(of: json) == id else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(ChatRow.self, from: json)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }
}
