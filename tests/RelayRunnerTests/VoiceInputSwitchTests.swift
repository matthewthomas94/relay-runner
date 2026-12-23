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
    private var offersBoth = true
    private var cameraAnswers: [(Bool) -> Void] = []
    private var cameraNotices = 0
    private var downloadFailures = 0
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
                               canTurnOn: { self.camera == .granted },
                               downloadFailed: { self.downloadFailures += 1 }, defaults: defaults),
            download: VoiceModelDownload(files: installed ? [] : [missing],
                                         downloader: RelayDownloader(policy: policy, availableCapacity: { _ in nil }, sleep: { _ in })))
        return VoiceInputSwitch(model: model, environment: .init(
            currentConfig: { self.config }, apply: apply, camera: { self.camera },
            requestCamera: {
                self.cameraRequests += 1
                self.cameraAnswers.append($0)
            }, hasEnrolledWords: { self.hasEnrolledWords }, offersBoth: { self.offersBoth }))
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

    // MARK: RR-662, the session wheel

    private func pick(_ choice: VoiceInput, on input: VoiceInputSwitch) -> VoiceInputSwitch.Pick {
        input.pick(choice) { self.cameraNotices += 1 }
    }

    private func answerCamera(_ status: PermissionStatus) {
        camera = status
        cameraAnswers.removeFirst()(status == .granted)
    }

    private func wheel(_ input: VoiceInputSwitch, recording: VoiceInput? = nil) -> SessionWheelVoiceInput {
        SessionWheelVoiceInput(input, recording: recording)
    }

    func testAWheelClickChangesTheSettingAndSettingsChangesTheWheel() {
        let input = makeSwitch()
        for choice in [VoiceInput.trueWhisper, .both, .voice] {
            XCTAssertEqual(pick(choice, on: input), .accepted)
            XCTAssertEqual(config.voiceInput, choice)
            XCTAssertEqual(input.selected(in: config), choice, "what Settings shows")
            XCTAssertEqual(wheel(input).current, choice)
            XCTAssertNil(wheel(input).pending)
        }
        XCTAssertEqual(saves, 3)
        input.choose(.both, in: &config)
        XCTAssertEqual(wheel(input).current, .both)
        // A relaunch reads the saved setting.
        XCTAssertEqual(wheel(makeSwitch()).current, .both)
    }

    func testAClickDuringACaptureWaitsForItsEnd() {
        let input = makeSwitch()
        XCTAssertEqual(pick(.both, on: input), .accepted)
        let during = wheel(input, recording: .voice)
        XCTAssertEqual(during.current, .voice, "the capture still listens to the microphone")
        XCTAssertEqual(during.pending, .both)
        XCTAssertEqual(during.hoverAction(for: .both), "After this recording")
        XCTAssertEqual(wheel(input).current, .both, "the capture has ended")
        XCTAssertNil(wheel(input).pending)

        // Back again before it ends: nothing is left to change.
        XCTAssertEqual(pick(.voice, on: input), .accepted)
        XCTAssertEqual(wheel(input, recording: .voice), SessionWheelVoiceInput(input, recording: nil))
    }

    func testAWheelClickWithoutTheModelDownloadsAndAnotherTriesAgain() async throws {
        let input = makeSwitch(installed: false)
        XCTAssertEqual(pick(.both, on: input), .accepted)
        XCTAssertEqual(wheel(input).current, .voice)
        XCTAssertEqual(wheel(input).pending, .both)
        XCTAssertEqual(wheel(input).availability(of: .both), .downloading)
        try await waitForFailure(of: input)
        XCTAssertEqual(downloadFailures, 1, "the notch says so once")
        XCTAssertEqual(wheel(input).symbol(for: .both), .circleExclamationPoint)
        XCTAssertEqual(pick(.both, on: input), .accepted)
        XCTAssertEqual(wheel(input).availability(of: .both), .downloading, "a click tries again")

        XCTAssertEqual(pick(.voice, on: input), .accepted)
        XCTAssertNil(wheel(input).pending)
        XCTAssertEqual(config, SttConfig())
        XCTAssertEqual(downloadFailures, 1, "stopping a download is not a failure")
    }

    /// The model's files were deleted while its choice was on.
    func testAChoiceInEffectWithoutItsFilesDownloadsThemAgain() {
        config.true_whisper = true
        config.true_whisper_mode = .both
        let input = makeSwitch(installed: false)
        XCTAssertEqual(wheel(input).current, .both)
        XCTAssertTrue(wheel(input).takesClicks(.both))
        XCTAssertEqual(pick(.both, on: input), .accepted)
        XCTAssertEqual(wheel(input).availability(of: .both), .downloading)
        XCTAssertEqual(config.voiceInput, .both)
    }

    private func waitForFailure(of input: VoiceInputSwitch) async throws {
        for _ in 0..<500 {
            if case .downloadFailed = input.availability(of: .both) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("no failure")
    }

    func testAWheelClickAsksForTheCameraAndChangesOnlyOnceItIsAllowed() {
        camera = .notDetermined
        let input = makeSwitch()
        XCTAssertEqual(pick(.both, on: input), .askedForCamera)
        XCTAssertEqual(cameraRequests, 1)
        XCTAssertEqual(wheel(input).current, .voice)
        XCTAssertNil(wheel(input).pending)
        answerCamera(.granted)
        XCTAssertEqual(wheel(input).current, .both)
        XCTAssertEqual(cameraRequests, 1)
        XCTAssertEqual(cameraNotices, 0)
    }

    func testADeniedCameraChangesNothingAndSaysSo() {
        // Also without the model: there is nothing to download for.
        for installed in [true, false] {
            camera = .notDetermined
            cameraNotices = 0
            let input = makeSwitch(installed: installed)
            XCTAssertEqual(pick(.trueWhisper, on: input), .askedForCamera)
            answerCamera(.denied)
            XCTAssertEqual(cameraNotices, 1)
            XCTAssertNil(input.pending)
            XCTAssertEqual(config, SttConfig())

            let requests = cameraRequests
            XCTAssertEqual(pick(.both, on: input), .refused)
            XCTAssertEqual(cameraNotices, 2)
            XCTAssertEqual(cameraRequests, requests, "macOS does not ask twice")
            XCTAssertNil(input.pending)
            XCTAssertEqual(config, SttConfig())
            XCTAssertEqual(pick(.voice, on: input), .accepted, "Voice needs no camera")
        }
        XCTAssertEqual(saves, 0)
    }

    func testTheLastClickWinsOverALateCameraAnswer() {
        camera = .notDetermined
        let input = makeSwitch()
        XCTAssertEqual(pick(.both, on: input), .askedForCamera)
        XCTAssertEqual(pick(.trueWhisper, on: input), .askedForCamera)
        answerCamera(.granted)
        XCTAssertEqual(input.current, .voice)
        answerCamera(.granted)
        XCTAssertEqual(input.current, .trueWhisper)
    }

    func testBothThatThisMacCannotHoldIsNotOffered() {
        offersBoth = false
        let input = makeSwitch()
        XCTAssertFalse(wheel(input).isOffered(.both))
        XCTAssertTrue(wheel(input).isOffered(.trueWhisper))
        XCTAssertEqual(pick(.both, on: input), .refused)
        XCTAssertEqual(input.current, .voice)
        XCTAssertEqual(saves, 0)
    }

    func testTheFourWordModeWithoutWordsListensToTheMicrophone() {
        config.true_whisper = true
        config.true_whisper_mode = .commands
        let input = makeSwitch()
        XCTAssertEqual(wheel(input).current, .voice)
        XCTAssertEqual(wheel(input).pending, .trueWhisper)
        XCTAssertEqual(wheel(input).hoverAction(for: .trueWhisper), "Enrol words first")
        XCTAssertEqual(pick(.trueWhisper, on: input), .refused)
        hasEnrolledWords = true
        XCTAssertEqual(wheel(input).current, .trueWhisper)

        // Leaving the four words for sentences waits for the model.
        let sentences = makeSwitch(installed: false)
        sentences.chooseSentences(in: &config)
        XCTAssertEqual(wheel(sentences).availability(of: .trueWhisper), .downloading)
        XCTAssertEqual(wheel(sentences).pending, .trueWhisper)
        XCTAssertEqual(pick(.voice, on: sentences), .accepted)
        XCTAssertEqual(wheel(sentences).current, .voice)
    }

    func testBothHasANoteOnAMacWithLittleMemory() {
        XCTAssertNotNil(VoiceInputSwitch.bothMemoryNote(memory: 8 << 30))
        XCTAssertNil(VoiceInputSwitch.bothMemoryNote(memory: 16 << 30))
    }
}
