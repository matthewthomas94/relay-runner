import CoreAudio
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-646: a microphone that delivers pure digital silence is noticed, rebuilt
/// once, then named in the notch until real input or another device arrives.
final class SilentInputDetectorTests: XCTestCase {
    private let rate = 16_000.0
    private var tenth: Int { Int(rate / 10) }

    func testAllZeroInputOverTheThresholdIsDetected() {
        var detector = SilentInputDetector(sampleRate: rate)
        let chunk = [Float](repeating: 0, count: tenth)
        for _ in 0..<14 {
            XCTAssertNil(detector.observe(chunk))
        }
        XCTAssertFalse(detector.isSilent, "1.4 s of zeros is under the threshold")
        XCTAssertEqual(detector.observe(chunk), .becameSilent)
        XCTAssertTrue(detector.isSilent)
        XCTAssertNil(detector.observe(chunk), "reported once")
        XCTAssertEqual(detector.silentSeconds, 1.6, accuracy: 1e-9)
    }

    func testLowLevelNoiseIsNeverSilence() {
        var detector = SilentInputDetector(sampleRate: rate)
        var generator = SystemRandomNumberGenerator()
        // About -70 dBFS: a quiet room through a real microphone.
        let amplitude = Float(pow(10, -70.0 / 20) * 3.0.squareRoot())
        for _ in 0..<100 {
            let chunk = (0..<tenth).map { _ in Float.random(in: -amplitude...amplitude, using: &generator) }
            XCTAssertNil(detector.observe(chunk))
        }
        XCTAssertFalse(detector.isSilent)
    }

    func testShortGapsOfZerosAreNotSilence() {
        var detector = SilentInputDetector(sampleRate: rate)
        let zeros = [Float](repeating: 0, count: tenth)
        let sound = [Float](repeating: 0.01, count: tenth)
        for _ in 0..<5 {
            for _ in 0..<10 { XCTAssertNil(detector.observe(zeros)) }
            XCTAssertNil(detector.observe(sound))
        }
        XCTAssertFalse(detector.isSilent)
    }

    func testRealInputAfterDetectionClearsIt() {
        var detector = SilentInputDetector(sampleRate: rate)
        XCTAssertEqual(detector.observe([Float](repeating: 0, count: Int(rate * 2))), .becameSilent)
        var chunk = [Float](repeating: 0, count: tenth)
        chunk[tenth / 2] = 0.001
        XCTAssertEqual(detector.observe(chunk), .recovered(silentSamples: Int(rate * 2)))
        XCTAssertFalse(detector.isSilent)
        XCTAssertEqual(detector.silentSamples, tenth - 1 - tenth / 2, "the zeros after the sound start a new run")
    }

    func testValuesUnderEpsilonCountAsSilence() {
        var detector = SilentInputDetector(sampleRate: rate)
        XCTAssertEqual(detector.observe([Float](repeating: 5e-7, count: Int(rate * 1.5))), .becameSilent)
    }
}

final class AudioCaptureSilentInputTests: XCTestCase {
    private let routeA = AudioInputRoute(deviceID: 101, sampleRate: 24_000, channelCount: 1)
    private let routeB = AudioInputRoute(deviceID: 202, sampleRate: 48_000, channelCount: 1)
    private let silence = [Float](repeating: 0, count: 16_000 * 2)
    private let sound = [Float](repeating: 0.01, count: 1_600)

    private var backend: SampleFeedingBackend!
    private var monitor: SilentInputMonitor!
    private var lifecycle: AudioCaptureLifecycle!
    private var recording = false
    private var notices: [SilentInputNotice?] = []
    private var interruptions: [AudioCaptureInterruption] = []
    private var logs: [String] = []

    override func setUp() {
        super.setUp()
        makeLifecycle(results: [.success(routeA), .success(routeA), .success(routeB), .success(routeA)])
    }

    private func makeLifecycle(results: [Result<AudioInputRoute, Error>]) {
        backend = SampleFeedingBackend(results: results)
        monitor = SilentInputMonitor()
        recording = false
        notices = []
        interruptions = []
        logs = []
        lifecycle = AudioCaptureLifecycle(
            backend: backend,
            routeMonitor: monitor,
            recoveryDelay: 60,
            deviceName: { $0 == 101 ? "Matthew's AirPods Pro" : nil },
            log: { [unowned self] in logs.append($0) },
            sampleHandler: { _ in },
            isRecording: { [unowned self] in recording }
        )
        lifecycle.onSilentInputNotice = { [unowned self] in notices.append($0) }
        lifecycle.onWillReconfigure = { [unowned self] in interruptions.append($0) }
    }

    private func feed(_ samples: [Float]) {
        backend.deliver(samples)
        // Silence events, then any recovery they requested, reach the queue.
        lifecycle.drainForTesting()
        lifecycle.drainForTesting()
    }

    func testSilenceDuringARecordingRebuildsOnceThenShowsTheNoticeOnce() throws {
        _ = try lifecycle.start()
        recording = true
        feed(silence)

        XCTAssertEqual(interruptions.map(\.reasons), [["silent-input"]])
        XCTAssertEqual(interruptions.map(\.recordingOutcome), [.cancelRecording])
        XCTAssertEqual(notices, [], "the first detection only rebuilds")
        lifecycle.performPendingRecoveryForTesting()
        XCTAssertEqual(backend.startCount, 2)

        // The rebuild ended the recording; the rebuilt input is still checked.
        recording = false
        feed(silence)
        XCTAssertEqual(notices, [SilentInputNotice(deviceID: 101, deviceName: "Matthew's AirPods Pro")])
        XCTAssertEqual(notices.first??.title, "No sound from Matthew's AirPods Pro")
        XCTAssertEqual(backend.startCount, 2, "rebuilt once only")

        // Further presses on the same silent device do not repeat it.
        recording = true
        feed(silence)
        recording = false
        recording = true
        feed(silence)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(backend.startCount, 2)
        XCTAssertEqual(interruptions.count, 1)
        XCTAssertTrue(logs.contains { $0.contains("rebuilding capture once") && $0.contains("device=101") })
        XCTAssertTrue(logs.contains { $0.contains("showing notice") && $0.contains("rate=24000.0Hz") })
    }

    func testRealInputClearsTheNotice() throws {
        try showNotice()
        feed(sound)
        XCTAssertEqual(notices.last, .some(nil))
        XCTAssertTrue(logs.contains { $0.contains("Input recovered from silence") })

        // Recovered, the same device earns a fresh rebuild before any notice.
        recording = true
        feed(silence)
        XCTAssertEqual(notices.count, 2)
        XCTAssertEqual(interruptions.count, 2)
    }

    func testADeviceChangeClearsTheNotice() throws {
        try showNotice()
        monitor.emitChange(to: routeB.deviceID)
        lifecycle.performPendingRecoveryForTesting()
        XCTAssertEqual(notices.last, .some(nil))
        XCTAssertEqual(notices.count, 2)
    }

    func testARebuildThatBringsSoundBackShowsNoNotice() throws {
        _ = try lifecycle.start()
        recording = true
        feed(silence)
        lifecycle.performPendingRecoveryForTesting()
        recording = false
        feed(sound)
        feed(silence)
        XCTAssertEqual(notices, [], "idle silence after recovery is left alone")

        // The device lost its sound again: one more rebuild comes first.
        recording = true
        feed(silence)
        XCTAssertEqual(interruptions.count, 2)
        XCTAssertEqual(notices, [])
    }

    func testSilenceWhileIdleIsLeftAloneUntilARecording() throws {
        _ = try lifecycle.start()
        feed(silence)
        XCTAssertEqual(interruptions.count, 0)
        XCTAssertEqual(notices, [])

        // Already silent when the press arrives: acted on at once.
        recording = true
        feed([Float](repeating: 0, count: 160))
        XCTAssertEqual(interruptions.map(\.reasons), [["silent-input"]])
    }

    func testAStoppedCaptureKeepsTheRebuildSpentForTheSameDevice() throws {
        // A dictation that opened the microphone closes it when the rebuild ends it.
        _ = try lifecycle.start()
        recording = true
        feed(silence)
        lifecycle.stop()
        XCTAssertEqual(try lifecycle.start(), routeA)
        feed(silence)
        XCTAssertEqual(notices.count, 1, "the next dictation shows the notice")
        XCTAssertEqual(interruptions.count, 1)
    }

    func testOnlySilenceTriggersTheCheck() throws {
        _ = try lifecycle.start()
        recording = true
        for _ in 0..<40 { feed(sound) }
        XCTAssertEqual(interruptions.count, 0)
        XCTAssertEqual(notices, [])
    }

    private func showNotice() throws {
        _ = try lifecycle.start()
        recording = true
        feed(silence)
        lifecycle.performPendingRecoveryForTesting()
        recording = false
        feed(silence)
        XCTAssertEqual(notices.count, 1)
    }
}

private final class SampleFeedingBackend: AudioCaptureBackend {
    var onConfigurationChange: ((String) -> Void)?
    private var results: [Result<AudioInputRoute, Error>]
    private var handler: (([Float]) -> Void)?
    private(set) var startCount = 0

    init(results: [Result<AudioInputRoute, Error>]) {
        self.results = results
    }

    func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute {
        startCount += 1
        guard !results.isEmpty else { throw AudioCaptureFailure.noInput }
        let route = try results.removeFirst().get()
        handler = sampleHandler
        return route
    }

    func stop() {
        handler = nil
    }

    /// Stands in for the delivery thread: 16 kHz chunks of 0.1 s.
    func deliver(_ samples: [Float]) {
        var offset = 0
        while offset < samples.count {
            let end = min(offset + 1_600, samples.count)
            handler?(Array(samples[offset..<end]))
            offset = end
        }
    }
}

private final class SilentInputMonitor: DefaultAudioInputMonitoring {
    var onDefaultInputChanged: ((AudioObjectID?) -> Void)?

    func start() throws {}
    func stop() {}

    func emitChange(to deviceID: AudioObjectID?) {
        onDefaultInputChanged?(deviceID)
    }
}
