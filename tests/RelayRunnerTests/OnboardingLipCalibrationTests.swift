import AppKit
import SwiftUI
import TrueWhisper
import XCTest
@testable import relay_runner

/// RR-666: onboarding offers to calibrate lip reading after the camera step,
/// and goes on whatever comes of it.
final class OnboardingLipCalibrationTests: XCTestCase {
    private var directory: URL!
    private var lipReader: FakeLipReader!
    private var defaults: UserDefaults!
    private var suite: String!
    private var camera = PermissionStatus.granted
    private var service = FakeLipReader.Recording()
    private var flagURLs: OnboardingFlagURLs { .testURLs(in: directory) }

    override func setUpWithError() throws {
        OnboardingResumeState.clear()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rr666-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        lipReader = try FakeLipReader(in: directory.appendingPathComponent("lipread"))
        suite = "rr666-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        camera = .granted
    }

    override func tearDown() {
        OnboardingResumeState.clear()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    /// A launch of the app. The lip-reading model is never there.
    private func launch(_ intro: OnboardingWalkPresenter, binary: Bool = true) -> OnboardingController {
        let calibration = LipCalibration(environment: .init(
            binary: binary ? lipReader.binary : nil, variables: lipReader.variables,
            isModelInstalled: { false }, stopService: {}, defaults: defaults))
        return OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            usesProjectRegistryV2: true,
            permissionStatus: { $0 == .camera ? self.camera : .granted },
            permissionLikelyRestricted: { _ in false },
            trueWhisper: OnboardingTrueWhisper(
                isOn: { true }, use: {}, leaveOff: {}, calibration: calibration,
                makeRecorder: { calibration, onFinish in
                    self.service = FakeLipReader.Recording(self.lipReader)
                    return LipCalibrationRecorder(
                        calibration: calibration, makeTransport: { self.service },
                        makeSource: { FakeLipReader.NoCamera() }, onFinish: onFinish)
                }
            ),
            makeIntroController: { intro },
            makeSetupInstaller: { StagedInstaller(status: .succeeded) },
            runtimeAlreadyInstalled: { _ in true },
            isAgentAuthenticated: { _ in true },
            activateApp: {},
            runtimePollInterval: 0.01,
            grantedPermissionAdvanceDelay: 60,
            introAdvanceDelay: 0,
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() }
        )
    }

    private func wait(_ what: String, line: UInt = #line, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(condition(), what, line: line)
    }

    /// Through the permissions, the answer and the camera step.
    private func walkPastTheCamera(
        _ intro: OnboardingWalkPresenter, _ controller: OnboardingController,
        answer: OnboardingResumeState.TrueWhisperAnswer = .use
    ) {
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(answer)
        intro.continueThroughGranted()
    }

    /// From the agent choice to the end, leaving the tutorial with Skip.
    private func finish(_ intro: OnboardingWalkPresenter, line: UInt = #line) {
        XCTAssertEqual(intro.steps.last, "agentChoice", line: line)
        intro.chooseAgent?()
        wait("sign-in", line: line) { intro.steps.last == "login" }
        intro.loginContinue?()
        wait("the tutorial", line: line) { intro.steps.last == "tutorial" }
        intro.skip?()
        wait("the end", line: line) { FileManager.default.fileExists(atPath: self.flagURLs.onboarded.path) }
    }

    /// Opens the screen, as its view does, and mouths so many sentences.
    private func mouth(_ count: Int, _ intro: OnboardingWalkPresenter, line: UInt = #line) throws {
        intro.calibrate?()
        XCTAssertEqual(intro.steps.last, "lipCalibrationScreen", line: line)
        let recorder = try XCTUnwrap(intro.recorder, line: line)
        wait("the sentences", line: line) { recorder.total == FakeLipReader.sentences.count }
        recorder.start()
        wait("the service", line: line) { recorder.isReady }
        recorder.begin()
        for number in 0..<count {
            let kept = lipReader.takes.count
            service.mouth()
            wait("sentence \(number)", line: line) {
                recorder.calibration.takes.count > kept || recorder.calibration.isComplete
            }
        }
    }

    // MARK: - Who it is for

    func testItFollowsUseTrueWhisperWithTheCameraAllowed() {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        XCTAssertEqual(Array(intro.steps.suffix(3)), ["trueWhisper", "camera", "lipCalibration"])
        XCTAssertEqual(OnboardingResumeState.load()?.step, .lipCalibration)
        XCTAssertNil(intro.skip, "Skip stands under Calibrate, not in the corner")
    }

    func testItDoesNotFollowNotNow() {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller, answer: .notNow)
        XCTAssertEqual(Array(intro.steps.suffix(2)), ["camera", "agentChoice"])
        withExtendedLifetime(controller) {}
    }

    func testItDoesNotFollowADeniedCamera() {
        camera = .notDetermined
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        intro.pressPermissionButton()
        camera = .denied
        NotificationCenter.default.post(
            name: .relayPermissionSetupEndedWithoutGrant,
            object: PermissionSetupLifecycleEvent(permission: .camera, source: .onboarding))
        wait("the way on") { intro.managedActions != nil }
        intro.managedActions?.continueWithout()
        XCTAssertEqual(intro.steps.last, "agentChoice")
        XCTAssertFalse(intro.steps.contains("lipCalibration"))
        withExtendedLifetime(controller) {}
    }

    func testItDoesNotFollowASkippedCameraStep() {
        for status in [PermissionStatus.notDetermined, .granted] {
            OnboardingResumeState.clear()
            try? FileManager.default.removeItem(at: flagURLs.started)
            camera = status
            let intro = OnboardingWalkPresenter()
            let controller = launch(intro)
            controller.showIfNeeded()
            intro.continueThroughGranted()
            intro.answer(.use)
            intro.skip?()
            XCTAssertEqual(Array(intro.steps.suffix(2)), ["camera", "agentChoice"])
            withExtendedLifetime(controller) {}
        }
    }

    func testTheCameraAllowedInItsStepLeadsToIt() {
        camera = .notDetermined
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        intro.pressPermissionButton()
        camera = .granted
        NotificationCenter.default.post(name: .relayPermissionSetupGrantReady, object: PermissionKind.camera.rawValue)
        wait("the offer") { intro.steps.last == "lipCalibration" }
        withExtendedLifetime(controller) {}
    }

    func testWithoutTheServiceItIsLeftOut() {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro, binary: false)
        walkPastTheCamera(intro, controller)
        XCTAssertEqual(intro.steps.last, "agentChoice")
        withExtendedLifetime(controller) {}
    }

    // MARK: - Every way on

    func testSkipMovesOnAtOnce() {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        intro.moveOn?()
        XCTAssertEqual(intro.steps.last, "agentChoice")
        intro.moveOn?()
        XCTAssertEqual(intro.steps.filter { $0 == "agentChoice" }.count, 1, "a second click does nothing")
        XCTAssertEqual(lipReader.takes.count, 0)
        finish(intro)
        withExtendedLifetime(controller) {}
    }

    func testStoppingHalfWayMovesOnAndKeepsTheSentences() throws {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        try mouth(2, intro)
        XCTAssertTrue(service.isRunning)
        intro.finishLater?()
        XCTAssertFalse(service.isRunning, "the camera goes off")
        XCTAssertEqual(intro.recorder?.calibration.state, .partlyRecorded(2), "Settings offers to carry on")
        finish(intro)
        withExtendedLifetime(controller) {}
    }

    func testRecordingThemAllMovesOnWithoutTheModelOrTheTraining() throws {
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        walkPastTheCamera(intro, controller)
        try mouth(FakeLipReader.sentences.count, intro)
        wait("the last page") { intro.steps.last == "lipCalibrationDone" }
        XCTAssertFalse(service.isRunning)
        XCTAssertEqual(intro.recorder?.calibration.state, .waitingForModel)
        intro.moveOn?()
        finish(intro)
        XCTAssertEqual(intro.recorder?.calibration.state, .waitingForModel, "nothing waited for it")
        withExtendedLifetime(controller) {}
    }

    // MARK: - Coming back

    func testQuittingReturnsToTheStepWithTheSentencesKept() throws {
        let first = OnboardingWalkPresenter()
        var controllers = [launch(first)]
        walkPastTheCamera(first, controllers[0])
        try mouth(2, first)

        // Quit with the screen open.
        let second = OnboardingWalkPresenter()
        controllers.append(launch(second))
        controllers[1].showIfNeeded()
        XCTAssertEqual(second.steps, ["lipCalibration"])
        wait("the sentences are there") { second.calibration?.state == .partlyRecorded(2) }
        try mouth(FakeLipReader.sentences.count - 2, second)
        wait("the last page") { second.steps.last == "lipCalibrationDone" }

        // Quit on the last page.
        let third = OnboardingWalkPresenter()
        controllers.append(launch(third))
        controllers[2].showIfNeeded()
        XCTAssertEqual(third.steps, ["lipCalibration"])
        wait("all are there") { third.calibration?.state == .waitingForModel }
        third.moveOn?()
        XCTAssertEqual(third.steps.last, "agentChoice")
        withExtendedLifetime(controllers) {}
    }

    func testACameraTakenAwayBeforeTheRelaunchMovesOn() throws {
        try Data().write(to: flagURLs.started)
        OnboardingResumeState.save(step: .lipCalibration, provider: .claude, parentPermissionsReviewed: false)
        OnboardingResumeState.trueWhisperAnswer = .use
        camera = .denied
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        controller.showIfNeeded()
        XCTAssertEqual(intro.steps, ["agentChoice"])
        withExtendedLifetime(controller) {}
    }

    func testAMacThatFinishedOnboardingSeesNothing() throws {
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        controller.showIfNeeded()
        controller.resumeSetup(at: .voiceSetup)
        wait("setup finishes") { intro.dismissals > 0 }
        XCTAssertFalse(intro.steps.contains("lipCalibration"))
        XCTAssertFalse(intro.steps.contains("camera"))
    }

    func testRunningOnboardingAgainShowsTheCalibrationThereIs() throws {
        try Data().write(to: flagURLs.onboarded)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        lipReader.takes = FakeLipReader.sentences.map(\.plain)
        lipReader.scores = #""in_use": "personal", "words": 60, "standard": {"errors": 11}, "personal": {"errors": 5}"#
        let intro = OnboardingWalkPresenter()
        let controller = launch(intro)
        controller.showManualRedo()
        intro.continueThroughGranted()
        intro.answer(.use)
        intro.continueThroughGranted()
        XCTAssertEqual(intro.steps.last, "lipCalibration")
        let outcome = LipCalibration.Outcome(words: 60, standardErrors: 11, personalErrors: 5, isOn: true, helped: true)
        wait("the result") { intro.calibration?.state == .calibrated(outcome) }
        withExtendedLifetime(controller) {}
    }

    // MARK: - What it says

    private static let states: [LipCalibration.State] = [
        .unknown, .notCalibrated, .partlyRecorded(12), .waitingForModel, .waitingForLipReading, .training, .trainingFailed,
        .calibrated(.init(words: 60, standardErrors: 11, personalErrors: 5, isOn: true, helped: true)),
        .calibrated(.init(words: 60, standardErrors: 11, personalErrors: 5, isOn: false, helped: true)),
        .calibrated(.init(words: 60, standardErrors: 11, personalErrors: 10, isOn: false, helped: false)),
    ]

    func testTheOffer() {
        let offer = OnboardingLipCalibrationStep(state: .notCalibrated, total: 28, isModelInstalled: false)
        XCTAssertEqual(offer.detail, "Mouth 28 short sentences, about five minutes, to make lip reading more accurate for you.\n"
            + "You can also do this later in Settings.")
        XCTAssertEqual(offer.button, "Calibrate")
        XCTAssertTrue(offer.records)
        // Nothing asks for sentences that are all there.
        for state in [LipCalibration.State.waitingForModel, .waitingForLipReading, .training, .trainingFailed] {
            let step = OnboardingLipCalibrationStep(state: state, total: 28, isModelInstalled: true)
            XCTAssertEqual(step.button, "Continue")
            XCTAssertFalse(step.records)
        }
        for state in Self.states {
            XCTAssertTrue(OnboardingLipCalibrationStep(state: state, total: 28, isModelInstalled: true).detail
                .contains("in Settings"), "\(state)")
        }
    }

    @MainActor
    func testItNeverTakesMoreThanTwoLines() {
        func height(_ text: String) -> CGFloat {
            NSHostingController(rootView: Text(text).font(AppTypography.font(.body))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: OnboardingIntroLipCalibrationControlsView.detailMaxWidth))
                .sizeThatFits(in: CGSize(width: 2_000, height: 2_000)).height
        }
        let steps = Self.states.flatMap { state in
            [true, false].map { OnboardingLipCalibrationStep(state: state, total: 28, isModelInstalled: $0) }
        } + [.done]
        for step in steps { XCTAssertLessThanOrEqual(height(step.detail), height("One\nTwo"), step.detail) }
    }

    /// Draws the step in the onboarding surface, for a look beside the
    /// approved Figma frames. Set RELAY_LIP_CALIBRATION_RENDER_DIR.
    @MainActor
    func testDrawsTheStep() async throws {
        guard let path = ProcessInfo.processInfo.environment["RELAY_LIP_CALIBRATION_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_LIP_CALIBRATION_RENDER_DIR to draw the step")
        }
        let output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let size = NSSize(width: 1100, height: 700)
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -5000, y: -5000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x12 / 255, alpha: 1)
        let root = OnboardingIntroRootView(frame: NSRect(origin: .zero, size: size))
        window.contentView = root
        window.orderFront(nil)
        defer { window.close() }
        func draw(_ name: String, after seconds: TimeInterval = 2.5) async throws {
            try await Task.sleep(for: .seconds(seconds))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = size
            root.cacheDisplay(in: root.bounds, to: bitmap)
            let image = NSImage(size: size, flipped: false) { rect in
                window.backgroundColor.setFill()
                rect.fill()
                return bitmap.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            let flat = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(flat.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("onboarding-\(name).png"))
        }
        func calibration() async -> LipCalibration {
            let calibration = LipCalibration(environment: .init(
                binary: lipReader.binary, variables: lipReader.variables, isModelInstalled: { false },
                stopService: {}, defaults: defaults))
            await withCheckedContinuation { done in calibration.refresh { done.resume() } }
            return calibration
        }

        lipReader.repeats = 28
        var camera = OnboardingPermissionTreatment.presentation(
            permission: .camera, status: .notDetermined, explanation: "", likelyRestricted: false)
        camera.supportingCopy = OnboardingPermissionTreatment.cameraExplanation(usesTrueWhisper: true)
        root.showPermissionPrompt(camera, transitionFrom: "", action: {}, skipAction: {})
        try await draw("camera")
        let first = await calibration()
        root.showLipCalibrationPrompt(first, transitionFrom: camera.prompt, calibrateAction: {}, moveOnAction: {})
        try await draw("offer")

        let recording = FakeLipReader.Recording(lipReader)
        lipReader.takes = lipReader.list.prefix(11).map(\.plain)
        let recorder = LipCalibrationRecorder(
            calibration: await calibration(), makeTransport: { recording }, makeSource: { FakeLipReader.NoCamera() }, onFinish: {})
        root.showLipCalibrationScreen(recorder, finishLaterAction: {})
        recorder.start()
        try await Task.sleep(for: .seconds(1))
        recording.onEvent?(["event": "face", "id": 0, "found": true, "x": 0.5, "y": 0.47, "turn": 0.0, "tilt": 0.0])
        try await draw("placing")
        recorder.begin()
        try await draw("sentence")
        recorder.stop()
        root.showLipCalibrationDone(transitionFrom: "", continueAction: {})
        try await draw("done")

        let partly = await calibration()
        root.showLipCalibrationPrompt(partly, transitionFrom: "", calibrateAction: {}, moveOnAction: {})
        try await draw("carry-on")
        lipReader.takes = lipReader.list.map(\.plain)
        let recorded = await calibration()
        root.showLipCalibrationPrompt(recorded, transitionFrom: "", calibrateAction: {}, moveOnAction: {})
        try await draw("all-recorded")
        lipReader.scores = #""in_use": "personal", "words": 60, "standard": {"errors": 11}, "personal": {"errors": 5}"#
        let result = await calibration()
        root.showLipCalibrationPrompt(result, transitionFrom: "", calibrateAction: {}, moveOnAction: {})
        try await draw("run-again")
    }
}

/// Stands in for `relay-lipread`: a script that prints what is recorded, and
/// the live side of `record`, which stores a take in the same place.
final class FakeLipReader {
    static let sentences = ["Open the file", "Run the tests", "Read it again"]
        .map { LipCalibration.Sentence(text: $0, test: false) }

    let folder: URL
    var binary: URL { folder.appendingPathComponent("relay-lipread") }
    var variables: [String: String] { ["RELAY_LIPREAD_CALIBRATION_DIR": folder.path] }
    /// The sentences that are recorded.
    var takes: [String] = [] { didSet { save() } }
    /// Of the last test, as JSON members.
    var scores = "" { didSet { save() } }
    /// For a list as long as the real one.
    var repeats = 0 { didSet { save() } }
    var list: [LipCalibration.Sentence] {
        repeats == 0 ? Self.sentences : (1...repeats).map {
            .init(text: $0 == 12 ? "Can you run the tests again?" : "Sentence number \($0)", test: false)
        }
    }

    init(in folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        #!/bin/sh
        case "$1" in
        sentences|calibration) exec /bin/cat "$RELAY_LIPREAD_CALIBRATION_DIR/$1.json" ;;
        *) exit 1 ;;
        esac
        """.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        save()
    }

    private func save() {
        let sentences = list.map { #"{"text": "\#($0.text)", "test": false}"# }.joined(separator: ",")
        let takes = takes.enumerated().map { #"{"take": \#($0 + 1), "text": "\#($1)"}"# }.joined(separator: ",")
        let status = "{\(scores.isEmpty ? "" : scores + ", ")\"takes\": [\(takes)]}"
        try? Data("[\(sentences)]".utf8).write(to: folder.appendingPathComponent("sentences.json"))
        try? Data(status.utf8).write(to: folder.appendingPathComponent("calibration.json"))
    }

    final class Recording: LipReadingTransport {
        var onEvent: (([String: Any]) -> Void)?
        var onClose: (() -> Void)?
        private(set) var isRunning = false
        private let reader: FakeLipReader?
        private var asked: (id: Int, text: String)?

        init(_ reader: FakeLipReader? = nil) { self.reader = reader }

        func start() throws {
            isRunning = true
            let takes = (reader?.takes ?? []).enumerated().map { ["take": $0 + 1, "text": $1] as [String: Any] }
            onEvent?(["event": "ready", "takes": takes])
        }

        func send(request: [String: Any]) {
            guard let id = request["id"] as? Int, let text = request["text"] as? String else { return }
            asked = (id, LipCalibration.Sentence(text: text, test: false).plain)
        }

        func send(frame: SentenceFrame) {}
        func stop() { isRunning = false }

        /// The sentence that was asked for is mouthed and stored.
        func mouth() {
            guard let asked, let reader else { return }
            reader.takes.append(asked.text)
            onEvent?(["event": "take", "id": asked.id, "usable": true, "take": reader.takes.count])
        }
    }

    final class NoCamera: SentenceFrameSource {
        var onFrame: ((SentenceFrame) -> Void)?
        var isRunning = false
        func start() throws {}
        func stop() {}
    }
}
