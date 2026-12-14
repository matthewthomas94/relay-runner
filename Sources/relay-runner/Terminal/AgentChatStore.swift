import Foundation

/// RR-556: one row of an agent's Workspace chat. The Mac's counterpart of the
/// iPhone's `ChatMessage` (`ios/RelayRemote/Agents/ChatStore.swift`), with the
/// turn's source and the provider's full final message.
struct AgentChatMessage: Codable, Equatable, Identifiable {
    enum Role: String, Codable {
        /// A turn of the user's.
        case user
        /// The agent's reply to a turn.
        case agent
        /// A quiet status row, such as a public progress line.
        case status
    }

    /// Where a turn of the user's came from.
    enum Source: String, Codable {
        /// Typed in this chat.
        case chat
        /// Spoken to the Mac.
        case voice
        /// Typed or spoken on Relay Remote.
        case phone
        /// Typed straight into the terminal.
        case terminal

        var label: String {
            switch self {
            case .chat: return "You"
            case .voice: return "You · voice"
            case .phone: return "You · phone"
            case .terminal: return "You · terminal"
            }
        }
    }

    /// What a status row is about, which picks its icon.
    enum StatusKind: String, Codable {
        /// A public progress line while the agent works.
        case progress
        /// A ticket was created or changed.
        case ticket
        /// A worker was dispatched or its run moved on.
        case worker
        /// Something the chat itself reports, such as a message it could not send.
        case notice
        /// RR-636: a request the person allowed, in the chat or the terminal.
        case allowed
        /// RR-636: a request the person denied.
        case denied
        /// RR-636: a question the person answered.
        case answered
    }

    var id = UUID()
    let role: Role
    /// What the row shows: the full final provider message for a reply once
    /// it is known, otherwise the spoken text.
    var text: String
    let date: Date
    var source: Source?
    /// The names of the files sent with a message of the user's.
    var files: [String]?
    /// The Relay command the row belongs to, which ties a reply to its turn.
    var commandSeq: Int?
    /// True once `text` is the provider's full final message, which a later
    /// spoken version never replaces.
    var isFullMessage: Bool?
    var status: StatusKind?
}

/// Each agent's chat on disk: one JSON file per agent under Application
/// Support, keeping the newest `limit` messages, so history survives a
/// relaunch. The limit is the iPhone `ChatStore`'s.
struct AgentChatStore {
    static let limit = 200

    /// Nil keeps nothing on disk, for tests and sample renders.
    let directory: URL?

    init(directory: URL?) {
        self.directory = directory
    }

    static var standard: AgentChatStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return AgentChatStore(directory: base?.appendingPathComponent("relay-runner/agent-chats", isDirectory: true))
    }

    func load(_ agent: SessionAgent) -> [AgentChatMessage] {
        guard let url = url(agent), let data = try? Data(contentsOf: url),
              let messages = try? JSONDecoder().decode([AgentChatMessage].self, from: data) else { return [] }
        return Self.capped(messages)
    }

    func save(_ messages: [AgentChatMessage], for agent: SessionAgent) {
        guard let directory, let url = url(agent) else { return }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(Self.capped(messages)) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func capped(_ messages: [AgentChatMessage]) -> [AgentChatMessage] {
        messages.count > limit ? Array(messages.suffix(limit)) : messages
    }

    private func url(_ agent: SessionAgent) -> URL? {
        directory?.appendingPathComponent("\(agent.slug).json")
    }
}
