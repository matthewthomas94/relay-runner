import Foundation
import RelayRemoteProtocol

/// RR-556: one thing a session said happened, as the chat files it. Every
/// source maps to these: the hook's chat journal (the user's turns and the
/// provider's full final messages), the bridge's speech frames (the spoken
/// text, the fallback when no full message came) and the public traces on the
/// state socket (progress and lifecycle rows).
enum AgentChatEvent: Equatable {
    /// A turn of the user's that the provider took.
    case userTurn(text: String, source: AgentChatMessage.Source, commandSeq: Int?, date: Date)
    /// The provider's whole final message at turn Stop. Empty text only ends the turn.
    /// `correcting`: it corrects the quick acknowledgement already shown for the turn.
    case finalMessage(text: String, date: Date, correcting: Bool = false)
    /// What Relay spoke for a turn: shown only when no full message exists.
    case spoken(text: String, commandSeq: Int?, date: Date)
    /// RR-638: the messenger's quick acknowledgement of a voice turn, the
    /// reply in progress until the turn's reply replaces it.
    case acknowledgement(text: String, commandSeq: Int?, date: Date)
    /// A question the agent asked through Relay's voice.
    case question(text: String, date: Date)
    /// A quiet row: a public progress line, a ticket change or a worker update.
    case status(text: String, kind: AgentChatMessage.StatusKind, date: Date)
    /// RR-635: an image, GIF, video or snippet the agent sent. `text` is a
    /// snippet's text, exactly as sent.
    case media(AgentChatMedia, text: String?, date: Date)
    /// A tool call the agent started, from its provider's session file.
    case toolStarted(AgentChatToolStep, date: Date)
    /// The result of one, which ends it.
    case toolFinished(id: String, failed: Bool, date: Date)
    /// What a command for the CLI itself printed, such as `/context`.
    case commandOutput(text: String, date: Date)
}

extension AgentChatEvent {
    /// A line of the hook's chat journal (`rust/relay-rs/src/hook/chat.rs`);
    /// nil for anything else. `chatDeviceID` is this chat's own device id on
    /// the bridge, which tells its turns from a phone's.
    static let compacting = "Compacting the conversation…"
    static let compacted = "Compacted the conversation"

    static func journalLine(_ line: Data, chatDeviceID: String = AgentChatLink.deviceID) -> AgentChatEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let kind = json["kind"] as? String else { return nil }
        let text = json["text"] as? String ?? ""
        let date = (json["at"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
        switch kind {
        case "user":
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // A background task's completion, which Claude Code submits as a
            // prompt: older journals filed it as a turn typed in the terminal.
            guard !trimmed.isEmpty, !trimmed.hasPrefix("<task-notification>") else { return nil }
            let source: AgentChatMessage.Source
            if json["origin"] as? String == "manual" {
                source = .terminal
            } else if json["input_source"] as? String == "remote" {
                source = json["device_id"] as? String == chatDeviceID ? .chat : .phone
            } else {
                source = .voice
            }
            return .userTurn(text: text, source: source, commandSeq: json["relay_command_seq"] as? Int, date: date)
        case "final":
            return .finalMessage(text: text, date: date, correcting: json["corrects_acknowledgement"] as? Bool ?? false)
        case "command_output":
            return text.isEmpty ? nil : .commandOutput(text: text, date: date)
        case "compaction":
            let finished = json["stage"] as? String == "finished"
            return .status(text: finished ? compacted : compacting, kind: .compaction, date: date)
        default:
            return nil
        }
    }

    /// A `speech` frame from the bridge. The final and the fallback are a
    /// reply's spoken text, a hand-off is the acknowledgement and a clarification
    /// is a question; progress repeats the traces in the messenger's words and
    /// is left out.
    static func speech(_ speech: Speech, date: Date) -> AgentChatEvent? {
        let text = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        switch speech.kind {
        case .final, .fallback:
            return .spoken(text: text, commandSeq: speech.relayCommandSeq, date: date)
        case .clarification:
            return .question(text: text, date: date)
        case .handoff:
            return .acknowledgement(text: text, commandSeq: speech.relayCommandSeq, date: date)
        case .progress, .control:
            return nil
        }
    }
}

/// A public trace from the state socket (`trace_event` on a `working`
/// datagram): a bounded reasoning summary, or a ticket or worker lifecycle
/// update. Never hidden reasoning or tool output; the bridge and the daemon
/// only publish what the notch already shows.
struct AgentChatTrace: Equatable {
    let kind: String
    let message: String
    /// The Relay command the trace belongs to, when it names one.
    let commandSeq: Int?

    init(kind: String, message: String, commandSeq: Int? = nil) {
        self.kind = kind
        self.message = message
        self.commandSeq = commandSeq
    }

    /// The `trace_event` of a state datagram; nil when it carries none.
    init?(_ json: [String: Any]) {
        guard let trace = json["trace_event"] as? [String: Any],
              let kind = trace["kind"] as? String else { return nil }
        let detail = (trace["lifecycle_detail"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let message = (detail ?? trace["message"] as? String ?? json["text"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        self.kind = kind
        self.message = message
        commandSeq = (trace["command"] as? [String: Any])?["relay_command_seq"] as? Int
    }

    /// The status row the trace becomes. A clarification request is asked
    /// aloud and arrives as the question itself, so it has no row.
    func event(date: Date) -> AgentChatEvent? {
        let status: AgentChatMessage.StatusKind
        switch kind {
        case "clarification-request":
            return nil
        case "ticket-created", "ticket-updating", "board-change":
            status = .ticket
        case let kind where kind.hasPrefix("dispatch-") || kind.hasPrefix("run-"):
            status = .worker
        default:
            status = .progress
        }
        return .status(text: message, kind: status, date: date)
    }
}

/// Reads the complete lines appended to one session's chat journal since the
/// last read. A new path, or a file shorter than the last read, starts over.
struct AgentChatJournalReader {
    private(set) var path: String?
    private var offset: UInt64 = 0

    /// The new complete lines of the journal at `path`; a line still being
    /// written is left for the next read.
    mutating func read(_ path: String?) -> [Data] {
        if path != self.path {
            self.path = path
            offset = 0
        }
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { offset = 0 }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd(), let end = data.lastIndex(of: 0x0A) else { return [] }
        offset += UInt64(end - data.startIndex + 1)
        return data[data.startIndex..<end].split(separator: 0x0A).map { Data($0) }
    }
}
