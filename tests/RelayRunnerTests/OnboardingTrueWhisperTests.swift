import AppKit
import CryptoKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-661: onboarding's TrueWhisper choice, the camera step after it, and
/// the download that setup lists but never waits for.
final class OnboardingTrueWhisperTests: XCTestCase {
    private var directory: URL!
    private var flagURLs: OnboardingFlagURLs { .testURLs(in: directory) }
    private var statuses: [PermissionKind: PermissionStatus] = [:]
    private var requests: [PermissionKind] = []
    private var calls: [String] = []
    private var isOn = false
    private var readiness = SetupReadinessSnapshot.ready

    override func setUpWithError() throws {
        OnboardingResumeState.clear()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rr661-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        statuses = Dictionary(uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, .granted) })
        requests = []
        calls = []
        isOn = false
        readiness = .ready
    }

    override func tearDown() {
        OnboardingResumeState.clear()
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeController(
        _ intro: OnboardingWalkPresenter,
        installer: StagedInstaller = StagedInstaller(status: .succeeded)
    ) -> OnboardingController {
        OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            usesProjectRegistryV2: true,
            requestPermissionSetup: { kind, _, _ in self.requests.append(kind) },
            permissionStatus: { self.statuses[$0] ?? .notDetermined },
            permissionLikelyRestricted: { _ in false },
            trueWhisper: OnboardingTrueWhisper(
                isOn: { self.isOn },
                use: { self.calls.append("use") },
                leaveOff: { self.calls.append("leaveOff") }
            ),
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in true },
            refreshSetupReadiness: { $0(self.readiness) },
            setupReadiness: { self.readiness },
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

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    private var isOnboarded: Bool { FileManager.default.fileExists(atPath: flagURLs.onboarded.path) }

    // MARK: - The two steps

    func testChoiceFollowsThePermissionsAndTheCameraFollowsEitherAnswer() {
        for answer in [OnboardingResumeState.TrueWhisperAnswer.use, .notNow] {
            OnboardingResumeState.clear()
            try? FileManager.default.removeItem(at: flagURLs.started)
            let intro = OnboardingWalkPresenter()
            let controller = makeController(intro)
            controller.showIfNeeded()
            intro.continueThroughGranted()

            XCTAssertEqual(intro.steps, ["microphone", "inputMonitoring", "accessibility", "screenRecording", "trueWhisper"])
            XCTAssertEqual(intro.selections, [nil], "neither answer is chosen in advance")
            XCTAssertEqual(OnboardingResumeState.load()?.step, .trueWhisper)

            intro.answer(answer)

            XCTAssertEqual(OnboardingResumeState.trueWhisperAnswer, answer)
            XCTAssertEqual(OnboardingResumeState.load()?.step, .camera)
            XCTAssertEqual(intro.steps.last, "camera")
            XCTAssertEqual(intro.permissions.last?.supportingCopy,
                           OnboardingPermissionTreatment.cameraExplanation(usesTrueWhisper: answer == .use))
            XCTAssertTrue(requests.isEmpty, "Relay explains before Apple asks")
            withExtendedLifetime(controller) {}
        }
        XCTAssertTrue(OnboardingPermissionTreatment.cameraExplanation(usesTrueWhisper: false)
            .contains("The camera stays off until you do"))
    }

    func testTheAnswerSurvivesARelaunchOnEitherStep() {
        let first = OnboardingWalkPresenter()
        var controllers = [makeController(first)]
        controllers[0].showIfNeeded()
        first.continueThroughGranted()

        // Quit on the choice, before and after an answer was saved.
        let second = OnboardingWalkPresenter()
        controllers.append(makeController(second))
        controllers[1].showIfNeeded()
        XCTAssertEqual(second.steps, ["trueWhisper"])
        XCTAssertEqual(second.selections, [nil])
        second.answer(.use)

        let third = OnboardingWalkPresenter()
        controllers.append(makeController(third))
        controllers[2].showIfNeeded()
        XCTAssertEqual(third.steps, ["camera"])
        XCTAssertEqual(third.permissions.last?.supportingCopy,
                       OnboardingPermissionTreatment.cameraExplanation(usesTrueWhisper: true))

        OnboardingResumeState.save(step: .trueWhisper, provider: .claude, parentPermissionsReviewed: false)
        let fourth = OnboardingWalkPresenter()
        controllers.append(makeController(fourth))
        controllers[3].showIfNeeded()
        XCTAssertEqual(fourth.selections, [.use], "the saved answer shows as the selected one")
        withExtendedLifetime(controllers) {}
    }

    func testCameraIsAskedForLikeTheMicrophoneAndADenialNeverBlocks() {
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.use)

        intro.pressPermissionButton()
        XCTAssertEqual(requests, [.camera])
        XCTAssertEqual(intro.dismissals, 0, "Apple's prompt shows over the step")
        statuses[.camera] = .denied
        NotificationCenter.default.post(
            name: .relayPermissionSetupEndedWithoutGrant,
            object: PermissionSetupLifecycleEvent(permission: .camera, source: .onboarding)
        )
        wait("the step returns") { intro.steps.filter { $0 == "camera" }.count == 2 }
        XCTAssertEqual(intro.permissions.last?.managedNotice, OnboardingPermissionTreatment.cameraNotice)
        XCTAssertEqual(intro.permissions.last?.continueTitle, "Continue without Camera")
        XCTAssertNil(intro.managedActions?.copyITRequest, "a profile can't allow the camera")

        intro.managedActions?.continueWithout()
        XCTAssertEqual(intro.steps.last, "agentChoice")
        finish(controller, intro: intro)
        XCTAssertTrue(isOnboarded)
    }

    func testARelaunchToAskForTheCameraAgainAsksWithoutAnotherClick() throws {
        try Data().write(to: flagURLs.started)
        OnboardingResumeState.save(step: .camera, provider: .claude, parentPermissionsReviewed: false)
        OnboardingResumeState.trueWhisperAnswer = .use
        OnboardingResumeState.markPromptAfterRelaunch(.camera)
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        XCTAssertEqual(intro.steps, ["camera"])
        XCTAssertEqual(requests, [.camera])

        statuses[.camera] = .granted
        NotificationCenter.default.post(name: .relayPermissionSetupGrantReady, object: PermissionKind.camera.rawValue)
        wait("the grant moves on") { intro.steps.last == "agentChoice" }
        withExtendedLifetime(controller) {}
    }

    func testSkippingThePermissionsStillOffersTheChoiceAndSkippingTheCameraMovesOn() {
        statuses = [:]
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        XCTAssertEqual(intro.steps, ["microphone"])
        intro.skip?()
        XCTAssertEqual(intro.steps, ["microphone", "trueWhisper"])
        intro.answer(.notNow)

        // A relaunch returns to the camera, though the others were skipped.
        let resumed = OnboardingWalkPresenter()
        let second = makeController(resumed)
        second.showIfNeeded()
        XCTAssertEqual(resumed.steps, ["camera"])
        resumed.skip?()
        XCTAssertEqual(resumed.steps, ["camera", "agentChoice"])
        withExtendedLifetime((controller, second)) {}
    }

    func testAGrantedCameraSaysSoAndMovesOnByItself() {
        statuses[.camera] = .granted
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.notNow)
        XCTAssertEqual(intro.permissions.last?.autoAdvances, true)
        XCTAssertEqual(intro.permissions.last?.supportingCopy, "Relay Runner can already use the camera.")
        withExtendedLifetime(controller) {}
    }

    // MARK: - The download

    func testUseStartsTheDownloadOnceAfterTheOtherDownloads() {
        let intro = OnboardingWalkPresenter()
        let installer = StagedInstaller(status: .running(message: "Downloading the voice model…", progress: nil))
        let controller = makeController(intro, installer: installer)
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.use)
        intro.pressContinueWithoutCamera()
        intro.chooseAgent?()
        settle()
        XCTAssertEqual(calls, [], "the voice model and the agent's CLI come first")

        installer.downloadsFinished = true
        wait("the download starts") { self.calls == ["use"] }
        installer.status = .succeeded
        wait("setup moves on without it") { intro.steps.last == "login" }
        intro.loginContinue?()
        settle()
        XCTAssertEqual(calls, ["use"], "one start, however often setup looks")
        withExtendedLifetime(controller) {}
    }

    func testARunResumedPastSetupGoesOnWithTheDownload() throws {
        try Data().write(to: flagURLs.started)
        OnboardingResumeState.save(step: .agentLogin, provider: .claude, parentPermissionsReviewed: true)
        OnboardingResumeState.trueWhisperAnswer = .use
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        XCTAssertEqual(intro.steps, ["login"])
        XCTAssertEqual(calls, ["use"])
        withExtendedLifetime(controller) {}
    }

    func testNotNowLeavesItOffAndDownloadsNothing() {
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.notNow)
        intro.pressContinueWithoutCamera()
        finish(controller, intro: intro)
        XCTAssertEqual(calls, ["leaveOff"])
        XCTAssertTrue(isOnboarded)
        XCTAssertNil(OnboardingResumeState.trueWhisperAnswer)
    }

    // MARK: - Nothing waits for it

    func testSetupNeverWaitsForAMissingRunningOrFailedDownload() throws {
        let server = try LocalDownloadServer(body: Data(count: 1 << 20))
        defer { server.stop() }
        let suite = "rr661-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = RelayDownloadFile(
            name: "encoder", url: server.url(path: "/encoder"),
            destination: directory.appendingPathComponent("models/encoder"), size: 1 << 20,
            sha256: SHA256.hash(data: Data(count: 1 << 20)).map { String(format: "%02x", $0) }.joined()
        )
        var policy = RelayDownloader.Policy()
        policy.maxFailuresWithoutProgress = 1
        let install = LipReadingModelInstall(
            environment: .init(currentConfig: { SttConfig() }, apply: { _ in }, stopService: {}, defaults: defaults),
            download: VoiceModelDownload(files: [file], downloader: RelayDownloader(
                policy: policy, availableCapacity: { _ in nil }, sleep: { _ in }))
        )
        let model = SetupReadinessModel(runProbes: { $0() }, deliver: { $0() })
        model.register(SetupItem(id: .git, title: "Git", order: 10, resumeStep: .voiceSetup, makeProbe: { { .ready } }))
        model.register(SetupReadinessItems.trueWhisperModel(install: { install }))
        XCTAssertNil(SetupGate.finishSetupLabel(for: model.snapshot))
        model.refresh()

        func assertNothingWaits(_ state: String, line: UInt = #line) {
            let snapshot = model.snapshot
            XCTAssertEqual(snapshot.state(of: .trueWhisperModel)?.isReady, false, state, line: line)
            XCTAssertEqual(SetupGate.sessionStart(snapshot, rechecked: false), .start, state, line: line)
            XCTAssertEqual(SetupGate.onboardingFinish(snapshot), .finish, state, line: line)
            XCTAssertEqual(SetupGate.runtimeStep(snapshot), .advance, state, line: line)
            XCTAssertNil(SetupGate.finishSetupLabel(for: snapshot), state, line: line)
            XCTAssertNil(WorkspaceSetupBlocker.resolve(
                snapshot, setupUnfinished: SetupGate.finishSetupLabel(for: snapshot) != nil), state, line: line)
            XCTAssertEqual(OnboardingController.setupResumeStep(saved: .tutorialIntro, readiness: snapshot),
                           .tutorialIntro, state, line: line)
        }

        assertNothingWaits("missing")
        XCTAssertTrue(SetupDownloadOverview.make(model.snapshot).isEmpty, "not listed unless chosen")

        // Listed with its size as soon as it is chosen, before it starts.
        OnboardingResumeState.trueWhisperAnswer = .use
        XCTAssertEqual(SetupDownloadOverview.make(model.snapshot).rows.map(OnboardingSetupDownloadsView.detail(for:)),
                       ["\(RelayDownloadError.size(0)) of \(RelayDownloadError.size(1 << 20))"])

        server.plan = [.stallAfter(1 << 19)]
        install.choose(.both)
        wait("half of it") { RelayDownloader.fileSize(file.partial) == 1 << 19 }
        assertNothingWaits("running")
        guard case .installing = model.snapshot.state(of: .trueWhisperModel) else { return XCTFail("not running") }
        // A stopped download shows what it left on disk.
        install.cancel()
        XCTAssertEqual(SetupDownloadOverview.make(model.snapshot).rows.first?.fraction, 0.5)
        settle()

        server.plan = [.status(404), .status(404)]
        install.choose(.both)
        wait("the failure") { if case .failed = install.download.state { return true } else { return false } }
        assertNothingWaits("failed")
        XCTAssertEqual(SetupDownloadOverview.make(model.snapshot).rows.map(OnboardingSetupDownloadsView.detail(for:)),
                       ["Stopped. Retry it in Settings"])
    }

    func testOnboardingFinishesWhileTheDownloadHasFailed() {
        readiness = SetupReadinessSnapshot(entries: [
            .init(id: .trueWhisperModel, title: "TrueWhisper model", resumeStep: .voiceSetup,
                  state: .failed("No space."), isRequired: false),
        ])
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.use)
        intro.pressContinueWithoutCamera()
        finish(controller, intro: intro)
        XCTAssertTrue(isOnboarded)
        XCTAssertEqual(calls, ["use"])
    }

    // MARK: - People who finished onboarding before

    func testAFinishedMacIsNotSentBackAndDownloadsNothing() throws {
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        let intro = OnboardingWalkPresenter()
        let controller = makeController(intro)
        controller.showIfNeeded()
        settle()
        XCTAssertEqual(intro.steps, [])
        XCTAssertFalse(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs, usesProjectRegistryV2: true))

        // Finish setup for something else goes straight to it.
        controller.resumeSetup(at: .voiceSetup)
        wait("setup finishes") { intro.dismissals > 0 }
        XCTAssertFalse(intro.steps.contains("trueWhisper") || intro.steps.contains("camera"))
        XCTAssertEqual(calls, [])
    }

    func testRunningOnboardingAgainSelectsTheCurrentSetting() throws {
        for setting in [true, false] {
            isOn = setting
            try Data().write(to: flagURLs.onboarded)
            try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
            let intro = OnboardingWalkPresenter()
            let controller = makeController(intro)
            controller.showManualRedo()
            intro.continueThroughGranted()
            XCTAssertEqual(intro.selections, [setting ? .use : .notNow])
            withExtendedLifetime(controller) {}
        }
    }

    // MARK: - The tutorial teaches speaking

    func testOnboardingRunsTheEngineOnTheMicrophoneWhateverTheSetting() {
        for mode in [SttConfig.TrueWhisperMode.sentences, .both] {
            var stt = SttConfig()
            stt.true_whisper = true
            stt.true_whisper_mode = mode
            XCTAssertFalse(AppState.engineConfig(stt, onboardingKeepsMicrophone: true).true_whisper)
            XCTAssertEqual(AppState.engineConfig(stt, onboardingKeepsMicrophone: false), stt)
        }
    }

    // MARK: - Copy

    @MainActor
    func testTheDescriptionFitsTwoLines() {
        func height(_ text: String) -> CGFloat {
            NSHostingController(rootView: Text(text).font(AppTypography.font(.body))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: OnboardingPermissionTreatment.supportingMaxWidth))
                .sizeThatFits(in: CGSize(width: 2_000, height: 2_000)).height
        }
        XCTAssertLessThanOrEqual(height(OnboardingIntroTrueWhisperPromptView.detail), height("One\nTwo"))
    }

    // MARK: - Helpers

    /// From the agent choice to the end, leaving the tutorial with Skip.
    private func finish(_ controller: OnboardingController, intro: OnboardingWalkPresenter, line: UInt = #line) {
        intro.chooseAgent?()
        wait("sign-in", line: line) { intro.steps.last == "login" }
        intro.loginContinue?()
        wait("the tutorial", line: line) { intro.steps.last == "tutorial" }
        intro.skip?()
        wait("the end", line: line) { !controller.isSessionControlsTutorialActive }
    }
}

final class StagedInstaller: OnboardingRuntimeInstalling {
    var status: RelaySetupInstaller.Status
    var downloadsFinished: Bool
    init(status: RelaySetupInstaller.Status) {
        self.status = status
        downloadsFinished = status == .succeeded
    }
    func install(for provider: GeneralConfig.AgentProvider?, reinstall: Bool) {}
}

/// Records onboarding's steps and lets a test press their buttons.
final class OnboardingWalkPresenter: OnboardingIntroPresenting {
    /// Each step shown, once while it stays.
    private(set) var steps: [String] = []
    private(set) var permissions: [OnboardingPermissionPromptPresentation] = []
    private(set) var selections: [OnboardingResumeState.TrueWhisperAnswer?] = []
    private(set) var runtimePrompts: [OnboardingRuntimePromptPresentation] = []
    private(set) var managedActions: OnboardingPermissionManagedActions?
    private(set) var dismissals = 0
    private(set) var skip: (() -> Void)?
    private(set) var chooseAgent: (() -> Void)?
    private(set) var loginContinue: (() -> Void)?
    /// RR-666: the calibration step's buttons, its recorder and what it shows.
    private(set) var calibrate: (() -> Void)?
    private(set) var moveOn: (() -> Void)?
    private(set) var finishLater: (() -> Void)?
    private(set) var recorder: LipCalibrationRecorder?
    private(set) var calibration: LipCalibration?
    private var permissionAction: (() -> Void)?
    private var useAction: (() -> Void)?
    private var notNowAction: (() -> Void)?

    func continueThroughGranted() {
        while permissions.last?.buttonTitle == "Continue", steps.last == permissions.last?.permission.rawValue {
            permissionAction?()
        }
    }

    func pressPermissionButton() { permissionAction?() }

    func pressContinueWithoutCamera() {
        if steps.last == "camera" { skip?() }
    }

    func answer(_ answer: OnboardingResumeState.TrueWhisperAnswer) {
        answer == .use ? useAction?() : notNowAction?()
    }

    func present(completion: @escaping () -> Void) { completion() }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void) {
        presentPermissionPrompt(presentation, action: action, skipAction: nil, managedActions: nil)
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?,
                                 managedActions: OnboardingPermissionManagedActions?) {
        steps.append(presentation.permission.rawValue)
        permissions.append(presentation)
        permissionAction = action
        skip = skipAction
        self.managedActions = managedActions
    }

    func presentTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                                  useAction: @escaping () -> Void,
                                  notNowAction: @escaping () -> Void) {
        steps.append("trueWhisper")
        selections.append(selected)
        self.useAction = useAction
        self.notNowAction = notNowAction
    }

    func presentLipCalibrationPrompt(_ calibration: LipCalibration,
                                     calibrateAction: @escaping () -> Void,
                                     moveOnAction: @escaping () -> Void) {
        steps.append("lipCalibration")
        self.calibration = calibration
        calibrate = calibrateAction
        moveOn = moveOnAction
        skip = nil
    }

    func presentLipCalibrationScreen(_ recorder: LipCalibrationRecorder, finishLaterAction: @escaping () -> Void) {
        steps.append("lipCalibrationScreen")
        self.recorder = recorder
        finishLater = finishLaterAction
    }

    func presentLipCalibrationDone(continueAction: @escaping () -> Void) {
        steps.append("lipCalibrationDone")
        moveOn = continueAction
    }

    func presentAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                                  codexAction: @escaping () -> Void,
                                  claudeAction: @escaping () -> Void) {
        steps.append("agentChoice")
        chooseAgent = claudeAction
    }

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void) {
        if steps.last != "runtime" { steps.append("runtime") }
        runtimePrompts.append(presentation)
    }

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void) {
        steps.append("login")
        loginContinue = continueAction
    }

    func presentAgentLoginTerminal(_ login: any ProviderLoginRunning, cancelAction: @escaping () -> Void) {}

    func presentWorkspacePrompt(currentPath: String,
                                continueAction: @escaping () -> Void,
                                browseAction: @escaping () -> Void) {}

    func presentTutorial(_ presentation: OnboardingTutorialPresentation, retryAction: @escaping () -> Void) {}

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?,
                         skipAction: (() -> Void)?) {
        if steps.last != "tutorial" { steps.append("tutorial") }
        skip = skipAction
    }

    func dismiss(completion: @escaping () -> Void) {
        dismissals += 1
        completion()
    }
}
