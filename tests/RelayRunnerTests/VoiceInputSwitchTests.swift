import XCTest
@testable import relay_runner

/// RR-663: the one place that reads and changes what voice input listens to.
@MainActor
final class VoiceInputSwitchTests: XCTestCase {
    private var config = SttConfig()
    private var saves = 0
    private var camera = PermissionStatus.granted
    private var cameraRequests = 0
    private var hasEnrolledWords = false
    private var defaults: UserDefaults!
    private var suite: String!
    private var folder: URL!

    override func setUp() async throws {
        suite = "rr663-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// With the model installed, or missing and impossible to fetch.
    private func makeSwitch(installed: Bool = true) -> VoiceInputSwitch {
        let missing = RelayDownloadFile(
            name: "encoder", url: URL(string: "http://127.0.0.1:9/encoder")!, destination: folder.appendingPathComponent("encoder"),
            size: 8, sha256: String(repeating: "0", count: 64))
        let apply: (SttConfig) -> Void = { self.config = $0; self.saves += 1 }
        var policy = RelayDownloader.Policy()
        policy.maxFailuresWithoutProgress = 1
        let model = LipReadingModelInstall(
            environment: .init(currentConfig: { self.config }, apply: apply, stopService: {},
                               canTurnOn: { self.camera == .granted }, defaults: defaults),
            download: VoiceModelDownload(files: installed ? [] : [missing],
                                         downloader: RelayDownloader(policy: policy, availableCapacity: { _ in nil }, sleep: { _ in })))
        return VoiceInputSwitch(model: model, environment: .init(
            currentConfig: { self.config }, apply: apply, camera: { self.camera },
            requestCamera: { self.cameraRequests += 1 }, hasEnrolledWords: { self.hasEnrolledWords }))
    }

    func testEachChoiceIsSavedOnceAndReadsBack() {
        let input = makeSwitch()
        for choice in [VoiceInput.both, .trueWhisper, .voice, .trueWhisper, .both, .voice] {
            let before = saves
            input.choose(choice)
            XCTAssertEqual(input.current, choice)
            XCTAssertNil(input.pending)
            XCTAssertEqual(saves, before + 1)
            input.choose(choice)
            XCTAssertEqual(saves, before + 1, "choosing the current one saves nothing")
        }
        XCTAssertEqual(cameraRequests, 0)
    }

    func testAChoiceWithoutTheModelIsPendingAndVoiceDropsIt() async throws {
        let input = makeSwitch(installed: false)
        XCTAssertEqual(input.availability(of: .voice), .ready)
        XCTAssertEqual(input.availability(of: .both), .needsDownload)
        input.choose(.both)
        XCTAssertEqual(input.current, .voice)
        XCTAssertEqual(input.pending, .both)
        XCTAssertEqual(input.selected(in: config), .both)
        for _ in 0..<500 {
            if case .downloadFailed = input.availability(of: .both) { break }
            XCTAssertEqual(input.availability(of: .both), .downloading)
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .downloadFailed = input.availability(of: .both) else { return XCTFail("no failure") }
        XCTAssertEqual(input.pending, .both, "the choice waits for another try")
        input.choose(.both)
        XCTAssertEqual(input.availability(of: .both), .downloading, "choosing it again tries again")

        input.choose(.voice)
        XCTAssertNil(input.pending)
        XCTAssertEqual(config, SttConfig())
        XCTAssertEqual(saves, 0)
    }

    func testTheCameraIsAskedForAndTheChoiceWaitsForIt() {
        camera = .notDetermined
        let input = makeSwitch()
        XCTAssertEqual(input.availability(of: .both), .needsCamera)
        input.choose(.both)
        XCTAssertEqual(cameraRequests, 1)
        XCTAssertEqual(input.pending, .both)
        XCTAssertEqual(input.current, .voice, "the microphone goes on meanwhile")

        camera = .granted
        input.model.resumeIfChosen()
        XCTAssertEqual(input.current, .both)
        XCTAssertNil(input.pending)

        camera = .denied
        XCTAssertEqual(input.availability(of: .trueWhisper), .cameraDenied)
    }

    func testTheFourWordModeComesBackForSomeoneWhoEnrolledWords() {
        hasEnrolledWords = true
        let input = makeSwitch(installed: false)
        input.choose(.trueWhisper)
        XCTAssertEqual(config.true_whisper_mode, .commands)
        XCTAssertEqual(input.current, .trueWhisper)
        XCTAssertEqual(input.availability(of: .trueWhisper), .ready, "it needs no model")
        input.choose(.voice)
        XCTAssertEqual(config.true_whisper_mode, .commands)

        // Without words it could read nothing, so True Whisper means sentences.
        hasEnrolledWords = false
        let sentences = makeSwitch()
        sentences.choose(.trueWhisper)
        XCTAssertEqual(config.true_whisper_mode, .sentences)
    }

    func testBothHasANoteOnAMacWithLittleMemory() {
        XCTAssertNotNil(VoiceInputSwitch.bothMemoryNote(memory: 8 << 30))
        XCTAssertNil(VoiceInputSwitch.bothMemoryNote(memory: 16 << 30))
    }
}
