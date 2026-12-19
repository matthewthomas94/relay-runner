import Foundation
import ImageIO
import RelayRemoteProtocol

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
        /// The provider is compacting its context, or has compacted it.
        case compaction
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
    /// RR-638: `text` is still only the quick acknowledgement of a voice
    /// turn, the reply in progress. The turn's reply takes its place in this
    /// same row, so a turn is one bubble.
    var isAcknowledgement: Bool?
    /// RR-638: the acknowledgement a correcting reply replaced, kept as a
    /// muted line above it. Nil when the reply did not correct it.
    var acknowledgement: String?
    var status: StatusKind?
    /// RR-635: an image, GIF, video or snippet the agent sent through Relay
    /// App. A snippet's text is `text`.
    var media: AgentChatMedia?
    /// RR-634: a spoken message its agent has not taken yet; never saved.
    var pending: Bool?
    /// The images and GIFs sent with a message of the user's, shown as
    /// previews like the ones agents send.
    var sentImages: [AgentChatMedia]?
    /// The agent's tool calls in a row of its turn, as one row that grows
    /// while it works. Such a row is a status row with no `status`.
    var tools: [AgentChatToolStep]?
    /// RR-642: a printed command output the chat recognised, drawn as its
    /// parts; `text` keeps the output as printed, for copying.
    var report: AgentChatCommandReport?

    /// RR-634: the meta line under a message of the user's: where it came
    /// from and when, or "Waiting to send" until its agent takes it.
    func userMeta(time: String) -> String {
        pending == true ? "You · Waiting to send" : "\((source ?? .chat).label) · \(time)"
    }
}

/// RR-635: what the chat keeps of one thing an agent sent with
/// `relay_remote_send_media` or `send_snippet`, the same item the phone gets.
/// The Mac holds its own copy of an image, GIF or video, so the row outlives
/// the phone's outbox; a snippet's text travels in the row's `text`.
struct AgentChatMedia: Codable, Equatable {
    enum Kind: String, Codable {
        case image, gif, video, snippet
    }

    /// The outbox item's id, which makes a repeat of the same item one row.
    let id: String
    let kind: Kind
    var filename: String
    /// The caption of an image, GIF or video; the title of a snippet.
    var caption: String?
    /// Where this Mac keeps the file; nil for a snippet.
    var path: String?
    var language: String?
    var width: Int?
    var height: Int?
    var durationMs: Int?

    var fileURL: URL? { path.map { URL(fileURLWithPath: $0) } }

    /// A preview of an image or GIF the user attached, or nil for any other
    /// file. Its size comes from the file's header.
    static func sentImage(_ url: URL) -> AgentChatMedia? {
        guard AgentChatComposerLayout.isImage(url) else { return nil }
        var media = AgentChatMedia(id: url.path, kind: url.pathExtension.lowercased() == "gif" ? .gif : .image,
                                   filename: url.lastPathComponent, path: url.path)
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            media.width = properties[kCGImagePropertyPixelWidth] as? Int
            media.height = properties[kCGImagePropertyPixelHeight] as? Int
        }
        return media
    }

    /// Width over height, 16:9 when the sender gave no size.
    var aspectRatio: CGFloat {
        guard let width, let height, width > 0, height > 0 else { return 16.0 / 9.0 }
        return CGFloat(width) / CGFloat(height)
    }
}

/// RR-635: the chat's own copies of the media agents send, one folder per
/// item under Application Support. The phone's outbox deletes an item once
/// the phone confirms it, so the chat copies it first.
struct AgentChatMediaLibrary {
    /// Nil keeps nothing on disk, for tests and sample renders.
    let directory: URL?

    static var standard: AgentChatMediaLibrary {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return AgentChatMediaLibrary(directory: base?.appendingPathComponent("relay-runner/agent-chat-media", isDirectory: true))
    }

    /// Files `header`'s item, whose prepared bytes are at `file`: copies an
    /// image, GIF or video into the library and reads a snippet's text. Nil
    /// when the item cannot be read.
    func record(_ header: Media, from file: URL) -> (media: AgentChatMedia, text: String?)? {
        var media = AgentChatMedia(
            id: header.mediaId, kind: AgentChatMedia.Kind(rawValue: header.kind.rawValue) ?? .image,
            filename: header.filename, caption: header.caption, path: nil, language: header.language,
            width: header.width, height: header.height, durationMs: header.durationMs)
        if media.kind == .snippet {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return (media, String(decoding: data, as: UTF8.self))
        }
        guard let folder = folder(header.mediaId) else { return (media, nil) }
        let destination = folder.appendingPathComponent(Self.safeName(header.filename))
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: file, to: destination)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        } catch {
            return nil
        }
        media.path = destination.path
        return (media, nil)
    }

    /// Removes every item's folder the chats no longer show.
    func prune(keeping ids: Set<String>) {
        guard let directory,
              let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for folder in folders where !ids.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func folder(_ id: String) -> URL? {
        guard !id.isEmpty, !id.contains("/") else { return nil }
        return directory?.appendingPathComponent(id, isDirectory: true)
    }

    private static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        return last.isEmpty || last == "." || last == ".." ? "file" : last
    }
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
