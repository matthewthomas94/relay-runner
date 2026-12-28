import Foundation
import RelayRemoteProtocol

// RR-668: the Mac's chat is what the phone's chat shows. Each row becomes a
// `ChatRow` here, with no `default` in any switch, so a new source, status or
// role does not compile until the phone has a kind for it.

extension ChatRowKind {
    init(_ status: AgentChatMessage.StatusKind) {
        switch status {
        case .progress: self = .progress
        case .ticket: self = .ticket
        case .worker: self = .worker
        case .notice: self = .notice
        case .allowed: self = .allowed
        case .denied: self = .denied
        case .answered: self = .answered
        case .compaction: self = .compaction
        }
    }

    init(_ source: AgentChatMessage.Source) {
        switch source {
        case .chat: self = .messageChat
        case .voice: self = .messageVoice
        case .phone: self = .messagePhone
        case .terminal: self = .messageTerminal
        }
    }
}

extension AgentChatMessage {
    var rowKind: ChatRowKind {
        switch role {
        case .user: return ChatRowKind(source ?? .chat)
        case .status: return tools != nil ? .tools : ChatRowKind(status ?? .progress)
        case .agent:
            if media != nil { return .media }
            if isFullMessage != nil { return .reply }
            // `AgentChatTranscript` files a command's output as a fenced block.
            return report != nil || text.hasPrefix("```\n") ? .commandOutput : .question
        }
    }

    /// The row as the phone gets it. A tool call's target is shown relative
    /// to `workingDirectory`, as the Mac's chat shows it.
    func chatRow(workingDirectory: String? = nil) -> ChatRow {
        ChatRow(
            id: id.uuidString.lowercased(), kind: rowKind, date: date.timeIntervalSince1970, text: text,
            commandSeq: commandSeq, isAcknowledgement: isAcknowledgement, acknowledgement: acknowledgement,
            files: files,
            steps: tools?.map { $0.workStep(workingDirectory: workingDirectory) },
            media: media.map {
                ChatRowMedia(id: $0.id, kind: MediaKind($0.kind), filename: $0.filename, caption: $0.caption,
                             language: $0.language, width: $0.width, height: $0.height, durationMs: $0.durationMs)
            },
            report: report)
    }
}

extension AgentChatToolStep {
    func workStep(workingDirectory: String?) -> WorkStep {
        let state: WorkStep.State = switch self.state {
        case .running: .running
        case .done: .done
        case .failed: .failed
        }
        return WorkStep(id: id, verb: verb, target: AgentChatToolSummary.relative(target, to: workingDirectory),
                        state: state, diff: diff, added: added, removed: removed)
    }
}

private extension MediaKind {
    init(_ kind: AgentChatMedia.Kind) {
        switch kind {
        case .image: self = .image
        case .gif: self = .gif
        case .video: self = .video
        case .snippet: self = .snippet
        }
    }
}

/// Sends the rows of each agent's chat to the phones as `chat_row`: the
/// newest `ChatRowFrame.recentRows` to a phone when it connects, and after
/// that each of them whose content changed. `refresh` runs on the main
/// thread, like the chat; the rest may be read from any.
final class AgentChatRowPublisher {
    /// Sends a frame to every phone connected now.
    var broadcast: (Frame) -> Void = { _ in }
    weak var chat: AgentChatModel?
    /// The agent's project folder, which tool targets are shown relative to.
    var workingDirectory: (SessionAgent) -> String? = { _ in nil }

    private struct Published {
        let row: ChatRow
        /// Set when the row is too long to travel whole.
        let transfer: ChatRowTransfer?
        let frame: ChatRowFrame
    }

    /// The messages each agent's rows were last made from.
    private var seen: [SessionAgent: [AgentChatMessage]] = [:]
    /// The folder they were made with, kept once the agent's session ends.
    private var directories: [SessionAgent: String] = [:]
    private let lock = NSLock()
    private var published: [SessionAgent: [Published]] = [:]
    /// Long rows no longer among the published ones, or in an older version,
    /// which a phone may still be pulling.
    private var retired: [ChatRowTransfer] = []
    private static let retiredLimit = 100

    func refresh() {
        guard let chat else { return }
        for agent in SessionAgent.allCases {
            let messages = Array(chat.messages(agent).suffix(ChatRowFrame.recentRows))
            let directory = workingDirectory(agent) ?? directories[agent]
            let sameDirectory = directory == directories[agent]
            guard messages != seen[agent] || !sameDirectory else { continue }
            let previous = Dictionary(zip(seen[agent] ?? [], published[agent] ?? []).map { ($0.id, ($0, $1)) },
                                      uniquingKeysWith: { $1 })
            seen[agent] = messages
            directories[agent] = directory
            var next: [Published] = []
            var changed: [ChatRowFrame] = []
            for message in messages {
                let after = next.last?.row.id
                if let (old, kept) = previous[message.id], old == message, sameDirectory {
                    // Where it sits is only news for a phone that connects.
                    var frame = kept.frame
                    frame.after = after
                    next.append(Published(row: kept.row, transfer: kept.transfer, frame: frame))
                    continue
                }
                let row = message.chatRow(workingDirectory: directory)
                let transfer = ChatRowTransfer(agent: agent.slug, row: row)
                let frame = transfer?.offer(after: after)
                    ?? ChatRowFrame(agent: agent.slug, rowId: row.id, after: after, row: row)
                next.append(Published(row: row, transfer: transfer, frame: frame))
                if previous[message.id]?.1.row != row { changed.append(frame) }
            }
            // A phone that connects from here on gets the new rows; one
            // connected already gets the frames below.
            lock.withLock {
                let kept = Set(next.compactMap(\.transfer?.id))
                retired += (published[agent] ?? []).compactMap(\.transfer).filter { !kept.contains($0.id) }
                retired = retired.suffix(Self.retiredLimit)
                published[agent] = next
            }
            for frame in changed { broadcast(.chatRow(frame)) }
        }
    }

    /// Every agent's recent rows in the chat's order, for a phone that just connected.
    var currentLines: [Data] {
        lock.withLock { SessionAgent.allCases.flatMap { published[$0] ?? [] } }
            .compactMap { try? FrameCodec.encode(.chatRow($0.frame)) }
    }

    /// The long row a phone is pulling.
    func transfer(_ id: String) -> ChatRowTransfer? {
        lock.withLock {
            published.values.lazy.joined().first { $0.transfer?.id == id }?.transfer ?? retired.last { $0.id == id }
        }
    }
}
