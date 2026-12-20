import Foundation
import RelayRemoteKit
import RelayRemoteProtocol

/// One line of an agent's chat (RR-540).
struct ChatMessage: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        /// What the user typed or said.
        case user
        /// The agent's reply: the text of one `speech` frame.
        case agent
        /// A `status` frame, such as a ticket the agent created.
        case status
        /// RR-588: an image, GIF or video the agent sent; `text` is its caption.
        /// RR-617: also a snippet to copy, whose `text` is its title.
        case media
    }

    var id = UUID()
    let role: Role
    var text: String
    let date: Date
    /// The Mac's seq for an agent reply or status, which maps playback to its chat.
    var seq: Int?
    /// RR-638: the Relay command a reply answers, which groups a voice turn's
    /// acknowledgement and final reply into one message.
    var commandSeq: Int?
    /// RR-638: `text` is still only the quick acknowledgement of a voice
    /// turn; the turn's reply takes its place in this same message.
    var isAcknowledgement: Bool?
    /// RR-638: the acknowledgement a correcting reply replaced, kept as a
    /// muted line above it.
    var acknowledgement: String?
    /// The names of the files sent with a message of the user's.
    var files: [String]?
    /// RR-557: a spoken message still waiting for the Mac or its agent; never stored.
    var pending: Bool?
    /// RR-588: what a `media` message shows; the file itself is in the
    /// session's media cache under `id`.
    var media: ChatMedia?
    /// The agent's tool calls in a row of its turn, as the Mac's chat shows
    /// them (`agent_work`). Such a row is a status row.
    var tools: [WorkStep]?
    /// The Mac chat row this one mirrors: a row of tool calls or a compaction.
    var macRowId: String?
}

/// The part of a `media` frame the chat keeps (RR-588).
struct ChatMedia: Codable, Equatable {
    let id: String
    let kind: MediaKind
    let filename: String
    var width: Int?
    var height: Int?
    var durationMs: Int?
    /// RR-617: a snippet's language, such as `bash`.
    var language: String?
    /// RR-642: what a command printed, as the chat's parts.
    var report: CommandReport?

    init(_ header: Media) {
        id = header.mediaId
        kind = header.kind
        filename = header.filename
        width = header.width
        height = header.height
        durationMs = header.durationMs
        language = header.language
        report = header.report
    }

    /// Width over height, 4:3 when the Mac did not say.
    var aspectRatio: CGFloat {
        guard let width, let height, width > 0, height > 0 else { return 4 / 3 }
        return CGFloat(width) / CGFloat(height)
    }
}

/// Each agent's chat on disk: one JSON file per agent under Application
/// Support, keeping the newest `limit` messages, so history survives a relaunch.
struct ChatStore {
    static let limit = 200

    /// Nil keeps nothing on disk, for sample screens.
    let directory: URL?

    init(directory: URL?) {
        self.directory = directory
    }

    static var standard: ChatStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return ChatStore(directory: base?.appendingPathComponent("AgentChats", isDirectory: true))
    }

    func load(_ agent: String) -> [ChatMessage] {
        guard let url = url(agent), let data = try? Data(contentsOf: url),
              let messages = try? JSONDecoder().decode([ChatMessage].self, from: data) else { return [] }
        return Self.capped(messages)
    }

    func save(_ messages: [ChatMessage], for agent: String) {
        guard let directory, let url = url(agent) else { return }
        RelayPerf.measure("ChatSave") {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(Self.capped(messages)) else { return }
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func capped(_ messages: [ChatMessage]) -> [ChatMessage] {
        messages.count > limit ? Array(messages.suffix(limit)) : messages
    }

    private func url(_ agent: String) -> URL? {
        directory?.appendingPathComponent("\(agent).json")
    }
}
