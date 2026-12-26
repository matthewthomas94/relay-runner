import Foundation
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-668: the phone pulls the Mac's long chat rows one at a time.
final class ChatRowInboxTests: XCTestCase {
    private func transfer(_ id: String, _ mark: String) -> ChatRowTransfer {
        ChatRowTransfer(agent: "sky", row: ChatRow(id: id, kind: .reply, date: 1,
                                                   text: String(repeating: mark, count: 60_000)))!
    }

    private func ack(_ transfer: ChatRowTransfer, _ part: Int) -> MediaAck {
        MediaAck(mediaId: transfer.id, received: false, nextPart: part)
    }

    func testTheNewestIsPulledFirstAndOneAtATime() {
        var inbox = ChatRowInbox()
        let (a, b, c) = (transfer("a", "a"), transfer("b", "b"), transfer("c", "c"))
        XCTAssertEqual(inbox.receive(a.offer(after: nil), holds: false).acks, [ack(a, 0)])
        XCTAssertEqual(inbox.receive(b.offer(after: "a"), holds: false).acks, [])
        XCTAssertEqual(inbox.receive(c.offer(after: "b"), holds: false).acks, [])
        XCTAssertEqual(inbox.receive(a.frame(part: 0), holds: false).acks, [ack(a, 1)])
        XCTAssertEqual(inbox.receive(a.frame(part: 0), holds: false).acks, [], "a repeated part is ignored")
        XCTAssertEqual(inbox.receive(a.frame(part: 1), holds: false).acks, [ack(a, 2)])
        let last = inbox.receive(a.frame(part: 2), holds: false)
        XCTAssertEqual(last.acks, [MediaAck(mediaId: a.id, received: true), ack(c, 0)])
        XCTAssertEqual(last.whole?.row?.text, String(repeating: "a", count: 60_000))
        XCTAssertEqual(last.whole?.transferId, a.id)
    }

    func testANewerVersionTakesThePlaceOfTheOneOnItsWay() {
        var inbox = ChatRowInbox()
        let (old, new, waiting) = (transfer("a", "a"), transfer("a", "b"), transfer("w", "w"))
        _ = inbox.receive(old.offer(after: nil), holds: false)
        _ = inbox.receive(old.frame(part: 0), holds: false)
        XCTAssertEqual(inbox.receive(new.offer(after: nil), holds: false).acks, [ack(new, 0)])
        XCTAssertEqual(inbox.receive(old.frame(part: 1), holds: false).acks, [])
        // A version short enough to come whole ends the pull, and the next starts.
        _ = inbox.receive(waiting.offer(after: nil), holds: false)
        let short = ChatRowFrame(agent: "sky", rowId: "a", row: ChatRow(id: "a", kind: .reply, date: 1, text: "Short."))
        let reaction = inbox.receive(short, holds: false)
        XCTAssertEqual(reaction.whole, short)
        XCTAssertEqual(reaction.acks, [ack(waiting, 0)])
    }

    func testARowTheChatHoldsIsNotPulled() {
        var inbox = ChatRowInbox()
        let a = transfer("a", "a")
        let reaction = inbox.receive(a.offer(after: nil), holds: true)
        XCTAssertTrue(reaction.acks.isEmpty)
        XCTAssertNil(reaction.whole)
    }

    func testDamagedPartsShowNothing() {
        var inbox = ChatRowInbox()
        let a = transfer("a", "a")
        _ = inbox.receive(a.offer(after: nil), holds: false)
        for part in 0..<a.parts {
            var frame = a.frame(part: part)
            if part == 1 { frame.data = Data(repeating: 0x61, count: 10).base64EncodedString() }
            let reaction = inbox.receive(frame, holds: false)
            XCTAssertNil(reaction.whole)
            if part == a.parts - 1 {
                XCTAssertEqual(reaction.acks, [MediaAck(mediaId: a.id, received: false, reason: "checksum_mismatch")])
            }
        }
    }
}
