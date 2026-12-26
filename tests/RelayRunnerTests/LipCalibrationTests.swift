import SwiftUI
import XCTest
@testable import relay_runner
@testable import TrueWhisper

/// RR-665: recording and training against the real `relay-lipread` in its test
/// mode, with synthetic frames for the camera and a folder of its own. Skips
/// when the binary is not built.
@MainActor
final class LipCalibrationTests: XCTestCase {
    /// A camera whose frames the test sends.
    private final class Camera: SentenceFrameSource, @unchecked Sendable {
        var onFrame: ((SentenceFrame) -> Void)?
        private let lock = NSLock()
        private var _isRunning = false
        private var _starts = 0
        private let error: Error?
        private var index = 0
        var isRunning: Bool { lock.withLock { _isRunning } }
        var starts: Int { lock.withLock { _starts } }

        init(error: Error? = nil) { self.error = error }

        func start() throws {
            if let error { throw error }
            lock.withLock { _isRunning = true; _starts += 1 }
        }

        func stop() { lock.withLock { _isRunning = false } }

        /// A still mouth, a mouthing and the pause that ends it.
        func mouth(seconds: Double = 1.8, luma: UInt8 = 200) {
            send(18, luma: luma) { _ in 4 }
            send(Int(seconds * 30), luma: luma) { $0 % 4 < 2 ? 12 : 4 }
            send(39, luma: luma) { _ in 4 }
        }

        func send(_ count: Int, luma: UInt8 = 200, opening: (Int) -> Double?) {
            let pixels = Data(repeating: luma, count: 256 * 256)
            for i in 0..<count {
                onFrame?(SentenceFrame(time: 100 + Double(index) / 30, width: 256, height: 256, luma: pixels,
                                       anchors: opening(i).map(LipCalibrationTests.face)))
                index += 1
            }
        }
    }

    private nonisolated static func face(opening: Double) -> FaceAnchors {
        let points = { (count: Int, x: Double) in (0..<count).map { CGPoint(x: x + Double($0), y: 0) } }
        var face = FaceAnchors(imageLeftEye: points(6, 0), imageRightEye: points(6, 50), nose: points(8, 20),
                               outerLips: points(14, 20), innerLips: points(6, 20))!
        face.rightEye = CGPoint(x: 102.074, y: 94.272)
        face.leftEye = CGPoint(x: 156.361, y: 93.578)
        face.noseBase = CGPoint(x: 129.004, y: 135.903)
        face.mouth = CGPoint(x: 129.313, y: 157.823)
        face.lipOpening = opening
        face.mouthWidth = 50
        face.eyeDistance = 100
        return face
    }

    private var binary: URL!
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var isModelInstalled = true
    private var serviceStops = 0
    private var turnedOn = 0
    private var finishes = 0
    private var camera: Camera!
    private var folder: URL { root.appendingPathComponent("calibration") }

    override func setUp() async throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = ProcessInfo.processInfo.environment["RELAY_RUST_BIN_DIR"] ?? repository.appendingPathComponent("rust/target/debug").path
        binary = URL(fileURLWithPath: bin).appendingPathComponent("relay-lipread")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "relay-lipread is not built in \(bin)")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rr665-\(UUID().uuidString.prefix(8))")
        let model = root.appendingPathComponent("model")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        for name in ["encoder", "decoder"] { try Data(name.utf8).write(to: model.appendingPathComponent("\(name).safetensors")) }
        suite = "rr665-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        isModelInstalled = true
        serviceStops = 0
        turnedOn = 0
        finishes = 0
        camera = Camera()
    }

    override func tearDown() async throws {
        if let suite { defaults.removePersistentDomain(forName: suite) }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func variables(_ more: [String: String] = [:]) -> [String: String] {
        ProcessInfo.processInfo.environment.merging([
            "RELAY_LIPREAD_TEST_MODE": "1", "RELAY_LIPREAD_CALIBRATION_DIR": folder.path,
            "RELAY_LIPREAD_MODEL_DIR": root.appendingPathComponent("model").path,
        ]) { $1 }.merging(more) { $1 }
    }

    /// A launch of the app: its state is the folder and the defaults.
    private func launch(_ more: [String: String] = [:], retryDelay: TimeInterval = 0.2) async -> LipCalibration {
        let calibration = LipCalibration(environment: .init(
            binary: binary, variables: variables(more), isModelInstalled: { [unowned self] in isModelInstalled },
            stopService: { [unowned self] in serviceStops += 1 },
            turnedOn: { [unowned self] in turnedOn += 1 }, retryDelay: retryDelay, defaults: defaults))
        await withCheckedContinuation { done in calibration.refresh { done.resume() } }
        return calibration
    }

    private func recorder(_ calibration: LipCalibration) -> LipCalibrationRecorder {
        LipCalibrationRecorder(calibration: calibration, makeSource: { [unowned self] in camera },
                               onFinish: { [unowned self] in finishes += 1 })
    }

    private func waitUntil(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Not reached: \(what)", line: line)
        throw CancellationError()
    }

    private func begin(_ recorder: LipCalibrationRecorder) async throws {
        recorder.start()
        try await waitUntil("the recorder") { recorder.isReady && camera.isRunning }
        recorder.begin()
    }

    /// Takes as the recorder stores them, without going through it.
    private func writeTakes(_ sentences: some Sequence<LipCalibration.Sentence>, from first: Int = 1) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (index, sentence) in sentences.enumerated() {
            let header = #"{"text": "\#(sentence.plain)", "test": \#(sentence.test), "frames": 10}"#
            try (Data(header.utf8) + [10] + Data(count: 10 * 2 * 96 * 96))
                .write(to: folder.appendingPathComponent(String(format: "%06d.take", first + index)))
        }
    }

    private func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) ?? [] }

    // MARK: - Recording

    func testRecordingToTheEndTrainsByItself() async throws {
        let calibration = await launch(["RELAY_LIPREAD_TEST_TRAIN_MS": "1000"])
        XCTAssertEqual(calibration.state, .notCalibrated)
        XCTAssertEqual(calibration.sentences.count, 28)
        let recorder = recorder(calibration)
        try await begin(recorder)
        for number in 1...28 {
            XCTAssertEqual(recorder.number, number)
            XCTAssertEqual(recorder.sentence, calibration.sentences[number - 1])
            camera.mouth()
            try await waitUntil("take \(number)") { calibration.takes.count == number }
            XCTAssertNil(recorder.hint)
        }
        XCTAssertEqual(finishes, 1)
        try await waitUntil("the camera to go off") { !camera.isRunning }

        // The screen closes; nothing holds the recorder any more.
        calibration.trainIfNeeded()
        XCTAssertEqual(calibration.state, .training)
        try await waitUntil("progress") { calibration.trainingProgress > 0.3 }
        try await waitUntil("the result") { calibration.state != .training }
        guard case .calibrated(let outcome) = calibration.state else { return XCTFail("\(calibration.state)") }
        XCTAssertTrue(outcome.isOn && outcome.helped)
        XCTAssertEqual([outcome.standardErrors, outcome.personalErrors], [6, 2])
        let again = await launch()
        XCTAssertEqual(again.state, calibration.state)
        XCTAssertEqual(turnedOn, 1, "said once, not at every launch")
        XCTAssertFalse(defaults.bool(forKey: LipCalibration.newTakesKey))
    }

    func testStoppedHalfWayItGoesOnFromTheSameSentenceAfterARelaunch() async throws {
        let calibration = await launch()
        var recorder: LipCalibrationRecorder? = recorder(calibration)
        try await begin(recorder!)
        for number in 1...2 {
            camera.mouth()
            try await waitUntil("take \(number)") { calibration.takes.count == number }
        }
        recorder!.stop()
        recorder = nil
        try await waitUntil("the camera to go off") { !camera.isRunning }
        XCTAssertEqual(calibration.state, .partlyRecorded(2))
        XCTAssertEqual(finishes, 0)

        let relaunched = await launch()
        XCTAssertEqual(relaunched.state, .partlyRecorded(2))
        let next = self.recorder(relaunched)
        try await begin(next)
        XCTAssertEqual(next.number, 3)
        XCTAssertEqual(next.sentence, relaunched.sentences[2])
        XCTAssertFalse(next.canRedo, "relay-lipread discards only what was kept since it started")
        camera.mouth()
        try await waitUntil("take 3") { relaunched.takes.count == 3 }
        next.stop()
        XCTAssertEqual(files(), ["000001.take", "000002.take", "000003.take"])
    }

    func testTheLastSentenceCanBeRedone() async throws {
        let calibration = await launch()
        let recorder = recorder(calibration)
        try await begin(recorder)
        XCTAssertFalse(recorder.canRedo)
        camera.mouth()
        try await waitUntil("take 1") { calibration.takes.count == 1 }
        XCTAssertTrue(recorder.canRedo)
        recorder.redo()
        try await waitUntil("the first sentence again") { calibration.takes.isEmpty }
        XCTAssertEqual(recorder.number, 1)
        XCTAssertFalse(recorder.canRedo)
        XCTAssertEqual(files(), [])
        camera.mouth()
        try await waitUntil("take 1 again") { calibration.takes.count == 1 }
        XCTAssertEqual(calibration.takes.first?.text, calibration.sentences[0].plain)
        recorder.stop()
    }

    func testEveryReasonForAnUnusableTakeShowsItsHint() async throws {
        let calibration = await launch()
        let recorder = recorder(calibration)
        try await begin(recorder)
        let mouthing = { (i: Int) -> Double? in i % 4 < 2 ? 12 : 4 }
        let takes: [(LipCalibrationRecorder.Hint, () -> Void)] = [
            (.tooShort, { [camera] in camera!.mouth(seconds: 0.4) }),
            (.tooDark, { [camera] in camera!.mouth(luma: 10) }),
            (.tooLong, { [camera] in camera!.mouth(seconds: 14) }),
            (.faceLost, { [camera] in
                camera!.send(18) { _ in 4 }
                camera!.send(40, opening: mouthing)
                camera!.send(45) { _ in nil }
            }),
            (.hardlyMoved, { [camera] in camera!.send(330) { _ in 4 } }),
            (.noFace, { [camera] in camera!.send(100) { _ in nil } }),
        ]
        for (hint, take) in takes {
            take()
            try await waitUntil("\(hint)") { recorder.hint == hint }
        }
        XCTAssertEqual(Set(takes.map(\.0.text)).count, 6)
        XCTAssertEqual(recorder.number, 1)
        // The face is back, and then the sentence is mouthed.
        camera.send(3) { _ in 4 }
        try await waitUntil("the hint to go") { recorder.hint == nil }
        camera.mouth()
        try await waitUntil("the take") { calibration.takes.count == 1 }
        recorder.stop()
    }

    func testThePersonFollowsTheFace() async throws {
        let recorder = recorder(await launch())
        recorder.start()
        try await waitUntil("the recorder") { recorder.isReady && camera.isRunning }
        XCTAssertEqual(recorder.person(at: 0, reduceMotion: true).presence, 0)
        camera.send(3) { _ in 4 }
        var time = 0.0
        try await waitUntil("the person to be there") {
            time += 1.0 / 30
            return recorder.person(at: time, reduceMotion: true).presence > 0.9
        }
        XCTAssertEqual(recorder.phase, .placing, "nothing is recorded before Start")
        recorder.stop()
    }

    func testACameraThatDoesNotOpenSaysSo() async throws {
        camera = Camera(error: LipCaptureError.noCamera)
        let recorder = recorder(await launch())
        recorder.start()
        try await waitUntil("the failure") { recorder.phase == .failed("No camera was found.") }
        camera = Camera()
        recorder.restart()
        try await waitUntil("the recorder") { recorder.isReady && camera.isRunning }
        XCTAssertEqual(recorder.phase, .placing)
        recorder.stop()
    }

    // MARK: - Training

    func testTrainingWaitsForTheModel() async throws {
        isModelInstalled = false
        let calibration = await launch()
        try writeTakes(calibration.sentences)
        calibration.resume()
        try await waitUntil("the takes") { calibration.state == .waitingForModel }
        // The download is done.
        isModelInstalled = true
        calibration.resume()
        try await waitUntil("the result") { if case .calibrated = calibration.state { true } else { false } }
    }

    func testTrainingGivesWayToLiveLipReading() async throws {
        let calibration = await launch(["RELAY_LIPREAD_TEST_TRAIN_MS": "2000"])
        try writeTakes(calibration.sentences)
        calibration.resume()
        try await waitUntil("the training") { calibration.state == .training && calibration.trainingProgress > 0.1 }

        let live = LipReadingProcess(binary: binary, environment: variables())
        let ready = expectation(description: "live lip reading")
        live.onEvent = { if $0["event"] as? String == "ready" { ready.fulfill() } }
        try live.start()
        await fulfillment(of: [ready], timeout: 10)
        try await waitUntil("the training to wait") { calibration.state == .waitingForLipReading }
        // It asks again in vain meanwhile, and that does not show.
        for _ in 0..<60 {
            XCTAssertEqual(calibration.state, .waitingForLipReading)
            try await Task.sleep(for: .milliseconds(10))
        }
        live.stop()
        try await waitUntil("the result") { if case .calibrated = calibration.state { true } else { false } }
    }

    func testAQuitDuringTrainingLosesNothing() async throws {
        let calibration = await launch(["RELAY_LIPREAD_TEST_TRAIN_MS": "10000"])
        try writeTakes(calibration.sentences)
        calibration.resume()
        try await waitUntil("the training") { calibration.trainingProgress > 0 }
        // As the model's removal does, and as the end of the app does by itself.
        isModelInstalled = false
        await withCheckedContinuation { done in calibration.stopTraining { done.resume() } }
        XCTAssertEqual(calibration.state, .waitingForModel)
        XCTAssertEqual(files().filter { $0.hasSuffix(".take") }.count, 28)
        isModelInstalled = true
        let relaunched = await launch()
        try await waitUntil("the result") { if case .calibrated = relaunched.state { true } else { false } }
    }

    func testAnotherRoundTrainsAgainOnlyWhenItIsComplete() async throws {
        let calibration = await launch(["RELAY_LIPREAD_TEST_PERSONAL_ERRORS": "5"])
        try writeTakes(calibration.sentences)
        calibration.resume()
        try await waitUntil("the result") { if case .calibrated = calibration.state { true } else { false } }
        XCTAssertEqual(calibration.outcome?.helped, false)
        XCTAssertEqual(calibration.outcome?.isOn, false)
        XCTAssertEqual(turnedOn, 0)

        let recorder = recorder(calibration)
        try await begin(recorder)
        XCTAssertEqual(recorder.number, 1)
        camera.mouth()
        try await waitUntil("take 29") { calibration.takes.count == 29 }
        recorder.stop()
        XCTAssertEqual(calibration.state, .partlyRecorded(1))
        XCTAssertNotNil(calibration.outcome, "the first result stays in use")

        // The app quits before the training of the second round.
        try writeTakes(calibration.sentences.dropFirst(), from: 30)
        let relaunched = await launch()
        try await waitUntil("the new result") { relaunched.outcome?.helped == true }
        XCTAssertEqual(relaunched.outcome?.isOn, true)
        XCTAssertEqual(turnedOn, 1)
    }

    func testAFailedTrainingIsTriedAgainOnRequest() async throws {
        let calibration = await launch()
        try writeTakes(calibration.sentences)
        // In the way of the result, which relay-lipread writes last.
        let obstacle = folder.appendingPathComponent("calibration.json.new")
        try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
        calibration.resume()
        try await waitUntil("the failure") { calibration.state == .trainingFailed }
        try FileManager.default.removeItem(at: obstacle)
        calibration.retryTraining()
        try await waitUntil("the result") { if case .calibrated = calibration.state { true } else { false } }
    }

    // MARK: - Deleting

    func testDeletingRemovesEverythingAndThePersonalReader() async throws {
        let calibration = await launch()
        try writeTakes(calibration.sentences)
        calibration.resume()
        try await waitUntil("the result") { calibration.outcome?.isOn == true }
        XCTAssertTrue(files().contains { $0.hasPrefix("adapter-") })
        calibration.delete()
        try await waitUntil("the deletion") { calibration.state == .notCalibrated }
        XCTAssertEqual(serviceStops, 1, "a running service still reads with the deleted one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(calibration.deletionFailed)
    }

    func testWithoutACalibrationNothingRunsAtLaunch() async throws {
        let calibration = LipCalibration(environment: .init(
            binary: URL(fileURLWithPath: "/usr/bin/false"), variables: variables(), isModelInstalled: { true },
            stopService: {}, defaults: defaults))
        calibration.resume()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(calibration.state, .unknown)
        XCTAssertEqual(LipCalibration(environment: .init(
            binary: nil, isModelInstalled: { true }, stopService: {}, defaults: defaults)).state, .unavailable)
    }
}

/// What the row in Settings says for each state.
final class LipCalibrationRowTests: XCTestCase {
    private typealias Row = LipCalibrationRowPresentation
    private let helped = LipCalibration.Outcome(words: 60, standardErrors: 11, personalErrors: 5, isOn: true, helped: true)

    private func row(
        _ state: LipCalibration.State, outcome: LipCalibration.Outcome? = nil, camera: PermissionStatus = .granted,
        installed: Bool = true, downloading: Bool = false, deletionFailed: Bool = false
    ) -> Row {
        Row(state: state, total: 28, outcome: outcome, camera: camera, isModelInstalled: installed,
            isModelDownloading: downloading, deletionFailed: deletionFailed)
    }

    func testEveryState() {
        XCTAssertEqual(row(.notCalibrated).description, "Mouth 28 short sentences to make lip reading more accurate for you.")
        XCTAssertEqual(row(.notCalibrated).controls, .init(main: .calibrate, canDelete: false))
        XCTAssertEqual(row(.partlyRecorded(12)).description, "12 of 28 sentences recorded.")
        XCTAssertEqual(row(.partlyRecorded(12)).controls, .init(main: .carryOn, canDelete: true))
        XCTAssertEqual(row(.waitingForModel, installed: false, downloading: true).description,
                       "All 28 recorded. Training starts once the lip-reading model has downloaded.")
        XCTAssertTrue(row(.waitingForModel, installed: false).description.contains("choose Lip reading or Both"),
                      "nothing downloads by itself")
        XCTAssertEqual(row(.waitingForLipReading).controls.main, .waiting)
        XCTAssertEqual(row(.training).description, "Training your lip reader in the background.")
        XCTAssertEqual(row(.training).controls, .init(main: .progress, canDelete: false))
        XCTAssertEqual(row(.trainingFailed).controls.main, .retryTraining)
    }

    func testTheResultInWordsOfAHundred() {
        XCTAssertEqual(row(.calibrated(helped), outcome: helped).description, "On. Gets 8 words in 100 wrong, down from 18.")
        XCTAssertEqual(row(.calibrated(helped), outcome: helped).controls, .init(main: .calibrateAgain, canDelete: true))
        var other = helped
        other.isOn = false
        XCTAssertTrue(row(.calibrated(other), outcome: other, installed: false).description.hasPrefix("Turns on with the lip-reading model."))
        XCTAssertTrue(row(.calibrated(other), outcome: other).description.hasPrefix("Off"))
        other.helped = false
        XCTAssertEqual(row(.calibrated(other), outcome: other).description,
                       "It didn't read you any better, so lip reading stays as it was.")
        XCTAssertEqual(row(.partlyRecorded(3), outcome: helped).description,
                       "On. Gets 8 words in 100 wrong, down from 18. 3 of 28 sentences recorded again.")
    }

    func testWithoutTheCameraItSaysWhatIsMissing() {
        XCTAssertEqual(row(.notCalibrated, camera: .denied).description, "Relay Runner can't use the camera.")
        XCTAssertEqual(row(.notCalibrated, camera: .denied).controls.main, .openSystemSettings)
        XCTAssertEqual(row(.notCalibrated, camera: .notDetermined).controls.main, .allowCamera)
        let partly = row(.partlyRecorded(12), camera: .denied)
        XCTAssertEqual(partly.description, "12 of 28 sentences recorded. Relay Runner can't use the camera.")
        XCTAssertTrue(partly.controls.canDelete, "deleting needs no camera")
        XCTAssertEqual(row(.training, camera: .denied), row(.training), "training needs no camera")
    }

    func testAFailedDeletionIsSaid() {
        XCTAssertTrue(row(.partlyRecorded(1), deletionFailed: true).description.hasPrefix("The calibration couldn't be deleted."))
    }
}
