import XCTest
@testable import RelayRemote

/// RR-558: Phonon 2 on the phone with Apple's recognizer as the fallback:
/// which engine serves, the model's download and preparation, and the
/// snapshot partials and final text.
@MainActor
final class SpeechEngineTests: XCTestCase {
    // MARK: - Preference and selection

    private func freshDefaults() -> UserDefaults {
        let name = "SpeechEngineTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testPhononIsTheDefaultAndAChoicePersists() {
        let defaults = freshDefaults()
        XCTAssertEqual(SpeechEnginePreference(defaults: defaults).engine, .phonon)
        SpeechEnginePreference(defaults: defaults).engine = .apple
        XCTAssertEqual(SpeechEnginePreference(defaults: defaults).engine, .apple)
        SpeechEnginePreference(defaults: defaults).engine = .phonon
        XCTAssertEqual(SpeechEnginePreference(defaults: defaults).engine, .phonon)
    }

    func testPhononServesOnlyWhenChosenAndReady() {
        XCTAssertEqual(SpeechEngine.active(preference: .phonon, phononReady: true), .phonon)
        XCTAssertEqual(SpeechEngine.active(preference: .phonon, phononReady: false), .apple,
                       "Apple's recognizer serves while Phonon downloads, prepares or has failed")
        XCTAssertEqual(SpeechEngine.active(preference: .apple, phononReady: true), .apple)
        XCTAssertEqual(SpeechEngine.active(preference: .apple, phononReady: false), .apple)
    }

    func testAnExplicitAppleChoiceIsNeverOverridden() async {
        let phonon = PhononModel(loader: FakeLoader().loader, network: FakeNetwork().network, log: .silent)
        phonon.start()
        await phonon.settle()
        XCTAssertTrue(phonon.isLoaded)
        let apple = SpeechRecognizer(phonon: phonon, preference: { .apple })
        XCTAssertEqual(apple.activeEngine, .apple, "a ready Phonon does not replace an explicit Apple choice")
        let chosen = SpeechRecognizer(phonon: phonon, preference: { .phonon })
        XCTAssertEqual(chosen.activeEngine, .phonon)
    }

    func testTheRecognizerFallsBackToAppleUntilPhononIsReady() async {
        let fake = FakeLoader()
        fake.failLoad = .smoke
        let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent)
        let recognizer = SpeechRecognizer(phonon: phonon, preference: { .phonon })
        XCTAssertEqual(recognizer.activeEngine, .apple, "not started")
        phonon.start()
        await phonon.settle()
        XCTAssertEqual(recognizer.activeEngine, .apple, "failed")
        fake.failLoad = nil
        phonon.retry()
        await phonon.settle()
        XCTAssertEqual(recognizer.activeEngine, .phonon)
        XCTAssertEqual(SpeechRecognizer(preference: { .phonon }).activeEngine, .apple, "no Phonon model: Apple")
    }

    // MARK: - Download and preparation

    func testAFreshInstallDownloadsPreparesAndBecomesReady() async {
        let fake = FakeLoader()
        let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent)
        XCTAssertEqual(phonon.status, .idle)
        phonon.start()
        await phonon.settle()
        XCTAssertEqual(phonon.status, .ready)
        XCTAssertTrue(phonon.isLoaded)
        XCTAssertEqual(fake.downloads, [false])
        XCTAssertEqual(fake.loads, 1)
        XCTAssertEqual(PhononModel.Status.ready.settingsLine, "Phonon 2: ready.")
        XCTAssertTrue(PhononModel.Status.downloading(0.42).settingsLine.hasPrefix("Phonon 2: downloading 42%"))
        XCTAssertTrue(PhononModel.Status.preparing.settingsLine.hasPrefix("Phonon 2: preparing"))
    }

    func testAFailedDownloadShowsTheReasonAndRetryCarriesOn() async {
        let fake = FakeLoader()
        fake.failDownload = .offline
        let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent)
        phonon.start()
        await phonon.settle()
        XCTAssertEqual(phonon.status, .failed(PhononModel.Failure.offline.reason))
        XCTAssertFalse(phonon.isLoaded)
        XCTAssertTrue(phonon.status.settingsLine.contains("No internet connection."))
        phonon.start()
        await phonon.settle()
        XCTAssertEqual(fake.downloads.count, 1, "a failure waits for Retry")
        fake.failDownload = nil
        phonon.retry()
        await phonon.settle()
        XCTAssertEqual(phonon.status, .ready)
        XCTAssertEqual(fake.downloads, [false, false], "an interrupted download carries on with its files")
    }

    func testAFailedPreparationOrSmokeTestDownloadsAgainOnRetry() async {
        for failure in [PhononModel.Failure.preparation, .smoke] {
            let fake = FakeLoader()
            fake.cached = true
            fake.failLoad = failure
            let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent)
            phonon.start()
            await phonon.settle()
            XCTAssertEqual(phonon.status, .failed(failure.reason))
            XCTAssertEqual(fake.downloads, [], "a cached model is not downloaded")
            fake.failLoad = nil
            phonon.retry()
            await phonon.settle()
            XCTAssertEqual(phonon.status, .ready)
            XCTAssertEqual(fake.downloads, [true], "a broken cache is replaced")
        }
    }

    func testLowDataModeWaitsForWiFi() async throws {
        let fake = FakeLoader()
        let network = FakeNetwork()
        network.constrained = true
        let phonon = PhononModel(loader: fake.loader, network: network.network, log: .silent)
        phonon.start()
        try await waitFor { phonon.status == .waitingForWiFi }
        XCTAssertEqual(fake.downloads, [], "nothing is downloaded under Low Data Mode")
        XCTAssertTrue(phonon.status.settingsLine.contains("Low Data Mode"))
        network.constrained = false
        await phonon.settle()
        XCTAssertEqual(phonon.status, .ready)
        XCTAssertEqual(fake.downloads, [false])
    }

    func testReleaseFreesTheModelAndStartReloadsItWithoutDownloading() async {
        let fake = FakeLoader()
        let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent)
        phonon.start()
        await phonon.settle()
        let held = phonon.transcribe
        phonon.release()
        XCTAssertEqual(phonon.status, .idle)
        XCTAssertNil(phonon.transcribe)
        XCTAssertFalse(phonon.isLoaded)
        let text = try? await held?([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(text, "16000", "an utterance holding the model finishes after a release")
        fake.cached = true
        phonon.start()
        await phonon.settle()
        XCTAssertEqual(phonon.status, .ready)
        XCTAssertEqual(fake.downloads, [false], "only the first start downloaded")
        XCTAssertEqual(fake.loads, 2)
    }

    // MARK: - In memory only around speech (RR-559)

    private func loadedModel(_ fake: FakeLoader, idleDelay: Duration = .seconds(60)) async -> PhononModel {
        let phonon = PhononModel(loader: fake.loader, network: FakeNetwork().network, log: .silent, idleDelay: idleDelay)
        phonon.warm()
        await phonon.settle()
        return phonon
    }

    func testTheModelIsUnloadedAfterTheIdleDelayAndStaysReady() async throws {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake, idleDelay: .milliseconds(50))
        XCTAssertTrue(phonon.isLoaded)
        try await waitFor { !phonon.isLoaded }
        XCTAssertNil(phonon.transcribe)
        XCTAssertEqual(phonon.status, .ready, "Settings still reads ready: the files are cached and checked")
        phonon.warm()
        await phonon.settle()
        XCTAssertTrue(phonon.isLoaded, "the voice surface coming up loads it again")
        XCTAssertEqual(fake.downloads, [false], "without downloading")
        XCTAssertEqual(fake.loads, 2)
    }

    func testTheModelStaysLoadedWhileTheUserTalks() async throws {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake, idleDelay: .milliseconds(50))
        phonon.speechBegan()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(phonon.isLoaded, "no idle unload during an utterance")
        phonon.setBackground(true)
        XCTAssertTrue(phonon.isLoaded, "a recording in the background keeps the model")
        phonon.speechEnded()
        XCTAssertFalse(phonon.isLoaded, "and it goes as soon as the recording ends")
        XCTAssertEqual(phonon.status, .ready)
    }

    func testGoingToTheBackgroundUnloadsAtOnceAndADownloadCarriesOn() async throws {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake)
        phonon.setBackground(true)
        XCTAssertFalse(phonon.isLoaded)
        XCTAssertEqual(phonon.status, .ready)
        phonon.setBackground(false)
        XCTAssertFalse(phonon.isLoaded, "coming back does not load it: the voice surface or a press does")
        XCTAssertEqual(fake.loads, 1)

        // A first download finishing in the background is kept, not loaded.
        let fresh = FakeLoader()
        let downloading = PhononModel(loader: fresh.loader, network: FakeNetwork().network, log: .silent)
        downloading.setBackground(true)
        downloading.start()
        await downloading.settle()
        XCTAssertEqual(downloading.status, .ready)
        XCTAssertEqual(fresh.downloads, [false])
        XCTAssertFalse(downloading.isLoaded)
    }

    func testAnUtteranceStartingWhileTheModelIsUnloadedGetsPhonon() async throws {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake)
        phonon.setBackground(true)
        phonon.setBackground(false)
        XCTAssertFalse(phonon.isLoaded)
        let recognizer = SpeechRecognizer(phonon: phonon, preference: { .phonon })
        XCTAssertEqual(recognizer.activeEngine, .apple, "not in memory now")

        // The press: the model loads while the utterance opens, and the
        // utterance waits for it, its audio held by the tap meanwhile.
        fake.loadDelay = .milliseconds(100)
        recognizer.setTalking(true)
        XCTAssertFalse(phonon.isLoaded)
        await phonon.loaded(within: .seconds(5))
        XCTAssertEqual(recognizer.activeEngine, .phonon)
        let transcribe = try XCTUnwrap(phonon.transcribe)

        // Everything said from the press on is in the final text.
        let utterance = PhononUtterance(transcribe: transcribe) { _ in }
        utterance.append(seconds(1.5))
        let final = await utterance.finish()
        XCTAssertEqual(final, "24000")
        recognizer.setTalking(false)
        XCTAssertTrue(phonon.isLoaded, "kept for the idle delay after the utterance")
    }

    func testASlowReloadLeavesTheUtteranceToApple() async throws {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake)
        phonon.setBackground(true)
        phonon.setBackground(false)
        let recognizer = SpeechRecognizer(phonon: phonon, preference: { .phonon })
        fake.loadDelay = .milliseconds(300)
        recognizer.setTalking(true)
        let started = ContinuousClock.now
        await phonon.loaded(within: .milliseconds(50))
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(250), "the utterance is not kept waiting")
        XCTAssertEqual(recognizer.activeEngine, .apple, "Apple's recognizer takes this utterance")
        await phonon.settle()
        XCTAssertEqual(recognizer.activeEngine, .phonon, "and Phonon the next")
        XCTAssertEqual(phonon.status, .ready)
    }

    func testAnAppleChoiceNeverLoadsPhononForAnUtterance() async {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake)
        phonon.setBackground(true)
        phonon.setBackground(false)
        let recognizer = SpeechRecognizer(phonon: phonon, preference: { .apple })
        recognizer.setTalking(true)
        await phonon.settle()
        recognizer.setTalking(false)
        XCTAssertFalse(phonon.isLoaded)
        XCTAssertEqual(fake.loads, 1)
    }

    func testAFailedReloadShowsTheReasonAndRetryRecovers() async {
        let fake = FakeLoader()
        let phonon = await loadedModel(fake)
        phonon.setBackground(true)
        phonon.setBackground(false)
        fake.failLoad = .preparation
        phonon.warm()
        await phonon.settle()
        XCTAssertEqual(phonon.status, .failed(PhononModel.Failure.preparation.reason))
        XCTAssertFalse(phonon.isLoaded)
        fake.failLoad = nil
        phonon.retry()
        await phonon.settle()
        XCTAssertTrue(phonon.isLoaded)
    }

    func testDownloadProgressIsOneFractionAcrossTheComponents() {
        let progress = PhononDownloadProgress()
        XCTAssertEqual(progress.overall(fraction: 0, isListing: true, isCompiling: false), 0)
        // The preprocessor is tiny; the encoder is most of the bytes.
        let afterPreprocessor = progress.overall(fraction: 1, isListing: false, isCompiling: true)
        XCTAssertLessThan(afterPreprocessor, 0.01)
        XCTAssertEqual(progress.overall(fraction: 0, isListing: true, isCompiling: false), afterPreprocessor,
                       "the next component starting from zero does not go backwards")
        let halfEncoder = progress.overall(fraction: 0.25, isListing: false, isCompiling: false)
        XCTAssertEqual(halfEncoder, 0.45, accuracy: 0.02)
        _ = progress.overall(fraction: 1, isListing: false, isCompiling: true)
        _ = progress.overall(fraction: 0, isListing: true, isCompiling: false)
        _ = progress.overall(fraction: 1, isListing: false, isCompiling: true)
        _ = progress.overall(fraction: 0, isListing: true, isCompiling: false)
        XCTAssertEqual(progress.overall(fraction: 1, isListing: false, isCompiling: true), 1, accuracy: 0.0001)
    }

    // MARK: - Snapshot partials and the final text

    private func seconds(_ value: Double) -> [Float] {
        [Float](repeating: 0.1, count: Int(value * Double(PhononTranscript.sampleRate)))
    }

    func testSnapshotsWaitForASecondThenEveryHalfSecond() {
        var transcript = PhononTranscript()
        transcript.append(seconds(0.9))
        XCTAssertNil(transcript.nextSnapshot())
        transcript.append(seconds(0.1))
        XCTAssertEqual(transcript.nextSnapshot(), 0..<16_000)
        transcript.apply("hello", for: 0..<16_000)
        XCTAssertEqual(transcript.text, "hello")
        transcript.append(seconds(0.4))
        XCTAssertNil(transcript.nextSnapshot(), "less than half a second since the last snapshot")
        transcript.append(seconds(0.1))
        XCTAssertEqual(transcript.nextSnapshot(), 0..<24_000)
        transcript.apply("hello there", for: 0..<24_000)
        XCTAssertEqual(transcript.text, "hello there", "a snapshot refines the segment's text")
    }

    func testAFullSegmentIsCommittedAndTheNextOneBegins() {
        var transcript = PhononTranscript()
        transcript.append(seconds(15.5))
        let segment = PhononTranscript.segmentSamples
        XCTAssertEqual(transcript.nextSnapshot(), 0..<segment, "a snapshot is at most one model window")
        transcript.apply("first part", for: 0..<segment)
        XCTAssertNil(transcript.nextSnapshot(), "the new segment waits for its first second")
        transcript.append(seconds(0.5))
        XCTAssertEqual(transcript.nextSnapshot(), segment..<(segment + 16_000))
        transcript.apply("second", for: segment..<(segment + 16_000))
        XCTAssertEqual(transcript.text, "first part second")
        transcript.apply("stale", for: 0..<16_000)
        XCTAssertEqual(transcript.text, "first part second", "a snapshot of an old segment is ignored")
    }

    func testSilencePhrasesAreDroppedAndShortAudioIsPadded() {
        XCTAssertNil(PhononTranscript.meaningful("  Thank you. "))
        XCTAssertNil(PhononTranscript.meaningful(""))
        XCTAssertEqual(PhononTranscript.meaningful(" open  the board "), "open the board")
        var transcript = PhononTranscript()
        transcript.append(seconds(0.3))
        XCTAssertEqual(transcript.finalAudio.count, PhononTranscript.minimumSamples)
    }

    func testPartialsComeFromSnapshotsAndTheFinalFromTheWholeUtterance() async {
        let fake = FakeRecognizer()
        let partials = Partials()
        let utterance = PhononUtterance(transcribe: fake.transcribe) { partials.append($0) }
        utterance.append(seconds(1))
        await utterance.snapshot()
        utterance.append(seconds(0.5))
        await utterance.snapshot()
        XCTAssertEqual(partials.values, ["heard 16000", "heard 24000"])
        utterance.append(seconds(0.2))
        let final = await utterance.finish()
        XCTAssertEqual(final, "heard 27200", "the final text is one transcription of everything heard")
        XCTAssertEqual(fake.calls.last, 27_200)
    }

    func testAFailedFinalKeepsTheLatestPartialAndSilenceSendsNothing() async {
        let fake = FakeRecognizer()
        let utterance = PhononUtterance(transcribe: fake.transcribe) { _ in }
        utterance.append(seconds(1))
        await utterance.snapshot()
        fake.fails = true
        let final = await utterance.finish()
        XCTAssertEqual(final, "heard 16000")

        let empty = PhononUtterance(transcribe: fake.transcribe) { _ in }
        let nothing = await empty.finish()
        XCTAssertEqual(nothing, "")

        let quiet = FakeRecognizer()
        quiet.reply = { _ in "Thank you." }
        let silent = PhononUtterance(transcribe: quiet.transcribe) { _ in }
        silent.append(seconds(2))
        let dropped = await silent.finish()
        XCTAssertEqual(dropped, "")
    }

    func testTheLoopPublishesPartialsWhileTalking() async throws {
        let fake = FakeRecognizer()
        let partials = Partials()
        let utterance = PhononUtterance(transcribe: fake.transcribe) { partials.append($0) }
        utterance.start(step: .milliseconds(10))
        utterance.append(seconds(1.5))
        try await waitFor { !partials.values.isEmpty }
        _ = await utterance.finish()
        let count = partials.values.count
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(partials.values.count, count, "no partial after the utterance ended")
    }

    // MARK: - Helpers

    private func waitFor(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(5)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The model's download and load, without the network or the Neural Engine.
private final class FakeLoader: @unchecked Sendable {
    private let lock = NSLock()
    private var _cached = false
    private var _downloads: [Bool] = []
    private var _loads = 0
    private var _failDownload: PhononModel.Failure?
    private var _failLoad: PhononModel.Failure?
    private var _loadDelay: Duration?

    var loadDelay: Duration? { get { lock.withLock { _loadDelay } } set { lock.withLock { _loadDelay = newValue } } }
    var cached: Bool { get { lock.withLock { _cached } } set { lock.withLock { _cached = newValue } } }
    var downloads: [Bool] { lock.withLock { _downloads } }
    var loads: Int { lock.withLock { _loads } }
    var failDownload: PhononModel.Failure? {
        get { lock.withLock { _failDownload } } set { lock.withLock { _failDownload = newValue } }
    }
    var failLoad: PhononModel.Failure? {
        get { lock.withLock { _failLoad } } set { lock.withLock { _failLoad = newValue } }
    }

    var loader: PhononModel.Loader {
        PhononModel.Loader(
            needsDownload: { !self.cached },
            download: { force, progress in
                let failure: PhononModel.Failure? = self.lock.withLock {
                    self._downloads.append(force)
                    return self._failDownload
                }
                progress(0.5)
                if let failure { throw failure }
                self.cached = true
            },
            load: {
                let failure: PhononModel.Failure? = self.lock.withLock {
                    self._loads += 1
                    return self._failLoad
                }
                if let delay = self.loadDelay { try? await Task.sleep(for: delay) }
                if let failure { throw failure }
                return { samples in "\(samples.count)" }
            }
        )
    }
}

/// Low Data Mode, switched by the test.
private final class FakeNetwork: @unchecked Sendable {
    private let lock = NSLock()
    private var _constrained = false
    var constrained: Bool {
        get { lock.withLock { _constrained } } set { lock.withLock { _constrained = newValue } }
    }

    var network: PhononModel.Network {
        PhononModel.Network(
            isConstrained: { self.constrained },
            waitUntilUnconstrained: { await self.wait(for: false) },
            waitUntilConstrained: { await self.wait(for: true) }
        )
    }

    private func wait(for wanted: Bool) async {
        while constrained != wanted, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Answers with how many samples it heard.
private final class FakeRecognizer: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Int] = []
    private var _fails = false
    var reply: @Sendable (Int) -> String = { "heard \($0)" }
    var calls: [Int] { lock.withLock { _calls } }
    var fails: Bool { get { lock.withLock { _fails } } set { lock.withLock { _fails = newValue } } }

    var transcribe: PhononModel.Transcribe {
        { samples in
            let fails = self.lock.withLock {
                self._calls.append(samples.count)
                return self._fails
            }
            if fails { throw PhononModel.Failure.smoke }
            return self.reply(samples.count)
        }
    }
}

private final class Partials: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [String] = []
    var values: [String] { lock.withLock { _values } }
    func append(_ value: String) { lock.withLock { _values.append(value) } }
}
