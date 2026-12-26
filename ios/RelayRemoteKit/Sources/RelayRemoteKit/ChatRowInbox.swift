import Foundation
import RelayRemoteProtocol

/// RR-668: pulls the long rows of the Mac's chat, one at a time, with the
/// `media_ack` the phone pulls media with, so no more than one window of
/// parts waits in front of the next reply. A row is given out only once it is
/// whole and is what the Mac offered. One cut off by a lost connection starts
/// again when the next connection offers it.
struct ChatRowInbox {
    struct Reaction {
        var acks: [MediaAck] = []
        /// A row to show: one that came whole, or whose last part just arrived.
        var whole: ChatRowFrame?
    }

    /// The row being pulled and what has come of it.
    private var pulling: (offer: ChatRowFrame, json: Data, next: Int)?
    /// Offered and not pulled yet, the newest last. The newest goes first, so
    /// a reply that has just come does not wait behind the chat's history.
    private var waiting: [ChatRowFrame] = []

    /// `holds`: the chat already has the version `frame` offers.
    mutating func receive(_ frame: ChatRowFrame, holds: Bool) -> Reaction {
        var reaction = Reaction()
        if frame.part == nil {
            // A newer version of a row takes the place of the one on its way.
            waiting.removeAll { $0.rowId == frame.rowId && $0.agent == frame.agent }
            if let current = pulling, current.offer.rowId == frame.rowId, current.offer.agent == frame.agent {
                guard current.offer.transferId != frame.transferId else { return reaction }
                pulling = nil
            }
            if frame.row != nil {
                reaction.whole = frame
            } else if !holds {
                waiting.append(frame)
            }
        } else {
            guard var current = pulling, let id = current.offer.transferId, frame.transferId == id,
                  frame.part == current.next, let data = frame.data.flatMap({ Data(base64Encoded: $0) }) else {
                return reaction
            }
            current.json += data
            current.next += 1
            pulling = current
            if current.next < current.offer.parts ?? 0 {
                reaction.acks.append(MediaAck(mediaId: id, received: false, nextPart: current.next))
                return reaction
            }
            pulling = nil
            if let row = ChatRowTransfer.row(from: current.json, id: id) {
                reaction.acks.append(MediaAck(mediaId: id, received: true))
                reaction.whole = ChatRowFrame(agent: current.offer.agent, rowId: current.offer.rowId,
                                              after: current.offer.after, row: row, transferId: id)
            } else {
                reaction.acks.append(MediaAck(mediaId: id, received: false, reason: "checksum_mismatch"))
            }
        }
        if pulling == nil, let offer = waiting.popLast(), let id = offer.transferId {
            pulling = (offer, Data(), 0)
            reaction.acks.append(MediaAck(mediaId: id, received: false, nextPart: 0))
        }
        return reaction
    }
}
