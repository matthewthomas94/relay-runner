import Foundation
import RelayRemoteProtocol

/// RR-668: the rules that make the phone's chat a copy of the Mac's. The Mac
/// sends each row of an agent's chat (`chat_row`); the phone may already show
/// that row from a frame of its own: a message it sent, a reply it speaks, an
/// item it received, the tool calls of `agent_work`. The two become one row,
/// whichever comes first. Pure, so every order of arrival is tested.
enum ChatCopy {
    /// Relay command numbers start again with each bridge, so the same number
    /// is the same turn only this close in time.
    static let turnWindow: TimeInterval = 2 * 60 * 60
    /// How close a reply that names no command is to its row.
    static let looseWindow: TimeInterval = 10 * 60

    // MARK: The Mac's rows

    /// Files a whole row: brings the message it is up to date, or adds it
    /// where the Mac's chat has it.
    static func file(_ frame: ChatRowFrame, in chat: inout [ChatMessage]) {
        guard let row = frame.row else { return }
        if let index = chat.lastIndex(where: { $0.macRowId == row.id }) ?? match(row, in: chat) {
            update(&chat[index], with: row, version: frame.transferId)
            settle(index, under: frame.after, in: &chat)
        } else {
            var message = ChatMessage(id: UUID(uuidString: row.id) ?? UUID(), role: role(row.kind), text: "",
                                      date: Date(timeIntervalSince1970: row.date))
            message.rowKind = row.kind
            update(&message, with: row, version: frame.transferId)
            let above = frame.after.flatMap { after in chat.lastIndex { $0.macRowId == after } }
                // The row above is not here: by time.
                ?? chat.lastIndex { $0.date <= message.date }
            chat.insert(message, at: above.map { $0 + 1 } ?? 0)
        }
    }

    static func role(_ kind: ChatRowKind) -> ChatMessage.Role {
        switch kind {
        case .messageChat, .messageVoice, .messagePhone, .messageTerminal: return .user
        case .reply, .question, .commandOutput: return .agent
        case .media: return .media
        case .tools, .progress, .ticket, .worker, .notice, .allowed, .denied, .answered, .compaction, .other:
            return .status
        }
    }

    private static func update(_ message: inout ChatMessage, with row: ChatRow, version: String?) {
        message.macRowId = row.id
        message.macVersion = version
        if message.role == .user, message.rowKind == nil {
            // Sent from here: it keeps its own words and file names, which
            // the Mac has as the text the agent reads.
            message.commandSeq = message.commandSeq ?? row.commandSeq
            return
        }
        if row.isAcknowledgement == true, message.role == .agent, message.seq != nil, message.isAcknowledgement != true,
           message.text != row.text {
            // The reply was heard before the Mac's chat had it.
            message.rowKind = row.kind
            message.acknowledgement = message.acknowledgement ?? row.text
            return
        }
        if message.seq != nil, message.spoken == nil { message.spoken = message.text }
        message.rowKind = row.kind
        message.date = Date(timeIntervalSince1970: row.date)
        message.commandSeq = row.commandSeq ?? message.commandSeq
        message.isAcknowledgement = row.isAcknowledgement
        message.acknowledgement = row.acknowledgement
        message.files = row.files
        message.tools = row.steps
        message.report = row.report
        if let media = row.media {
            message.text = media.caption ?? ""
            message.media = message.media ?? ChatMedia(media)
            message.snippet = media.kind == .snippet ? row.text : nil
        } else {
            message.text = row.text
        }
    }

    /// The message, not yet known to be a row of the Mac's, that `row` is.
    private static func match(_ row: ChatRow, in chat: [ChatMessage]) -> Int? {
        let date = Date(timeIntervalSince1970: row.date)
        func distance(_ index: Int) -> TimeInterval { abs(chat[index].date.timeIntervalSince(date)) }
        func nearest(_ matches: (ChatMessage) -> Bool, within window: TimeInterval) -> Int? {
            chat.indices.filter { chat[$0].macRowId == nil && matches(chat[$0]) && distance($0) < window }
                .min { distance($0) < distance($1) }
        }
        switch row.kind {
        case .messagePhone:
            let sent = { (message: ChatMessage) in message.role == .user && message.pending != true }
            return row.commandSeq.flatMap { seq in nearest({ sent($0) && $0.commandSeq == seq }, within: turnWindow) }
                // Not accepted yet, or sent before the phone kept the number.
                ?? nearest({ sent($0) && $0.commandSeq == nil && says(row.text, $0) }, within: .infinity)
        case .reply:
            let heard = { (message: ChatMessage) in message.role == .agent && message.rowKind != .question }
            return row.commandSeq.flatMap { seq in nearest({ heard($0) && $0.commandSeq == seq }, within: turnWindow) }
                ?? nearest({ heard($0) && $0.text == row.text && ($0.commandSeq == nil || row.commandSeq == nil) },
                           within: turnWindow)
                ?? (row.commandSeq == nil ? nearest({ heard($0) && $0.commandSeq == nil }, within: looseWindow) : nil)
        case .question:
            return nearest({ $0.role == .agent && same($0.text, row.text) }, within: turnWindow)
        case .media:
            return chat.lastIndex { $0.media != nil && $0.media?.id == row.media?.id }
        case .messageChat, .messageVoice, .messageTerminal, .commandOutput, .tools, .progress, .ticket, .worker,
             .notice, .allowed, .denied, .answered, .compaction, .other:
            return nil
        }
    }

    /// Whether what the Mac's agent read is the message sent from here.
    private static func says(_ text: String, _ message: ChatMessage) -> Bool {
        guard let files = message.files else { return same(text, message.text) }
        return text.hasPrefix(message.text) && files.allSatisfy(text.contains)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts a row under the one it is under on the Mac, if another of the
    /// Mac's rows is between them or it is above it.
    private static func settle(_ index: Int, under after: String?, in chat: inout [ChatMessage]) {
        guard let after, let above = chat.lastIndex(where: { $0.macRowId == after }), above != index else { return }
        if above < index, !chat[(above + 1)..<index].contains(where: { $0.macRowId != nil }) { return }
        let message = chat.remove(at: index)
        chat.insert(message, at: above < index ? above + 1 : above)
    }

    // MARK: The phone's own frames

    /// The bridge took the message `id` as command `seq`. The Mac's row for
    /// it may have come first, as a row of its own.
    static func accepted(_ id: UUID, seq: Int, in chat: inout [ChatMessage]) {
        guard let index = chat.lastIndex(where: { $0.id == id && $0.role == .user }) else { return }
        chat[index].commandSeq = seq
        guard chat[index].macRowId == nil, let row = chat.lastIndex(where: {
            $0.rowKind == .messagePhone && $0.commandSeq == seq
                && abs($0.date.timeIntervalSince(chat[index].date)) < turnWindow
        }) else { return }
        chat[index].macRowId = chat[row].macRowId
        chat[index].macVersion = chat[row].macVersion
        chat[row] = chat[index]
        chat.remove(at: index)
    }

    /// The row of the Mac's that a spoken text belongs to, when the chat has
    /// it already. The text stays the Mac's; `spoken` keeps what was said.
    static func row(heard speech: Speech, in chat: [ChatMessage]) -> Int? {
        if speech.kind == .clarification {
            return chat.lastIndex {
                $0.rowKind == .question && ($0.seq == nil || $0.seq == speech.seq) && same($0.text, speech.text)
            }
        }
        let user = chat.lastIndex { $0.role == .user }
        guard let seq = speech.relayCommandSeq else {
            // It names no turn: the reply of the newest one, as on the Mac.
            return chat.indices.last { $0 > user ?? -1 && chat[$0].rowKind == .reply }
        }
        guard let index = chat.lastIndex(where: { $0.rowKind == .reply && $0.commandSeq == seq }),
              // A message since with this number or a lower one: they started
              // again, and the reply is an older turn's.
              !chat[index...].contains(where: { $0.role == .user && $0.commandSeq.map { $0 <= seq } == true })
        else { return nil }
        return index
    }
}
