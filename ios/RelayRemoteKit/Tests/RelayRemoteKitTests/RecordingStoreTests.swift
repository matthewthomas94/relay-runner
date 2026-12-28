import AVFoundation
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-671: a note's audio on the phone, from the microphone's buffers to the
/// one file the Mac is sent. The audio is a synthetic tone.
final class RecordingStoreTests: XCTestCase {
    private var directory: URL!
    private var store: RecordingStore!
    private let start = Date(timeIntervalSince1970: 1_798_362_000)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecordingStoreTests-\(UUID().uuidString)")
        store = RecordingStore(directory: directory)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// `seconds` of a tone, in microphone-sized buffers.
    private func hear(_ seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 1,
                      _ writer: RecordingSegmentWriter) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        var left = Int(seconds * rate)
        while left > 0 {
            let count = min(left, 4_800)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
            buffer.frameLength = AVAudioFrameCount(count)
            for channel in 0..<Int(channels) {
                for frame in 0..<count { buffer.floatChannelData![channel][frame] = 0.4 * sin(Float(frame) * 0.06) }
            }
            try writer.append(buffer)
            left -= count
        }
    }

    private func segments(_ recording: StoredRecording) -> [String] {
        let folder = directory.appendingPathComponent("\(recording.id.uuidString.lowercased())/segments")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testPausesAndRouteChangesGiveOneFileAsLongAsWhatWasHeard() throws {
        var (recording, writer) = try store.create(at: start)
        try hear(40, writer)
        XCTAssertEqual(segments(recording), ["00001.m4a", "00002.part"], "closed at 30 seconds")
        try writer.closeSegment()
        XCTAssertEqual(segments(recording), ["00001.m4a", "00002.m4a"], "nothing is open while paused")
        // Another microphone: 24 kHz stereo.
        try hear(35, rate: 24_000, channels: 2, writer)
        try writer.finish()
        XCTAssertEqual(Double(writer.frames) / 16_000, 75, accuracy: 0.05)

        recording.endedAt = start.addingTimeInterval(90)
        try store.write(recording)
        let ready = try store.prepare(recording)
        let file = try AVAudioFile(forReading: store.audio(recording.id))
        XCTAssertEqual(file.fileFormat.sampleRate, 16_000)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        XCTAssertEqual(file.fileFormat.streamDescription.pointee.mFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(Double(file.length) / 16_000, 75, accuracy: 0.15)
        XCTAssertEqual(ready.offer?.durationMs, 90_000, "a note's duration counts its pauses")
        XCTAssertEqual(ready.offer?.startedAt, "2026-12-27T09:00:00Z")
        // About 32 kbps.
        XCTAssertEqual(Double(try XCTUnwrap(ready.offer).byteSize) / 75, 4_000, accuracy: 800)
        XCTAssertEqual(store.all(), [ready])
        XCTAssertEqual(segments(recording), [])

        // No gap or silence where the segments and the pause meet.
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: audio)
        for window in stride(from: 1_600, to: 74 * 16_000, by: 1_600) {
            let loudest = (window..<window + 1_600).reduce(Float(0)) { max($0, abs(audio.floatChannelData![0][$1])) }
            XCTAssertGreaterThan(loudest, 0.2, "silent at \(Double(window) / 16_000) s")
        }
    }

    func testACrashLosesOnlyTheOpenSegment() throws {
        var (recording, writer): (StoredRecording, RecordingSegmentWriter?) = try store.create(at: start)
        try hear(70, writer!)
        writer = nil
        XCTAssertEqual(segments(recording), ["00001.m4a", "00002.m4a", "00003.part"])
        XCTAssertNil(store.all().first?.endedAt, "never saved")
        let kept = try XCTUnwrap(store.kept(recording.id))
        XCTAssertEqual(kept.seconds, 60, accuracy: 0.2)
        recording.endedAt = start.addingTimeInterval(60)
        XCTAssertNotNil(try store.prepare(recording).offer)
        XCTAssertEqual(Double(try AVAudioFile(forReading: store.audio(recording.id)).length) / 16_000, 60, accuracy: 0.2)

        // Killed before a segment closed: there is nothing to offer.
        let (empty, brief) = try store.create(at: start)
        try hear(5, brief)
        XCTAssertNil(store.kept(empty.id))
    }

    func testTheAudioGoesOnlyWhenTheMacHasIt() throws {
        var (recording, writer) = try store.create(at: start)
        try hear(2, writer)
        try writer.finish()
        recording.endedAt = start.addingTimeInterval(2)
        let ready = try store.prepare(recording)
        XCTAssertTrue(store.hasAudio(recording.id))
        let again = try store.prepare(recording)
        XCTAssertEqual(again.offer?.sha256, ready.offer?.sha256, "asking twice changes nothing")
        XCTAssertTrue(store.handedOver(ready).isOnMac)
        XCTAssertFalse(store.hasAudio(recording.id))
        XCTAssertEqual(store.all().first?.isOnMac, true)
        store.discard(recording.id)
        XCTAssertEqual(store.all(), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testItIsLeftOutOfBackups() throws {
        _ = try store.create(at: start)
        XCTAssertEqual(try URL(fileURLWithPath: directory.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}
