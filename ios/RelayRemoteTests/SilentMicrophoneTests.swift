import AVFoundation
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// RR-646: the recogniser notices a microphone that sends only digital
/// silence, and keeps capturing across an input route change.
@MainActor
final class SilentMicrophoneTests: XCTestCase {
    private let wide = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    private let headset = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!

    func testARouteChangeWhileCapturingReinstallsTheTapInTheNewFormat() async throws {
        let input = FakeSpeechInput(format: wide)
        let recognizer = SpeechRecognizer(preference: { .apple }, input: input)
        try await recognizer.beginCapture()
        XCTAssertEqual(input.tapFormats.map(\.sampleRate), [48_000])
        XCTAssertEqual(input.starts, 1)

        // AirPods take the microphone at a lower rate; the engine stops itself.
        input.format = headset
        input.isRunning = false
        input.onConfigurationChange?()

        XCTAssertTrue(recognizer.isCapturing)
        XCTAssertEqual(input.tapFormats.map(\.sampleRate), [48_000, 16_000])
        XCTAssertFalse(input.tappedTwice, "the old tap came off first")
        XCTAssertEqual(input.starts, 2)
        XCTAssertTrue(input.isRunning, "capture is running again, not left stopped")
    }

    /// The build 14 crash: `installTap` on a bus that still has a tap (or in
    /// a stale format during an AirPods handoff) raised an Objective-C
    /// exception that ended the app. The real input now takes any old tap off
    /// first and uses the node's own format.
    func testTheRealInputSurvivesASecondTapOnTheSameBus() throws {
        let input = EngineAudioInput()
        let format = input.format
        try XCTSkipIf(format.channelCount == 0, "no microphone input on this machine")
        input.installTap(format: format) { _, _ in }
        input.installTap(format: headset) { _, _ in }
        input.removeTap()
    }

    func testARouteChangeWhileIdleChangesNothing() {
        let input = FakeSpeechInput(format: wide)
        _ = SpeechRecognizer(preference: { .apple }, input: input)
        input.format = headset
        input.onConfigurationChange?()
        XCTAssertEqual(input.tapFormats, [])
        XCTAssertEqual(input.starts, 0)
    }

    func testARouteChangeThatCannotRestartReportsTheCaptureLost() async throws {
        let input = FakeSpeechInput(format: wide)
        let recognizer = SpeechRecognizer(preference: { .apple }, input: input)
        var lost = 0
        recognizer.onCaptureLost = { lost += 1 }
        try await recognizer.beginCapture()

        input.format = headset
        input.startError = NSError(domain: NSOSStatusErrorDomain, code: 561_145_187)
        input.onConfigurationChange?()

        XCTAssertFalse(recognizer.isCapturing)
        XCTAssertEqual(lost, 1)
        XCTAssertNil(input.block, "no tap is left on")
    }

    func testAllZeroInputIsReportedAndRealInputClearsIt() async throws {
        let input = FakeSpeechInput(format: headset)
        let recognizer = SpeechRecognizer(preference: { .apple }, input: input)
        var reports: [Bool] = []
        recognizer.onSilentInput = { reports.append($0) }
        try await recognizer.beginCapture()

        input.feed(seconds: 1.4, amplitude: 0)
        await settle()
        XCTAssertEqual(reports, [], "under the threshold")
        input.feed(seconds: 0.2, amplitude: 0)
        await settle()
        XCTAssertEqual(reports, [true])
        input.feed(seconds: 2, amplitude: 0)
        await settle()
        XCTAssertEqual(reports, [true], "reported once")

        input.feed(seconds: 0.1, amplitude: 0.01)
        await settle()
        XCTAssertEqual(reports, [true, false])
    }

    func testQuietNoiseIsNotSilenceAndTheFirstSoundIsReported() async throws {
        let input = FakeSpeechInput(format: headset)
        let recognizer = SpeechRecognizer(preference: { .apple }, input: input)
        var reports: [Bool] = []
        recognizer.onSilentInput = { reports.append($0) }
        try await recognizer.beginCapture()

        // About -70 dBFS of noise for 3 s.
        input.feed(seconds: 3, amplitude: 3e-4, noise: true)
        await settle()
        XCTAssertEqual(reports, [false], "only the first real sound, which clears a notice from an earlier press")
    }

    func testARouteChangeClearsTheSilence() async throws {
        let input = FakeSpeechInput(format: headset)
        let recognizer = SpeechRecognizer(preference: { .apple }, input: input)
        var reports: [Bool] = []
        recognizer.onSilentInput = { reports.append($0) }
        try await recognizer.beginCapture()
        input.feed(seconds: 2, amplitude: 0)
        await settle()

        input.format = wide
        input.onConfigurationChange?()
        XCTAssertEqual(reports, [true, false])

        // The new route is checked afresh, at its own rate.
        input.feed(seconds: 1.6, amplitude: 0)
        await settle()
        XCTAssertEqual(reports, [true, false, true])
    }

    func testTheNoticeNamesTheInputAndClearsWhenItChanges() {
        let notice = SilentMicrophoneNotice(inputName: "Matthew's AirPods Pro", inputUID: "airpods")
        XCTAssertEqual(notice.title, "No sound from Matthew's AirPods Pro")
        XCTAssertEqual(SilentMicrophoneNotice(inputName: nil, inputUID: nil).title, "No sound from the microphone")
        XCTAssertFalse(notice.message.contains("⌘"), "text only, no shortcuts")
    }

    /// Lets the tap's hops to the main actor run.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

/// Stands in for the engine's input: a second tap on the bus is what
/// `AVAudioEngine` raises an exception for.
final class FakeSpeechInput: SpeechAudioInput, @unchecked Sendable {
    var format: AVAudioFormat
    var onConfigurationChange: (@MainActor () -> Void)?
    private(set) var tapFormats: [AVAudioFormat] = []
    private(set) var block: AVAudioNodeTapBlock?
    private(set) var tappedTwice = false
    private(set) var starts = 0
    var isRunning = false
    var startError: Error?

    init(format: AVAudioFormat) {
        self.format = format
    }

    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        if self.block != nil { tappedTwice = true }
        tapFormats.append(format)
        self.block = block
    }

    func removeTap() { block = nil }

    func start() throws {
        if let startError { throw startError }
        starts += 1
        isRunning = true
    }

    func stop() { isRunning = false }
    func reset() {}

    /// Sends `seconds` of audio through the tap in 2048-frame buffers.
    func feed(seconds: Double, amplitude: Float, noise: Bool = false) {
        guard let block, let tapFormat = tapFormats.last else { return }
        var remaining = Int(seconds * tapFormat.sampleRate)
        while remaining > 0 {
            let frames = min(remaining, 2048)
            let buffer = AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            let samples = buffer.floatChannelData![0]
            for index in 0..<frames {
                samples[index] = noise ? Float.random(in: -amplitude...amplitude) : amplitude
            }
            block(buffer, AVAudioTime(sampleTime: 0, atRate: tapFormat.sampleRate))
            remaining -= frames
        }
    }
}
