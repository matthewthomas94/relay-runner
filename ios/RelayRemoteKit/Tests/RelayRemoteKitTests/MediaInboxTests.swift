import CryptoKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-588: the phone assembles the Mac's media from chunks, resumes a cut-off
/// transfer from the first missing chunk, and shows a checksum mismatch as
/// failed until Retry.
@MainActor
final class MediaInboxTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mi-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let chunkBytes = RelayRemoteProtocol.mediaChunkBytes

    private func file(_ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(($0 * 7) % 251) }) }

    private func header(for data: Data, id: String = UUID().uuidString.lowercased(), sha: String? = nil,
                        name: String = "clip.mp4") -> Media {
        Media(seq: 1, mediaId: id, agent: "george", kind: .video, mime: "video/mp4", filename: name,
              byteSize: data.count, sha256: sha ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private func chunk(_ data: Data, _ header: Media, _ part: Int) -> MediaChunk {
        let range = part * chunkBytes..<min((part + 1) * chunkBytes, data.count)
        return MediaChunk(mediaId: header.mediaId, part: part, parts: header.parts,
                          data: data.subdata(in: range).base64EncodedString(),
                          last: part == header.parts - 1 ? true : nil)
    }

    func testATransferCutOffResumesFromTheFirstMissingChunkAfterARelaunch() throws {
        let data = file(chunkBytes * 5 + 321)
        let header = header(for: data)
        var inbox = MediaInbox(directory: directory)
        XCTAssertEqual(inbox.receive(header), MediaAck(mediaId: header.mediaId, received: false, nextPart: 0))
        for part in 0..<3 {
            XCTAssertEqual(inbox.receive(chunk(data, header, part)),
                           MediaAck(mediaId: header.mediaId, received: false, nextPart: part + 1))
        }
        XCTAssertEqual(inbox.items[header.mediaId]?.phase, .receiving(parts: 3, of: 6))

        // The connection drops and the app is relaunched; the Mac offers it again.
        inbox = MediaInbox(directory: directory)
        XCTAssertEqual(inbox.receive(header), MediaAck(mediaId: header.mediaId, received: false, nextPart: 3))
        // A stray chunk from the old connection is not taken.
        XCTAssertNil(inbox.receive(chunk(data, header, 1)))
        XCTAssertEqual(inbox.receive(chunk(data, header, 4)),
                       MediaAck(mediaId: header.mediaId, received: false, nextPart: 3), "a gap asks again")
        for part in 3..<5 { _ = inbox.receive(chunk(data, header, part)) }
        XCTAssertEqual(inbox.receive(chunk(data, header, 5)), MediaAck(mediaId: header.mediaId, received: true))
        let item = try XCTUnwrap(inbox.items[header.mediaId])
        XCTAssertEqual(item.phase, .ready)
        XCTAssertEqual(item.fileURL?.pathExtension, "mp4")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(item.fileURL)), data)
        // Offered again (the Mac missed the receipt), it is confirmed at once.
        XCTAssertEqual(MediaInbox(directory: directory).receive(header), MediaAck(mediaId: header.mediaId, received: true))
    }

    func testAChecksumMismatchFailsAndRetryStartsAgain() throws {
        let data = file(chunkBytes + 10)
        let header = header(for: data, sha: String(repeating: "0", count: 64))
        let inbox = MediaInbox(directory: directory)
        _ = inbox.receive(header)
        _ = inbox.receive(chunk(data, header, 0))
        XCTAssertEqual(inbox.receive(chunk(data, header, 1)),
                       MediaAck(mediaId: header.mediaId, received: false, reason: "checksum_mismatch"))
        XCTAssertEqual(inbox.items[header.mediaId]?.phase, .failed("checksum_mismatch"))
        XCTAssertNil(inbox.receive(header), "a failed item waits for Retry, even when offered again")
        XCTAssertEqual(inbox.retry(header.mediaId), MediaAck(mediaId: header.mediaId, received: false, nextPart: 0))
        XCTAssertEqual(inbox.items[header.mediaId]?.phase, .receiving(parts: 0, of: 2))
    }

    func testADamagedChunkFails() {
        let data = file(100)
        let header = header(for: data)
        let inbox = MediaInbox(directory: directory)
        _ = inbox.receive(header)
        let short = MediaChunk(mediaId: header.mediaId, part: 0, parts: 1, data: Data(count: 99).base64EncodedString(), last: true)
        XCTAssertEqual(inbox.receive(short)?.reason, "write_failed")
    }

    func testTheCacheDropsTheOldestFinishedFilesFirst() throws {
        var clock = Date(timeIntervalSince1970: 0)
        let inbox = MediaInbox(directory: directory, maxBytes: 250, now: { clock })
        var ids: [String] = []
        for index in 0..<3 {
            clock.addTimeInterval(1)
            let data = file(100 + index)
            let header = header(for: data, name: "p\(index).png")
            _ = inbox.receive(header)
            XCTAssertEqual(inbox.receive(chunk(data, header, 0))?.received, true)
            ids.append(header.mediaId)
        }
        XCTAssertNil(inbox.items[ids[0]])
        XCTAssertEqual(inbox.items[ids[1]]?.phase, .ready)
        XCTAssertEqual(inbox.items[ids[2]]?.phase, .ready)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".png") }.count, 2)
    }

    /// Over a session: the header is answered with a pull, each chunk with an
    /// ack, the file with a receipt, and the chat sees the item's progress.
    func testTheSessionPullsChunksAndPublishesTheItem() async throws {
        let transport = FakeTransport(mac: FakeMac())
        let inbox = MediaInbox(directory: directory)
        let session = Fixtures.session(transport: transport, clock: TestClock(), mediaInbox: inbox)
        var inbound: [Frame] = []
        session.onInbound = { inbound.append($0) }
        session.start()
        await eventually { session.state == .connected }
        let connection = try XCTUnwrap(transport.lastConnection)
        func acks() -> [MediaAck] {
            connection.sentFrames.compactMap { if case .mediaAck(let ack) = $0 { return ack } else { return nil } }
        }
        let data = file(chunkBytes + 5)
        let header = header(for: data)
        connection.deliver(.media(header))
        await eventually { acks().count == 1 }
        XCTAssertEqual(acks().last?.nextPart, 0)
        XCTAssertEqual(session.media[header.mediaId]?.phase, .receiving(parts: 0, of: 2))
        XCTAssertTrue(inbound.contains(.media(header)), "the chat hears of the item")
        connection.deliver(.mediaChunk(chunk(data, header, 0)))
        await eventually { acks().count == 2 }
        XCTAssertEqual(session.media[header.mediaId]?.phase, .receiving(parts: 1, of: 2))
        connection.deliver(.mediaChunk(chunk(data, header, 1)))
        await eventually { acks().last?.received == true }
        XCTAssertEqual(session.media[header.mediaId]?.phase, .ready)
        XCTAssertFalse(inbound.contains { if case .mediaChunk = $0 { true } else { false } }, "chunks are not passed on")
        XCTAssertFalse(session.retryMedia(header.mediaId), "a finished item has nothing to retry")
        session.stop()
    }
}
