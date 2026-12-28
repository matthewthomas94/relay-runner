import CryptoKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-672: a recording on its way from the phone to the Mac.
@MainActor
final class RecordingTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayRemoteRecordingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func recording(parts: Int, name: String = "a") throws -> (offer: RecordingOffer, file: URL, data: Data) {
        let count = (parts - 1) * RelayRemoteProtocol.mediaChunkBytes + 100
        let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let file = directory.appendingPathComponent(name)
        try data.write(to: file)
        let offer = try RecordingOffer(file: file, startedAt: Date(timeIntervalSince1970: 1_798_362_000), duration: 12.25)
        return (offer, file, data)
    }

    /// The Mac's half: takes the parts in order, up to `limit` in all.
    private final class Receiver {
        var held: [String: Data] = [:]
        var offers: [RecordingOffer] = []
        var limit = Int.max
        /// The furthest a part ran ahead of what was acknowledged.
        var ahead = 0
        var end: (String) -> [RecordingStatus] = { [RecordingStatus(recordingId: $0, state: .received),
                                                    RecordingStatus(recordingId: $0, state: .transcribing),
                                                    RecordingStatus(recordingId: $0, state: .saved, noteId: "note-1")] }

        func reply(_ frame: Frame) -> [RecordingStatus] {
            let size = RelayRemoteProtocol.mediaChunkBytes
            switch frame {
            case .recordingOffer(let offer):
                offers.append(offer)
                let count = held[offer.recordingId, default: Data()].count
                if count == offer.byteSize { return end(offer.recordingId) }
                return [RecordingStatus(recordingId: offer.recordingId, state: .receiving, nextPart: count / size)]
            case .recordingChunk(let chunk):
                let next = held[chunk.recordingId, default: Data()].count / size
                ahead = max(ahead, chunk.part - next)
                guard chunk.part == next, chunk.part < limit else { return [] }
                held[chunk.recordingId, default: Data()] += Data(base64Encoded: chunk.data)!
                if next + 1 == chunk.parts { return end(chunk.recordingId) }
                return [RecordingStatus(recordingId: chunk.recordingId, state: .receiving, nextPart: next + 1)]
            default: return []
            }
        }
    }

    private func session(_ mac: FakeMac, clock: TestClock = TestClock()) -> RemoteSession {
        Fixtures.session(transport: FakeTransport(mac: mac), clock: clock)
    }

    func testTheOfferDescribesTheFile() throws {
        let (offer, _, data) = try recording(parts: 3)
        XCTAssertEqual(offer.byteSize, data.count)
        XCTAssertEqual(offer.parts, 3)
        XCTAssertEqual(offer.sha256, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(offer.startedAt, "2026-12-27T09:00:00Z")
        XCTAssertEqual(offer.durationMs, 12_250)
        XCTAssertNoThrow(try FrameCodec.encode(.recordingOffer(offer)))
        let empty = directory.appendingPathComponent("empty")
        try Data().write(to: empty)
        XCTAssertThrowsError(try RecordingOffer(file: empty, startedAt: Date(), duration: 1))
    }

    /// Saved with no connection, then sent on either kind of channel.
    func testARecordingWaitsForTheMacAndArrivesWhole() async throws {
        for sessionRunning in [true, false] {
            let (offer, file, data) = try recording(parts: 20)
            let receiver = Receiver()
            let mac = FakeMac()
            mac.sessionRunning = sessionRunning
            mac.recordingReply = receiver.reply
            let session = session(mac)
            session.sendRecording(offer, file: file)
            XCTAssertEqual(session.recordings, [offer.recordingId: .waiting])
            session.start()
            await eventually { session.recordings[offer.recordingId] == .saved(noteID: "note-1") }
            XCTAssertEqual(receiver.held[offer.recordingId], data)
            XCTAssertEqual(receiver.offers, [offer])
            XCTAssertLessThan(receiver.ahead, RelayRemoteProtocol.mediaWindow)
            XCTAssertFalse(session.recordingsUnsupported)
            XCTAssertFalse(session.records.contains { $0.frame.typeName.hasPrefix("recording") }, "not kept in the record")
            session.stop()
        }
    }

    func testATransferCutOffResumesFromThePartItReached() async throws {
        let (offer, file, data) = try recording(parts: 20)
        let receiver = Receiver()
        receiver.limit = 7
        let mac = FakeMac()
        mac.recordingReply = receiver.reply
        let clock = TestClock()
        clock.holdBackoff = true
        let session = session(mac, clock: clock)
        session.sendRecording(offer, file: file)
        session.start()
        await eventually { session.recordings[offer.recordingId] == .sending(percent: 35) }
        mac.dropConnection()
        await eventually { session.recordings[offer.recordingId] == .waiting }

        receiver.limit = .max
        let before = mac.recordingFrames.count
        session.retryNow()
        await eventually { session.recordings[offer.recordingId] == .saved(noteID: "note-1") }
        XCTAssertEqual(receiver.held[offer.recordingId], data)
        let parts = mac.recordingFrames.dropFirst(before).compactMap { frame -> Int? in
            if case .recordingChunk(let chunk) = frame { return chunk.part }
            return nil
        }
        XCTAssertEqual(parts, Array(7..<20), "nothing the Mac has is sent again")
        session.stop()
    }

    /// Beside a bridge the phone is not told that Relay Runner restarted, so
    /// silence makes it ask again, while it sends and while it waits.
    func testAQuietMacIsAskedAgain() async throws {
        let (offer, file, data) = try recording(parts: 9)
        let receiver = Receiver()
        receiver.limit = 5
        receiver.end = { [RecordingStatus(recordingId: $0, state: .received)] }
        let mac = FakeMac()
        mac.recordingReply = receiver.reply
        let clock = TestClock()
        let session = session(mac, clock: clock)
        session.sendRecording(offer, file: file)
        session.start()
        await eventually { session.recordings[offer.recordingId] == .sending(percent: 55) }
        receiver.limit = .max
        clock.recordingTimeoutElapses = true
        session.sendRecording(offer, file: file)
        await eventually { session.recordings[offer.recordingId] == .received }
        XCTAssertEqual(receiver.held[offer.recordingId], data)
        let offers = receiver.offers.count
        receiver.end = { [RecordingStatus(recordingId: $0, state: .saved, noteId: "note-2")] }
        await eventually { session.recordings[offer.recordingId] == .saved(noteID: "note-2") }
        XCTAssertGreaterThan(receiver.offers.count, offers)
        let settled = receiver.offers.count
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(receiver.offers.count, settled, "a saved recording is not offered again")
        session.stop()
    }

    func testAFailureIsKeptWithItsReasonUntilARetry() async throws {
        let (offer, file, _) = try recording(parts: 3)
        let receiver = Receiver()
        receiver.end = { [RecordingStatus(recordingId: $0, state: .failed, error: "No model.")] }
        let mac = FakeMac()
        mac.recordingReply = receiver.reply
        let session = session(mac)
        session.start()
        await eventually { session.macSession?.recordings == true }
        session.sendRecording(offer, file: file)
        await eventually { session.recordings[offer.recordingId] == .failed("No model.") }
        mac.dropConnection()
        await eventually { mac.hellos.count == 2 && session.state == .connected }
        XCTAssertEqual(receiver.offers.count, 1, "a failed one waits for the user")

        // The Mac has the file, so the phone's copy may be gone by now.
        try FileManager.default.removeItem(at: file)
        receiver.end = { [RecordingStatus(recordingId: $0, state: .saved, noteId: "note-1")] }
        session.sendRecording(offer, file: file)
        await eventually { session.recordings[offer.recordingId] == .saved(noteID: "note-1") }

        // But not when the Mac still needs it.
        receiver.held = [:]
        let (lost, gone, _) = try recording(parts: 2, name: "b")
        try FileManager.default.removeItem(at: gone)
        session.sendRecording(lost, file: gone)
        await eventually { session.recordings[lost.recordingId] == .refused(RecordingOutbox.missing) }
        session.stop()
    }

    /// An utterance sent mid-transfer has at most a window of parts before
    /// it, even with two recordings on their way.
    func testAnUtteranceIsNotHeldBehindRecordings() async throws {
        let recordings = [try recording(parts: 30, name: "a"), try recording(parts: 30, name: "b")]
        let receiver = Receiver()
        receiver.limit = 10
        let mac = FakeMac()
        mac.recordingReply = receiver.reply
        let session = session(mac)
        for recording in recordings { session.sendRecording(recording.offer, file: recording.file) }
        session.start()
        await eventually { session.recordings[recordings[0].offer.recordingId] == .sending(percent: 33) }
        let unanswered = mac.recordingFrames.filter { frame in
            if case .recordingChunk(let chunk) = frame { return chunk.part >= 10 || chunk.recordingId == recordings[1].offer.recordingId }
            return false
        }
        XCTAssertEqual(unanswered.count, RelayRemoteProtocol.mediaWindow, "one recording at a time, one window ahead")
        session.send(text: "Hello")
        await eventually { mac.commands.map(\.text) == ["Hello"] }
        session.stop()
    }

    func testAnOlderMacIsNotSentARecordingUntilItIsUpdated() async throws {
        for sessionRunning in [true, false] {
            let (offer, file, _) = try recording(parts: 2)
            let mac = FakeMac()
            mac.sessionRunning = sessionRunning
            let session = session(mac)
            session.sendRecording(offer, file: file)
            session.start()
            await eventually { session.recordingsUnsupported }
            XCTAssertEqual(session.recordings[offer.recordingId], .waiting)
            XCTAssertEqual(mac.recordingFrames, [])

            mac.recordingReply = Receiver().reply
            mac.pushSessionState()
            await eventually { session.recordings[offer.recordingId] == .saved(noteID: "note-1") }
            session.stop()
        }
    }
}
