import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

final class OnboardingIntroTests: XCTestCase {
    override func setUp() {
        super.setUp()
        // The sign-in step activates the app, which needs NSApp even when
        // this suite runs on its own.
        _ = NSApplication.shared
        OnboardingResumeState.clear()
    }

    override func tearDown() {
        OnboardingResumeState.clear()
        super.tearDown()
    }

    func testIntroEligibilityIsFreshAutomaticOnly() {
        XCTAssertTrue(OnboardingIntroPolicy.shouldPlayAutomaticIntro(
            hasOnboarded: false,
            wasInterrupted: false,
            reduceMotion: false
        ))
        XCTAssertFalse(OnboardingIntroPolicy.shouldPlayAutomaticIntro(
            hasOnboarded: true,
            wasInterrupted: false,
            reduceMotion: false
        ))
        XCTAssertFalse(OnboardingIntroPolicy.shouldPlayAutomaticIntro(
            hasOnboarded: false,
            wasInterrupted: true,
            reduceMotion: false
        ))
    }

    func testReduceMotionBypassesIntro() {
        XCTAssertFalse(OnboardingIntroPolicy.shouldPlayAutomaticIntro(
            hasOnboarded: false,
            wasInterrupted: false,
            reduceMotion: true
        ))
    }

    func testPristineAutomaticShowIfNeededPresentsIntroAndWritesStartedSentinel() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var notchOverrideStates: [Bool] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setOnboardingNotchOverrideActive: { notchOverrideStates.append($0) },
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { false }
        )

        controller.showIfNeeded()

        XCTAssertEqual(intro.presentCallCount, 1)
        XCTAssertEqual(notchOverrideStates, [true])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.started.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testSharedOnboardingStateLocksOtherInstancesUntilCompletion() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)

        XCTAssertFalse(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs))

        try Data().write(to: flagURLs.started)
        XCTAssertTrue(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs))

        try Data().write(to: flagURLs.onboarded)
        XCTAssertTrue(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs))

        try Data(OnboardingController.currentArchitectureVersion.utf8)
            .write(to: flagURLs.architectureVersion)
        XCTAssertFalse(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs))

        try Data().write(to: flagURLs.manualRedo)
        XCTAssertTrue(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs))
    }

    func testCinematicCompletionShowsFirstPermissionBeforeSettingsHandoff() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var notchOverrideStates: [Bool] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setOnboardingNotchOverrideActive: { notchOverrideStates.append($0) },
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { false }
        )

        controller.showIfNeeded()
        intro.completeCinematic()

        XCTAssertEqual(intro.presentCallCount, 1)
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertEqual(notchOverrideStates, [true])
    }

    func testReduceMotionFreshAutomaticUsesStaticIntroPermissionPresentation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let presentation = OnboardingPresentationState()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            presentation: presentation,
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        XCTAssertEqual(intro.presentCallCount, 0)
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertFalse(presentation.isPresented)
    }

    func testFreshPermissionSequenceRequestsThroughCoordinatorAndHandsOffAfterAllGrants() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let presentation = OnboardingPresentationState()
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.denied) }
        )
        var events: [String] = []
        var notchOverrideStates: [Bool] = []
        intro.onDismiss = { events.append("dismiss") }
        var workingDirectoryWrites: [String] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            presentation: presentation,
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            setOnboardingNotchOverrideActive: {
                notchOverrideStates.append($0)
                events.append("notch:\($0)")
            },
            requestPermissionSetup: { kind, source, _ in
                events.append("request:\(kind.rawValue):\(source)")
            },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: { intro },
            pickWorkspaceDirectory: { prepare, completion in
                prepare {
                    events.append("picker")
                    completion("/Users/example/dev")
                }
            },
            reduceMotion: { false }
        )

        controller.showIfNeeded()
        intro.completeCinematic()

        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        intro.performPermissionAction()
        XCTAssertEqual(Array(events.suffix(1)), ["request:microphone:onboarding"])

        statuses[.microphone] = .granted
        postGrant(.microphone)
        drainMainQueue()
        // RR-517: Input Monitoring comes before Accessibility on every install.
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone, .inputMonitoring])

        intro.performPermissionAction()
        XCTAssertEqual(Array(events.suffix(2)), ["dismiss", "request:inputMonitoring:onboarding"])
        statuses[.inputMonitoring] = .granted
        postGrant(.inputMonitoring)
        drainMainQueue()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone, .inputMonitoring, .accessibility])

        intro.performPermissionAction()
        XCTAssertEqual(Array(events.suffix(2)), ["dismiss", "request:accessibility:onboarding"])
        statuses[.accessibility] = .granted
        postGrant(.accessibility)
        drainMainQueue()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [
            .microphone,
            .inputMonitoring,
            .accessibility,
            .screenRecording,
        ])

        intro.performPermissionAction()
        statuses[.screenRecording] = .granted
        postGrant(.screenRecording)
        drainMainQueue()

        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])
        XCTAssertFalse(presentation.isPresented)
        XCTAssertTrue(workingDirectoryWrites.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
    }

    func testAllPermissionsGrantedStartsIntroAgentChoiceWithoutCinematic() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var notchOverrideStates: [Bool] = []
        var workingDirectoryWrites: [String] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            setOnboardingNotchOverrideActive: {
                notchOverrideStates.append($0)
            },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            pickWorkspaceDirectory: { prepare, completion in
                prepare {
                    completion(nil)
                }
            },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()

        XCTAssertEqual(intro.presentCallCount, 0)
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])
        XCTAssertTrue(workingDirectoryWrites.isEmpty)
        XCTAssertEqual(notchOverrideStates, [true])
    }

    func testSelectingClaudePersistsProviderAndStartsSelectedRuntimeSetup() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .failed(message: "Claude command is missing."))
        var providerWrites: [GeneralConfig.AgentProvider] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getAgentProvider: { .codex },
            setAgentProvider: { providerWrites.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in false },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()

        XCTAssertEqual(providerWrites, [.claude])
        XCTAssertEqual(installer.installProviders, [.claude])
        XCTAssertEqual(intro.runtimePrompts.last?.provider, .claude)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
    }

    func testRuntimeRetryKeepsSelectedProviderAndUsesFreshInstaller() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let initialInstaller = FakeRuntimeInstaller()
        let failedInstaller = FakeRuntimeInstaller(installStatus: .failed(message: "Missing Claude."))
        let retryInstaller = FakeRuntimeInstaller(installStatus: .failed(message: "Still missing Claude."))
        var installers: [FakeRuntimeInstaller] = [initialInstaller, failedInstaller, retryInstaller]
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installers.removeFirst() },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in false },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()
        intro.performRuntimeRetry()

        XCTAssertEqual(failedInstaller.installProviders, [.claude])
        XCTAssertEqual(retryInstaller.installProviders, [.claude])
        XCTAssertEqual(intro.runtimePrompts.map(\.provider).suffix(2), [.claude, .claude])
    }

    func testFinishLaterOnSignInLeavesSetupUnfinishedForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var terminalLaunches: [GeneralConfig.AgentProvider] = []
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: flagURLs,
                getWorkingDirectory: { "/Users/example/current" },
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in false },
                openAgentLoginInTerminal: {
                    terminalLaunches.append($0)
                    return true
                },
                runtimePollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)

            XCTAssertEqual(intro.loginPrompts.last?.signedIn, false, provider.rawValue)
            XCTAssertEqual(intro.continueWithoutSignInOffered.last, true, provider.rawValue)

            var dismissed = 0
            intro.onDismiss = { dismissed += 1 }
            intro.performContinueWithoutSignIn()

            // RR-565: no path finishes setup unsigned. Finish later closes it
            // and leaves the app in Finish setup.
            XCTAssertEqual(terminalLaunches, [], provider.rawValue)
            XCTAssertEqual(dismissed, 1, provider.rawValue)
            XCTAssertEqual(intro.workspacePromptPaths, [], provider.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path), provider.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path), provider.rawValue)
            XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.started.path), provider.rawValue)
            XCTAssertTrue(
                OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs, usesProjectRegistryV2: false),
                "the Workspace stays closed until setup is finished"
            )
            XCTAssertEqual(OnboardingResumeState.load()?.step, .agentLogin, "Finish setup resumes at sign-in")
        }
    }

    func testClaudeSignInIsRecheckedForSubscriptionBeforeSetupContinues() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let gateMessage = "Relay Runner only uses your Claude subscription. Claude would use an API key instead of your subscription login."
        // `claude auth status` would say loggedIn after either sign-in; only
        // a subscription account passes the gate, and only a recheck sees it.
        var loggedIn = false
        var subscriptionAccount = false
        var verified = false
        var terminalLaunches: [GeneralConfig.AgentProvider] = []
        var logins: [FakeProviderLogin] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in verified },
            refreshAgentReadiness: { _, completion in
                DispatchQueue.main.async {
                    verified = loggedIn && subscriptionAccount
                    completion(verified ? nil : gateMessage)
                }
            },
            makeProviderLogin: { provider in
                let login = FakeProviderLogin(provider: provider)
                logins.append(login)
                return login
            },
            openAgentLoginInTerminal: {
                terminalLaunches.append($0)
                return true
            },
            runtimePollInterval: 0.01,
            authPollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, false)
        // RR-514: the gate's reason waits for a failed attempt.
        XCTAssertNil(intro.loginPrompts.last?.message)

        // Console sign-in: logged in, but not on a subscription. The exit
        // alone reruns the gate, which still refuses.
        intro.performLoginAction()
        loggedIn = true
        try XCTUnwrap(logins.last).finish(.exited(0))
        waitForMainQueue(after: 0.05)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, false)
        XCTAssertEqual(intro.loginPrompts.last?.message, gateMessage)
        XCTAssertEqual(intro.loginPrompts.last?.retry, true)

        // Signing in again with the subscription account passes the recheck.
        subscriptionAccount = true
        intro.performLoginAction()
        try XCTUnwrap(logins.last).finish(.exited(0))
        waitForMainQueue(after: 0.05)
        XCTAssertEqual(logins.count, 2)
        XCTAssertEqual(terminalLaunches, [])
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
    }

    /// RR-620: signed in already, the sign-in step still shows and waits
    /// for Continue; the workspace comes last.
    func testSignedInProviderWaitsForContinueThenShowsWorkspaceLast() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var terminalLaunches: [GeneralConfig.AgentProvider] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            openAgentLoginInTerminal: {
                terminalLaunches.append($0)
                return true
            },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.1)

        XCTAssertEqual(terminalLaunches, [])
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, true)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty, "the signed-in step waits for Continue")
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))

        intro.performLoginContinue()

        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        XCTAssertEqual(intro.events.filter { $0.hasPrefix("workspace") }.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    /// RR-620: the signed-in step offers to sign in again. Readiness already
    /// passes, so only the login itself moves the step on.
    func testSignedInStepSignsInAgainUntilTheLoginEnds() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let intro = CapturingIntroPresenter()
        var logins: [FakeProviderLogin] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            getWorkingDirectory: { "/Users/example/current" },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            makeProviderLogin: { provider in
                let login = FakeProviderLogin(provider: provider)
                logins.append(login)
                return login
            },
            activateApp: {},
            runtimePollInterval: 0.01,
            authPollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.1)
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, true)

        intro.performLoginAction()
        waitForMainQueue(after: 0.1)
        let login = try XCTUnwrap(logins.last)
        XCTAssertEqual(intro.loginTerminals, [.claude])
        XCTAssertEqual(login.cancelCount, 0, "the login runs until it ends")
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)

        login.finish(.exited(0))
        waitForMainQueue(after: 0.05)
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
    }

    func testRegistryV2FreshOnboardingSkipsWorkspaceFolderAndAllowsEmptyRegistry() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var workspaceWrites: [String] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { workspaceWrites.append($0) },
            usesProjectRegistryV2: true,
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()

        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
        XCTAssertTrue(workspaceWrites.isEmpty)
        XCTAssertEqual(intro.tutorialPresentations.first?.screen, .intro)
        XCTAssertFalse(intro.tutorialPresentations.map(\.screen).contains(.workspace))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        completeSessionControlsTutorial(controller)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(
            try String(contentsOf: flagURLs.architectureVersion, encoding: .utf8),
            OnboardingController.currentArchitectureVersion
        )
    }

    func testRegistryV2UpgradeForcesOneFullOnboardingPass() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            usesProjectRegistryV2: true,
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in true },
            isAgentAuthenticated: { _ in true },
            introAdvanceDelay: 0,
            reduceMotion: { false }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()

        XCTAssertEqual(intro.presentCallCount, 1)
        XCTAssertEqual(intro.events, ["cinematic"])

        intro.completeCinematic()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()

        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
        XCTAssertEqual(intro.tutorialPresentations.first?.screen, .intro)
        completeSessionControlsTutorial(controller)
        XCTAssertEqual(
            try String(contentsOf: flagURLs.architectureVersion, encoding: .utf8),
            OnboardingController.currentArchitectureVersion
        )

        let secondIntro = CapturingIntroPresenter()
        let secondController = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            usesProjectRegistryV2: true,
            permissionStatus: { _ in .granted },
            makeIntroController: { secondIntro },
            reduceMotion: { true }
        )
        secondController.showIfNeeded()

        XCTAssertEqual(secondIntro.presentCallCount, 0)
        XCTAssertTrue(secondIntro.permissionPrompts.isEmpty)
        XCTAssertTrue(secondIntro.agentChoiceSelectedProviders.isEmpty)
    }

    func testTerminalAppFallbackDismissesIntroBeforeTerminalAndRestoresRetryOnCancel() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var events: [String] = []
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setOnboardingNotchOverrideActive: {
                events.append("notch:\($0)")
            },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in false },
            makeProviderLogin: { FakeProviderLogin(provider: $0, startError: EmbeddedTerminalProcessError.couldNotStart) },
            openAgentLoginInTerminal: {
                events.append("terminal:\($0.rawValue)")
                return true
            },
            onOpenExternalWindow: {
                events.append("external")
            },
            runtimePollInterval: 0.01,
            authPollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        events.removeAll()

        intro.performLoginAction()

        XCTAssertEqual(events, ["dismiss", "external", "notch:false", "terminal:codex"])

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        waitForMainQueue(after: 0.05)

        XCTAssertEqual(events.suffix(1), ["notch:true"])
        XCTAssertEqual(intro.loginPrompts.last?.provider, .codex)
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, false)
        XCTAssertEqual(
            intro.loginPrompts.last?.message,
            "Codex sign-in did not complete. Try again when you are ready."
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
    }

    func testDockReopenDuringSignInWaitRestoresTheStepForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let intro = CapturingIntroPresenter()
            let gateMessage = "Relay Runner only uses your \(provider.displayName) subscription."
            var authenticated = false
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: OnboardingFlagURLs.testURLs(in: directory),
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in authenticated },
                refreshAgentReadiness: { _, completion in
                    DispatchQueue.main.async { completion(authenticated ? nil : gateMessage) }
                },
                makeProviderLogin: { FakeProviderLogin(provider: $0, startError: EmbeddedTerminalProcessError.couldNotStart) },
                openAgentLoginInTerminal: { _ in true },
                runtimePollInterval: 0.01,
                authPollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            XCTAssertFalse(controller.resumeAgentLoginIfWaiting())
            controller.showIfNeeded()
            intro.continueThroughPermissions()
            if provider == .claude { intro.performClaudeAction() } else { intro.performCodexAction() }
            waitForMainQueue(after: 0.05)
            let promptsBeforeSignIn = intro.loginPrompts.count
            intro.performLoginAction()
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.count, promptsBeforeSignIn, "\(provider)")

            // Sign-in finished but the account did not pass; the app is
            // already active, so only the Dock click can bring setup back.
            XCTAssertTrue(controller.resumeAgentLoginIfWaiting())
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.last?.provider, provider)
            XCTAssertEqual(intro.loginPrompts.last?.signedIn, false)
            XCTAssertEqual(intro.loginPrompts.last?.message, gateMessage)
            XCTAssertFalse(controller.resumeAgentLoginIfWaiting(), "\(provider)")
        }
    }

    func testLoginSuccessShowsWorkspaceLastAndWorkspaceSelectionCompletesOnboarding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var authenticated = false
        var events: [String] = []
        var workingDirectoryWrites: [String] = []
        var workspaceOpenCount = 0
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            setOnboardingNotchOverrideActive: {
                events.append("notch:\($0)")
            },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in authenticated },
            makeProviderLogin: { provider in
                let login = FakeProviderLogin(provider: provider)
                login.onStart = {
                    DispatchQueue.main.async {
                        authenticated = true
                        login.finish(.exited(0))
                    }
                }
                return login
            },
            runtimePollInterval: 0.01,
            authPollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare {
                    events.append("picker")
                    completion("/Users/example/dev")
                }
            },
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: {
                events.append("workspaceOpen")
                workspaceOpenCount += 1
            }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginAction()
        waitForMainQueue(after: 0.05)

        XCTAssertEqual(intro.workspacePromptPaths, [NSHomeDirectory()])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        events.removeAll()
        intro.performWorkspaceAction()

        XCTAssertEqual(workingDirectoryWrites, ["/Users/example/dev"])
        XCTAssertEqual(events, ["dismiss", "notch:false", "picker", "notch:true"])
        XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.intro])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        completeSessionControlsTutorial(controller)

        XCTAssertEqual(workspaceOpenCount, 1)
        XCTAssertEqual(
            intro.tutorialPresentations.map(\.screen),
            [.intro, .recording, .recordingActive, .playback, .cancellation, .workspace]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.started.path))
        XCTAssertNil(OnboardingResumeState.load())
    }

    func testTutorialMovesFromRecordingActiveToPlaybackWhileWaitingForResponse() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let controller = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: intro)
        beginSessionControlsTutorial(controller, intro: intro, provider: .codex)

        controller.noteTutorialResponseReady("Startup greeting")
        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        controller.noteTutorialRecordingSent()
        controller.noteTutorialResponseReady("")
        controller.noteTutorialResponseReady("   ")
        controller.noteTutorialPlaybackRequested()

        XCTAssertEqual(
            intro.tutorialPresentations.map(\.screen),
            [.intro, .recording, .recordingActive, .playback]
        )
        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialPlayback)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        controller.noteTutorialResponseReady("Hello, how are you?")
        controller.noteTutorialPlaybackRequested()

        XCTAssertEqual(
            intro.tutorialPresentations.map(\.screen),
            [.intro, .recording, .recordingActive, .playback]
        )
        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialPlayback)
    }

    func testTutorialUsesExactLocalReplyAndSingleGestureReplay() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let controller = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: intro)
        beginSessionControlsTutorial(controller, intro: intro, provider: .codex)

        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        XCTAssertEqual(
            controller.noteTutorialRecordingSent(),
            OnboardingSessionControlsTutorial.deterministicReply
        )
        controller.noteTutorialResponseReady("provider response")
        XCTAssertNil(controller.noteTutorialPlaybackRequested())

        controller.noteTutorialResponseReady(OnboardingSessionControlsTutorial.deterministicReply)
        XCTAssertEqual(controller.noteTutorialPlaybackRequested(), .play)
        XCTAssertNil(controller.noteTutorialPlaybackRequested())
        controller.noteTutorialPlaybackStarted()
        XCTAssertEqual(
            controller.noteTutorialPlaybackFinished(),
            OnboardingSessionControlsTutorial.deterministicReply
        )

        XCTAssertEqual(controller.noteTutorialPlaybackRequested(), .replay)
        XCTAssertNil(controller.noteTutorialPlaybackRequested())
        XCTAssertEqual(intro.tutorialPresentations.last?.screen, .cancellation)
    }

    func testTutorialCancellationAcceptsWaitingOrPlayingReplayForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            for playBeforeCancelling in [false, true] {
                OnboardingResumeState.clear()
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }

                let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
                let intro = CapturingIntroPresenter()
                let controller = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: intro)
                beginSessionControlsTutorial(controller, intro: intro, provider: provider)

                controller.noteTutorialRecordingStarted()
                XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.intro, .recording, .recordingActive])
                XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialRecordingActive)

                controller.noteTutorialSpeechDetected()
                controller.noteTutorialRecordingSent()
                XCTAssertEqual(
                    intro.tutorialPresentations.map(\.screen),
                    [.intro, .recording, .recordingActive, .playback]
                )
                XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialPlayback)

                controller.noteTutorialResponseReady("Hello, how are you?")
                controller.noteTutorialCancelRequested()
                controller.noteTutorialPlaybackRequested()
                controller.noteTutorialCancelRequested()
                controller.noteTutorialPlaybackStarted()
                controller.noteTutorialCancelRequested()

                XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialPlayback)
                XCTAssertEqual(
                    controller.noteTutorialPlaybackFinished(),
                    "Hello, how are you?"
                )
                XCTAssertEqual(
                    intro.tutorialPresentations.map(\.screen),
                    [.intro, .recording, .recordingActive, .playback, .cancellation]
                )
                XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialCancellation)

                if playBeforeCancelling {
                    controller.noteTutorialPlaybackRequested()
                }
                controller.noteTutorialCancelRequested()

                XCTAssertEqual(
                    intro.tutorialPresentations.map(\.screen),
                    [.intro, .recording, .recordingActive, .playback, .cancellation, .workspace]
                )
                XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialWorkspace)
                controller.noteTutorialPlaybackStarted()
                XCTAssertNil(controller.noteTutorialPlaybackFinished())
            }
        }
    }

    func testTutorialRecognizesPlaybackThatStartedBeforeGesturePoll() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let controller = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: intro)
        beginSessionControlsTutorial(controller, intro: intro, provider: .codex)
        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        controller.noteTutorialRecordingSent()
        controller.noteTutorialResponseReady("Hello, how are you?")

        controller.noteTutorialPlaybackRequested(playbackActive: true)
        controller.noteTutorialPlaybackFinished()

        XCTAssertEqual(intro.tutorialPresentations.last?.screen, .cancellation)
        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialCancellation)
    }

    func testTutorialResumeTransientSubstepsFallsBackToRecordingWithoutStaleState() throws {
        for step in [
            OnboardingStepID.tutorialRecordingActive,
            .tutorialPlayback,
            .tutorialCancellation,
        ] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            try Data().write(to: flagURLs.started)
            OnboardingResumeState.save(
                step: step,
                provider: .codex,
                parentPermissionsReviewed: true
            )
            let intro = CapturingIntroPresenter()
            let controller = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: intro)

            controller.showIfNeeded()

            XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.recording])
            XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialRecording)

            controller.noteTutorialPlaybackRequested()
            controller.noteTutorialCancelRequested()

            XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.recording])
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        }
    }

    func testTutorialRecordingUsesLocalSpeechPreparationForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            try Data().write(to: flagURLs.started)
            OnboardingResumeState.save(
                step: .tutorialRecording,
                provider: provider,
                parentPermissionsReviewed: true
            )
            let intro = CapturingIntroPresenter()
            var preparationCount = 0
            let controller = makeSessionControlsTutorialController(
                flagURLs: flagURLs,
                intro: intro,
                prepareTutorialSpeech: {
                    preparationCount += 1
                    return true
                }
            )

            controller.showIfNeeded()

            XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.recording])
            XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialRecording)
            XCTAssertEqual(preparationCount, 1, "provider: \(provider.rawValue)")
        }
    }

    func testTutorialResponseAndGestureGatesAreProviderNeutral() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var workspaceOpenCount = 0
            var tutorialSpeechActive = false
            let controller = makeSessionControlsTutorialController(
                flagURLs: flagURLs,
                intro: intro,
                prepareTutorialSpeech: { tutorialSpeechActive = true; return true },
                stopTutorialSpeech: { tutorialSpeechActive = false },
                workspaceOpen: {
                    XCTAssertFalse(tutorialSpeechActive)
                    workspaceOpenCount += 1
                }
            )

            beginSessionControlsTutorial(controller, intro: intro, provider: provider)
            XCTAssertTrue(tutorialSpeechActive)
            completeSessionControlsTutorial(controller)
            XCTAssertFalse(tutorialSpeechActive)

            XCTAssertEqual(
                intro.tutorialPresentations.map(\.screen),
                [.intro, .recording, .recordingActive, .playback, .cancellation, .workspace],
                "provider: \(provider.rawValue)"
            )
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: flagURLs.onboarded.path),
                "provider: \(provider.rawValue)"
            )
            XCTAssertEqual(workspaceOpenCount, 1, "provider: \(provider.rawValue)")
        }
    }

    func testTutorialWorkspaceToggleCanRetryAfterNoSuccessSignal() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var workspaceOpenCount = 0
        var tutorialSpeechActive = false
        let controller = makeSessionControlsTutorialController(
            flagURLs: flagURLs,
            intro: intro,
            prepareTutorialSpeech: { tutorialSpeechActive = true; return true },
            stopTutorialSpeech: { tutorialSpeechActive = false },
            workspaceOpen: { workspaceOpenCount += 1 }
        )

        beginSessionControlsTutorial(controller, intro: intro, provider: .codex)
        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        controller.noteTutorialRecordingSent()
        controller.noteTutorialResponseReady("Hello, how are you?")
        controller.noteTutorialPlaybackRequested()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialPlaybackFinished()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialCancelRequested()
        drainMainQueue()

        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialWorkspace)
        XCTAssertTrue(controller.isSessionControlsTutorialActive)
        XCTAssertFalse(tutorialSpeechActive, "The retained Workspace tutorial must not retain microphone ownership")
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        drainMainQueue()

        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialWorkspace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(workspaceOpenCount, 0)

        controller.noteTutorialWorkspaceToggled()
        drainMainQueue()

        XCTAssertNil(OnboardingResumeState.load())
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(workspaceOpenCount, 1)
    }

    func testTutorialWorkspaceToggleCompletesExactlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var workspaceOpenCount = 0
        let controller = makeSessionControlsTutorialController(
            flagURLs: flagURLs,
            intro: intro,
            workspaceOpen: { workspaceOpenCount += 1 }
        )

        beginSessionControlsTutorial(controller, intro: intro, provider: .codex)
        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        controller.noteTutorialRecordingSent()
        controller.noteTutorialResponseReady("Hello, how are you?")
        controller.noteTutorialPlaybackRequested()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialPlaybackFinished()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialCancelRequested()
        controller.noteTutorialWorkspaceToggled()
        controller.noteTutorialWorkspaceToggled()
        drainMainQueue()

        XCTAssertNil(OnboardingResumeState.load())
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(workspaceOpenCount, 1)
    }

    func testTutorialLocalSpeechPreparationFailureShowsRetryWithoutCompletingOnboarding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var speechPreparations = [false, true]
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { _ in },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { true },
            prepareTutorialSpeech: {
                speechPreparations.removeFirst()
            }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        intro.performWorkspaceAction()

        XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.sessionRetry])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(OnboardingResumeState.load()?.step, .tutorialSessionRetry)

        intro.performRuntimeRetry()
        XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.sessionRetry, .intro])

        completeSessionControlsTutorial(controller)

        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertNil(OnboardingResumeState.load())
    }

    func testWorkspaceSelectionPersistsBeforeCompletionAndOpensWorkspaceAfterUnlock() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var events: [String] = []
        var firstRunExperienceStates: [Bool] = []
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { events.append("persist:\($0)") },
            setOnboardingNotchOverrideActive: { events.append("notch:\($0)") },
            setFirstRunExperienceActive: {
                firstRunExperienceStates.append($0)
                events.append("firstRun:\($0)")
            },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare {
                    events.append("picker")
                    completion("/Users/example/dev")
                }
            },
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: { events.append("workspaceOpen") }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        events.removeAll()

        intro.performWorkspaceAction()

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "picker",
            "persist:/Users/example/dev",
            "notch:true",
        ])
        XCTAssertEqual(intro.tutorialPresentations.map(\.screen), [.intro])
        XCTAssertEqual(firstRunExperienceStates, [true])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        completeSessionControlsTutorial(controller)

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "picker",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
            "notch:false",
            "firstRun:false",
            "workspaceOpen",
        ])
        XCTAssertEqual(firstRunExperienceStates, [true, false])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testWorkspaceTutorialDoesNotFinishUntilAllControlEventsSucceed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var events: [String] = []
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { events.append("persist:\($0)") },
            setOnboardingNotchOverrideActive: { events.append("notch:\($0)") },
            setFirstRunExperienceActive: { events.append("firstRun:\($0)") },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { false },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: { events.append("workspaceOpen") }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.completeCinematic()
        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        events.removeAll()

        intro.performWorkspaceAction()

        XCTAssertEqual(events, ["dismiss", "notch:false", "persist:/Users/example/dev", "notch:true"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        waitForMainQueue(after: 0.08)

        XCTAssertEqual(events, ["dismiss", "notch:false", "persist:/Users/example/dev", "notch:true"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        completeSessionControlsTutorial(controller)

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
            "notch:false",
            "firstRun:false",
            "workspaceOpen",
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testWorkspaceTutorialCompletesAfterOrderedControlEventsWhenMotionAllowed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var events: [String] = []
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { events.append("persist:\($0)") },
            setOnboardingNotchOverrideActive: { events.append("notch:\($0)") },
            setFirstRunExperienceActive: { events.append("firstRun:\($0)") },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { false },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: { events.append("workspaceOpen") }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.completeCinematic()
        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        events.removeAll()

        intro.performWorkspaceAction()

        XCTAssertEqual(events, ["dismiss", "notch:false", "persist:/Users/example/dev", "notch:true"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        completeSessionControlsTutorial(controller)

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
            "notch:false",
            "firstRun:false",
            "workspaceOpen",
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.started.path))
        XCTAssertNil(OnboardingResumeState.load())
    }

    func testWorkspaceTutorialRetainsControllerOwnedPresenterUntilDismissalCompletes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        var events: [String] = []
        var scheduledWorkspaceOpen: (() -> Void)?
        let presenterFactory = DeferredDismissIntroPresenterFactory { events.append($0) }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { events.append("persist:\($0)") },
            setOnboardingNotchOverrideActive: { events.append("notch:\($0)") },
            setFirstRunExperienceActive: { events.append("firstRun:\($0)") },
            permissionStatus: { _ in .granted },
            makeIntroController: { presenterFactory.makePresenter() },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { scheduledWorkspaceOpen = $0 },
            openWorkspaceAfterCompletion: { events.append("workspaceOpen") }
        )

        controller.showIfNeeded()
        presenterFactory.presenter?.continueThroughPermissions()

        XCTAssertNotNil(presenterFactory.presenter)

        presenterFactory.presenter?.performCodexAction()
        waitForMainQueue(after: 0.05)
        events.removeAll()

        presenterFactory.presenter?.performWorkspaceAction()

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
        ])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertNotNil(presenterFactory.presenter)
        XCTAssertFalse(events.contains("firstRun:false"))
        XCTAssertFalse(events.contains("workspaceOpen"))

        completeSessionControlsTutorial(controller)

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
        ])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertTrue(controller.shouldConsumeWorkspaceToggleRequest)

        presenterFactory.presenter?.completeDismissal()
        drainMainQueue()

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
            "notch:false",
            "firstRun:false",
            "deinit",
        ])
        XCTAssertNotNil(scheduledWorkspaceOpen)
        XCTAssertFalse(events.contains("workspaceOpen"))
        XCTAssertTrue(controller.shouldConsumeWorkspaceToggleRequest)

        scheduledWorkspaceOpen?()
        scheduledWorkspaceOpen?()
        drainMainQueue()

        XCTAssertEqual(events, [
            "dismiss",
            "notch:false",
            "persist:/Users/example/dev",
            "notch:true",
            "dismiss",
            "notch:false",
            "firstRun:false",
            "deinit",
            "workspaceOpen",
        ])
        XCTAssertNil(presenterFactory.presenter)
        XCTAssertFalse(controller.shouldConsumeWorkspaceToggleRequest)
    }

    func testWorkspaceCancelRestoresFinalIntroStepWithoutPersisting() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var workingDirectoryWrites: [String] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare {
                    completion(nil)
                }
            },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        intro.performWorkspaceAction()

        XCTAssertEqual(intro.workspacePromptPaths, [NSHomeDirectory(), NSHomeDirectory()])
        XCTAssertTrue(workingDirectoryWrites.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testWorkspaceContinuePersistsExistingPathWithoutOpeningPicker() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var workingDirectoryWrites: [String] = []
        var pickerCalls = 0
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { _, _ in pickerCalls += 1 },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()

        intro.performWorkspaceContinueAction()

        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        XCTAssertEqual(workingDirectoryWrites, ["/Users/example/current"])
        XCTAssertEqual(pickerCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testWorkspaceContinueUsesHomeFallbackWithoutOpeningPicker() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var workingDirectoryWrites: [String] = []
        var pickerCalls = 0
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "" },
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { _, _ in pickerCalls += 1 },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()

        intro.performWorkspaceContinueAction()

        XCTAssertEqual(intro.workspacePromptPaths, [NSHomeDirectory()])
        XCTAssertEqual(workingDirectoryWrites, [NSHomeDirectory()])
        XCTAssertEqual(pickerCalls, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testInterruptedReadyResumeRestoresWorkspaceWithoutCinematicOrSettings() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.started)
        OnboardingResumeState.save(step: .ready, provider: .claude, parentPermissionsReviewed: true)
        let intro = CapturingIntroPresenter()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            runtimeAlreadyInstalled: { _ in true },
            isAgentAuthenticated: { _ in true },
            reduceMotion: { false }
        )

        controller.showIfNeeded()

        XCTAssertEqual(intro.presentCallCount, 0)
        XCTAssertEqual(intro.workspacePromptPaths, [NSHomeDirectory()])
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)
    }

    func testUpgradeMissingAgentChoiceRunsFocusedProviderFlowWithoutWorkspace() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var notchOverrideStates: [Bool] = []
        var providerWrites: [GeneralConfig.AgentProvider] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setAgentProvider: { providerWrites.append($0) },
            setOnboardingNotchOverrideActive: { notchOverrideStates.append($0) },
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()

        XCTAssertEqual(providerWrites, [.claude])
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertEqual(notchOverrideStates, [true, false])
    }

    func testOnboardedUserWithoutSessionRunDoesNotReopenOnboarding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.sessionRun.path))
        XCTAssertTrue(intro.permissionPrompts.isEmpty)
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
    }

    /// An already-granted permission step says so in its subtitle, has no
    /// button, and moves on by itself to the next step.
    func testGrantedPermissionStepsSayGrantedAndMoveOnByThemselves() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.granted) }
        )
        statuses[.accessibility] = .denied
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            requestPermissionSetup: { _, _, _ in },
            permissionStatus: { statuses[$0] ?? .granted },
            makeIntroController: { intro },
            grantedPermissionAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        for _ in 0..<6 { drainMainQueue() }

        let prompts = intro.permissionPrompts
        XCTAssertEqual(prompts.map(\.permission), [.microphone, .inputMonitoring, .accessibility])
        XCTAssertEqual(prompts[0].supportingCopy, "Your mic is already on.")
        XCTAssertEqual(prompts[1].supportingCopy, "Input monitoring is already on.")
        XCTAssertTrue(prompts[0].autoAdvances)
        XCTAssertTrue(prompts[1].autoAdvances)
        XCTAssertFalse(prompts[2].autoAdvances)
        XCTAssertEqual(prompts[2].buttonTitle, OnboardingPermissionTreatment.buttonTitle)
        withExtendedLifetime(controller) {}
    }

    func testFreshPermissionDenialReturnsToSameIntroPrompt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.granted) }
        )
        statuses[.accessibility] = .denied
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            requestPermissionSetup: { _, _, _ in },
            permissionStatus: { statuses[$0] ?? .granted },
            makeIntroController: { intro },
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        // RR-620: the granted steps before it show too, each with Continue.
        intro.continueThroughPermissions()
        intro.performPermissionAction()
        NotificationCenter.default.post(
            name: .relayPermissionSetupEndedWithoutGrant,
            object: PermissionSetupLifecycleEvent(permission: .accessibility, source: .onboarding)
        )
        drainMainQueue()

        XCTAssertEqual(
            intro.permissionPrompts.map(\.permission),
            [.microphone, .inputMonitoring, .accessibility, .accessibility]
        )
    }

    func testPostOnboardingPermissionLossDoesNotOpenOnboarding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        try Data().write(to: flagURLs.sessionRun)
        let intro = CapturingIntroPresenter()
        let presentation = OnboardingPresentationState()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            presentation: presentation,
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        XCTAssertEqual(intro.presentCallCount, 0)
        XCTAssertTrue(intro.permissionPrompts.isEmpty)
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)
        XCTAssertFalse(presentation.isPresented)
    }

    func testManualRedoOnCompletedInstallKeepsExistingConfigUntilUserActsAndShowsWorkspaceLast() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var providerWrites: [GeneralConfig.AgentProvider] = []
        var workingDirectoryWrites: [String] = []
        var firstRunExperienceStates: [Bool] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            getAgentProvider: { .claude },
            setAgentProvider: { providerWrites.append($0) },
            setWorkingDirectory: { workingDirectoryWrites.append($0) },
            setFirstRunExperienceActive: { firstRunExperienceStates.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/new-workspace") }
            },
            reduceMotion: { true }
        )

        controller.showManualRedo()

        intro.continueThroughPermissions()

        XCTAssertEqual(intro.presentCallCount, 1)
        XCTAssertEqual(intro.events, ["cinematic"])
        XCTAssertEqual(firstRunExperienceStates, [true])
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)
        XCTAssertTrue(providerWrites.isEmpty)
        XCTAssertTrue(workingDirectoryWrites.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))

        intro.completeCinematic()

        intro.continueThroughPermissions()
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.claude])

        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)

        intro.performLoginContinue()

        XCTAssertEqual(providerWrites, [.claude])
        XCTAssertEqual(intro.runtimePrompts.last?.provider, .claude)
        XCTAssertEqual(intro.loginPrompts.last?.provider, .claude)
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])

        intro.performWorkspaceAction()

        XCTAssertEqual(workingDirectoryWrites, ["/Users/example/new-workspace"])
        completeSessionControlsTutorial(controller)
        XCTAssertEqual(firstRunExperienceStates, [true, false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))
    }

    func testManualRedoRelaunchDuringPermissionSetupRestoresAgentAndWorkspaceStages() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.granted) }
        )
        statuses[.screenRecording] = .denied
        let firstIntro = CapturingIntroPresenter()
        var permissionRequests: [PermissionKind] = []
        let firstController = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getAgentProvider: { .claude },
            requestPermissionSetup: { kind, _, _ in permissionRequests.append(kind) },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: { firstIntro },
            reduceMotion: { false }
        )

        firstController.showManualRedo()
        firstIntro.completeCinematic()
        firstIntro.continueThroughPermissions()
        XCTAssertEqual(firstIntro.permissionPrompts.map(\.permission), PermissionKind.guidedSetupOrder)
        firstIntro.performPermissionAction()
        XCTAssertEqual(permissionRequests, [.screenRecording])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))

        statuses[.screenRecording] = .granted
        let resumedIntro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        var providerWrites: [GeneralConfig.AgentProvider] = []
        var workspaceWrites: [String] = []
        var firstRunExperienceStates: [Bool] = []
        let resumedController = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            getAgentProvider: { .claude },
            setAgentProvider: { providerWrites.append($0) },
            setWorkingDirectory: { workspaceWrites.append($0) },
            setFirstRunExperienceActive: { firstRunExperienceStates.append($0) },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: { resumedIntro },
            makeSetupInstaller: { installer },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/recovered-workspace") }
            },
            reduceMotion: { true }
        )

        resumedController.showIfNeeded()

        // The relaunch comes back after Screen Recording: the person asked
        // for it and it is now granted, so its step moves on without
        // Continue, and nothing earlier shows again.
        XCTAssertEqual(firstRunExperienceStates, [true])
        XCTAssertFalse(resumedIntro.permissionPrompts.contains { $0.permission == .screenRecording })
        XCTAssertEqual(resumedIntro.permissionPrompts.map(\.permission),
                       Array(PermissionKind.guidedSetupOrder.drop { $0 != .screenRecording }.dropFirst()))
        resumedIntro.continueThroughPermissions()
        XCTAssertEqual(resumedIntro.agentChoiceSelectedProviders, [.claude])
        resumedIntro.performClaudeAction()
        waitForMainQueue(after: 0.05)
        resumedIntro.performLoginContinue()

        XCTAssertEqual(providerWrites, [.claude])
        XCTAssertEqual(resumedIntro.loginPrompts.last?.provider, .claude)
        XCTAssertEqual(resumedIntro.workspacePromptPaths, ["/Users/example/current"])

        resumedIntro.performWorkspaceAction()

        XCTAssertEqual(workspaceWrites, ["/Users/example/recovered-workspace"])
        completeSessionControlsTutorial(resumedController)
        XCTAssertEqual(firstRunExperienceStates, [true, false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))
    }

    func testManualRedoRelaunchFromReadyResumeStateStillRequiresWorkspace() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        try Data().write(to: flagURLs.manualRedo)
        OnboardingResumeState.save(
            step: .ready,
            provider: .claude,
            parentPermissionsReviewed: true
        )
        let intro = CapturingIntroPresenter()
        var workspaceWrites: [String] = []
        var firstRunExperienceStates: [Bool] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            setWorkingDirectory: { workspaceWrites.append($0) },
            setFirstRunExperienceActive: { firstRunExperienceStates.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/recovered-workspace") }
            },
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        XCTAssertEqual(firstRunExperienceStates, [true])
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        intro.performWorkspaceAction()

        XCTAssertEqual(workspaceWrites, ["/Users/example/recovered-workspace"])
        completeSessionControlsTutorial(controller)
        XCTAssertEqual(firstRunExperienceStates, [true, false])
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))
    }

    func testRepeatedManualRedoKeepsActiveIntroWithoutSettingsPresentation() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let presentation = OnboardingPresentationState()
        var firstRunExperienceStates: [Bool] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            presentation: presentation,
            setFirstRunExperienceActive: { firstRunExperienceStates.append($0) },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            reduceMotion: { true }
        )

        controller.showManualRedo()

        intro.continueThroughPermissions()
        let firstSerial = presentation.presentationSerial
        controller.showManualRedo()
        intro.continueThroughPermissions()

        XCTAssertEqual(firstSerial, 0)
        XCTAssertEqual(presentation.presentationSerial, firstSerial)
        XCTAssertFalse(presentation.isPresented)
        XCTAssertEqual(intro.presentCallCount, 1)
        XCTAssertEqual(firstRunExperienceStates, [true])
        XCTAssertTrue(intro.agentChoiceSelectedProviders.isEmpty)

        intro.completeCinematic()

        intro.continueThroughPermissions()
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])
    }

    func testGrantPermissionActionWorksAcrossThreeCompletedManualRedos() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let intros = (0..<3).map { _ in CapturingIntroPresenter() }
        var introIndex = 0
        var cancellationSources: [PermissionSetupSource?] = []
        var requests: [(PermissionKind, PermissionSetupSource)] = []
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.granted) }
        )
        statuses[.microphone] = .denied
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: .testURLs(in: directory),
            getAgentProvider: { .codex },
            setWorkingDirectory: { _ in },
            requestPermissionSetup: { kind, source, _ in requests.append((kind, source)) },
            cancelPermissionSetup: { cancellationSources.append($0) },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: {
                defer { introIndex += 1 }
                return intros[introIndex]
            },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/workspace") }
            },
            reduceMotion: { false }
        )

        for (index, intro) in intros.enumerated() {
            controller.showManualRedo()
            intro.continueThroughPermissions()
            XCTAssertEqual(cancellationSources.last!, .onboarding)
            XCTAssertEqual(intro.presentCallCount, 1)

            intro.completeCinematic()

            intro.continueThroughPermissions()
            XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
            intro.performPermissionAction()
            XCTAssertEqual(requests.map(\.0), Array(repeating: .microphone, count: index + 1))
            XCTAssertEqual(requests.last?.1, .onboarding)

            statuses[.microphone] = .granted
            postGrant(.microphone)
            drainMainQueue()
            intro.continueThroughPermissions()
            XCTAssertEqual(intro.permissionPrompts.map(\.permission), PermissionKind.guidedSetupOrder)
            intro.performCodexAction()
            waitForMainQueue(after: 0.05)
            intro.performLoginContinue()
            XCTAssertEqual(intro.workspacePromptPaths, [NSHomeDirectory()])

            intro.performWorkspaceAction()
            completeSessionControlsTutorial(controller)
            XCTAssertEqual(introIndex, index + 1)
            statuses[.microphone] = .denied
        }

        XCTAssertEqual(
            cancellationSources.compactMap { $0 }.filter { $0 == .onboarding }.count,
            6
        )
    }

    func testOnboardingControllerDoesNotDefineDedicatedWindowSurface() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingController.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertFalse(contents.contains("OnboardingSurfaceControlling"))
        XCTAssertFalse(contents.contains("OnboardingNotchSurfaceController"))
        XCTAssertFalse(contents.contains("OnboardingNotchPanel"))
        XCTAssertFalse(contents.contains("NSPanel"))
        XCTAssertFalse(contents.contains("setActivationPolicy"))
    }

    func testIntroRecreatesAKeyEligiblePanelForInteractivePermissionActions() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingIntroController.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(contents.contains("let p = BoardOverlayPanel()"))
        XCTAssertTrue(contents.contains("p.keyEligible = true"))
        XCTAssertTrue(contents.contains("p.makeKey()"))
    }

    func testMountedTutorialPanelOrdersOutBeforeWorkspaceStartsClosed() throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let intro = OnboardingIntroController()
        intro.presentTutorial(
            OnboardingTutorialPresentation(
                screen: .workspace,
                reduceMotion: false,
                message: nil
            ),
            retryAction: {}
        )
        drainMainQueue()

        let tutorialPanel = try XCTUnwrap(
            application.windows.compactMap { $0 as? BoardOverlayPanel }.first {
                !existingWindows.contains(ObjectIdentifier($0))
            }
        )
        XCTAssertTrue(tutorialPanel.isVisible)

        let workspace = ProgramBoardOverlayController(boardRouteResolver: { .programBoard })
        workspace.setRequiresConfirmedProjectProvider { false }
        let dismissalCompleted = expectation(description: "Tutorial panel ordered out")

        intro.dismiss {
            XCTAssertFalse(tutorialPanel.isVisible)
            XCTAssertNil(tutorialPanel.contentView)
            XCTAssertFalse(workspace.isVisible)
            XCTAssertTrue(
                application.windows.compactMap { $0 as? BoardOverlayPanel }.filter {
                    !existingWindows.contains(ObjectIdentifier($0)) && $0.isVisible
                }.isEmpty
            )

            XCTAssertTrue(workspace.showWork())
            guard let workspacePanel = application.windows.compactMap({ $0 as? BoardOverlayPanel }).first(where: {
                $0 !== tutorialPanel
                    && !existingWindows.contains(ObjectIdentifier($0))
                    && $0.isVisible
            }) else {
                XCTFail("Workspace did not mount a separate visible panel")
                dismissalCompleted.fulfill()
                return
            }
            guard let container = workspacePanel.contentView as? BoardRevealContainerView else {
                XCTFail("Workspace panel did not mount its reveal container")
                workspacePanel.orderOut(nil)
                dismissalCompleted.fulfill()
                return
            }

            XCTAssertTrue(container.isPreparedForOpening)
            workspacePanel.orderOut(nil)
            dismissalCompleted.fulfill()
        }

        wait(for: [dismissalCompleted], timeout: 3)
    }

    /// RR-583: onboarding and the tutorial present in the Workspace's
    /// detached window: revealed in the docked surface under the notch, then
    /// dropped into the same window, which docks back into the notch to close.
    func testOnboardingRequestsTheWorkspaceDetachedWindowPresentation() throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let intro = OnboardingIntroController()
        intro.presentTutorial(
            OnboardingTutorialPresentation(screen: .workspace, reduceMotion: false, message: nil),
            retryAction: {}
        )

        let panel = try XCTUnwrap(
            application.windows.compactMap { $0 as? BoardOverlayPanel }.first {
                !existingWindows.contains(ObjectIdentifier($0)) && $0.isVisible
            }
        )
        defer { panel.orderOut(nil) }
        let screen = try XCTUnwrap(panel.screen ?? NSScreen.main)
        let docked = BoardOverlayPanel.dockedFrame(on: screen)
        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertEqual(panel.frame, docked, "The reveal plays in the Workspace's docked surface")
        XCTAssertTrue(panel.contentView is BoardRevealContainerView)

        waitUntil("detached") { panel.presentation == .detached && !panel.isAnimatingFrame }
        XCTAssertEqual(
            panel.frame,
            WorkspaceWindowPlacement.firstPlacement(docked: docked, visibleFrame: screen.visibleFrame),
            "It drops to the Workspace's first window frame"
        )
        XCTAssertTrue(panel.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
        XCTAssertEqual(panel.level, .normal)
        XCTAssertEqual(panel.title, OnboardingIntroPolicy.windowTitle)

        let dismissed = expectation(description: "Dismissed")
        // RR-582: the close flies back to the pointer's display.
        let closeScreen = WorkspaceWindowPlacement.closeScreen(
            pointer: NSEvent.mouseLocation,
            windowScreen: panel.screen
        )
        intro.dismiss {
            XCTAssertFalse(panel.isVisible)
            dismissed.fulfill()
        }
        waitUntil("docked") { panel.presentation == .docked }
        if let dockScreen = closeScreen {
            XCTAssertEqual(panel.frame, BoardOverlayPanel.dockedFrame(on: dockScreen),
                           "It flies back under the notch before it closes")
        }
        wait(for: [dismissed], timeout: 5)
    }

    func testDetachedOnboardingRedButtonClosesSetupAtOnce() throws {
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        let intro = OnboardingIntroController()
        var closeRequests = 0
        intro.setWindowCloseHandler {
            closeRequests += 1
            intro.dismiss {}
        }
        intro.presentTutorial(
            OnboardingTutorialPresentation(screen: .intro, reduceMotion: false, message: nil),
            retryAction: {}
        )
        let panel = try XCTUnwrap(
            application.windows.compactMap { $0 as? BoardOverlayPanel }.first {
                !existingWindows.contains(ObjectIdentifier($0)) && $0.isVisible
            }
        )
        defer { panel.orderOut(nil) }
        waitUntil("detached") { panel.presentation == .detached && !panel.isAnimatingFrame }

        panel.performClose(nil)
        XCTAssertEqual(closeRequests, 1)
        XCTAssertFalse(panel.isVisible, "Like the Workspace's, the red button hides the window at once")
        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertNil(panel.contentView)
    }

    func testOnboardingWindowCloseFinishesSetupLaterForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var notchOverrideStates: [Bool] = []
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: flagURLs,
                setOnboardingNotchOverrideActive: { notchOverrideStates.append($0) },
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in false },
                runtimePollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.last?.signedIn, false, provider.rawValue)

            var dismissed = 0
            intro.onDismiss = { dismissed += 1 }
            intro.performWindowClose()

            XCTAssertEqual(dismissed, 1, provider.rawValue)
            XCTAssertEqual(notchOverrideStates.last, false, provider.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path), provider.rawValue)
            XCTAssertTrue(
                OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs, usesProjectRegistryV2: false),
                "Closing the window leaves setup to finish later"
            )
            XCTAssertEqual(OnboardingResumeState.load()?.step, .agentLogin, provider.rawValue)

            intro.performWindowClose()
            XCTAssertEqual(dismissed, 1, "A closed setup ignores a stale close")
        }
    }

    private func waitUntil(_ label: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "Timed out waiting until \(label)")
    }

    func testOnboardingControllerDoesNotConstructSettingsHostedOnboarding() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingController.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertFalse(contents.contains("OnboardingView("))
        XCTAssertFalse(contents.contains("presentation.present("))
        XCTAssertFalse(contents.contains("openSettingsHost"))
        XCTAssertFalse(contents.contains("setModel("))
        XCTAssertFalse(contents.contains("setCodexReasoningEffort("))
    }

    func testRevealCompletionStartsTimelineOnlyWhenSurfaceIsStillActive() {
        XCTAssertEqual(
            OnboardingIntroPolicy.completionPlan(
                revealCompleted: true,
                skipRequested: false,
                timelineComplete: false,
                isCompleting: false
            ),
            OnboardingIntroCompletionPlan(
                startsTimeline: true,
                cleansUpSurface: false,
                performsHandoff: false
            )
        )
        XCTAssertFalse(OnboardingIntroPolicy.completionPlan(
            revealCompleted: true,
            skipRequested: false,
            timelineComplete: false,
            isCompleting: true
        ).startsTimeline)
    }

    func testSkipAndTimelineCompletionUseSameHandoffPlanWithoutCleanup() {
        let skip = OnboardingIntroPolicy.completionPlan(
            revealCompleted: false,
            skipRequested: true,
            timelineComplete: false,
            isCompleting: false
        )
        let complete = OnboardingIntroPolicy.completionPlan(
            revealCompleted: true,
            skipRequested: false,
            timelineComplete: true,
            isCompleting: false
        )

        XCTAssertEqual(skip.cleansUpSurface, false)
        XCTAssertEqual(skip.performsHandoff, true)
        XCTAssertEqual(complete, skip)
    }

    func testTimelineTypesOnlyTitleThenCrossfadesCompleteLaterPhrases() {
        let first = OnboardingIntroTimeline.phrases[0]
        let firstCount = Double(Array(first).count)
        let brandTypeDuration = (firstCount - 1) * OnboardingIntroTimeline.typingInterval

        XCTAssertEqual(OnboardingIntroTimeline.frame(at: 0).text, "R/")
        XCTAssertTrue(OnboardingIntroTimeline.frame(at: 0).cursorVisible)
        XCTAssertEqual(
            OnboardingIntroTimeline.frame(
                at: OnboardingIntroTimeline.initialBrandHold
                    + OnboardingIntroTimeline.typingInterval
                    + 0.001
            ).text,
            "Re /"
        )

        let full = OnboardingIntroTimeline.frame(
            at: OnboardingIntroTimeline.initialBrandHold + brandTypeDuration
        )
        XCTAssertEqual(full.activePhrase, first)
        XCTAssertEqual(full.text, "\(first) /")
        XCTAssertEqual(full.dotFieldProgress, 0, accuracy: 0.001)
        XCTAssertEqual(full.dotFieldOpacity, 0, accuracy: 0.001)

        let holding = OnboardingIntroTimeline.frame(
            at: OnboardingIntroTimeline.initialBrandHold
                + brandTypeDuration
                + OnboardingIntroTimeline.dotFieldTravel / 2
        )
        XCTAssertEqual(holding.text, "\(first) /")
        XCTAssertEqual(holding.dotFieldProgress, 0.5, accuracy: 0.01)
        XCTAssertEqual(holding.dotFieldOpacity, 0.5, accuracy: 0.01)

        let fadingOut = OnboardingIntroTimeline.frame(
            at: OnboardingIntroTimeline.initialBrandHold
                + brandTypeDuration
                + OnboardingIntroTimeline.dotFieldTravel
                + OnboardingIntroTimeline.brandSettle
                + OnboardingPostTitleTransition.fadeOutDuration / 2
        )
        XCTAssertEqual(fadingOut.text, "Relay Runner /")
        XCTAssertEqual(fadingOut.textOpacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(
            fadingOut.textBlurRadius,
            OnboardingPostTitleTransition.blurRadius / 2,
            accuracy: 0.01
        )

        let fadingIn = OnboardingIntroTimeline.frame(
            at: OnboardingIntroTimeline.initialBrandHold
                + brandTypeDuration
                + OnboardingIntroTimeline.dotFieldTravel
                + OnboardingIntroTimeline.brandSettle
                + OnboardingPostTitleTransition.fadeOutDuration
                + OnboardingPostTitleTransition.swapGap
                + OnboardingPostTitleTransition.fadeInDuration / 2
        )
        XCTAssertEqual(fadingIn.text, "First thing’s first /")
        XCTAssertEqual(fadingIn.textOpacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(
            fadingIn.textBlurRadius,
            OnboardingPostTitleTransition.blurRadius / 2,
            accuracy: 0.01
        )
    }

    func testBrandSettlesThenFadesAndBlursWithoutErasing() {
        let brandPhrase = OnboardingIntroTimeline.phrases[0]
        let brandCount = Double(Array(brandPhrase).count)
        let settleStart = OnboardingIntroTimeline.initialBrandHold
            + (brandCount - 1) * OnboardingIntroTimeline.typingInterval
            + OnboardingIntroTimeline.dotFieldTravel
        let fadeStart = settleStart + OnboardingIntroTimeline.brandSettle

        XCTAssertEqual(
            OnboardingIntroTimeline.frame(
                at: settleStart + OnboardingIntroTimeline.brandSettle - 0.001
            ).text,
            "Relay Runner /"
        )
        XCTAssertEqual(
            OnboardingIntroTimeline.frame(at: fadeStart).text,
            "Relay Runner /"
        )
        let nearlyGone = OnboardingIntroTimeline.frame(
            at: fadeStart + OnboardingPostTitleTransition.fadeOutDuration - 0.001
        )
        XCTAssertEqual(nearlyGone.text, "Relay Runner /")
        XCTAssertLessThan(nearlyGone.textOpacity, 0.01)
        XCTAssertGreaterThan(nearlyGone.textBlurRadius, 5.9)
    }

    func testCursorBlinksWhileHoldingCopy() {
        let brandCount = Double(Array(OnboardingIntroTimeline.phrases[0]).count)
        let holdStart = OnboardingIntroTimeline.initialBrandHold
            + (brandCount - 1) * OnboardingIntroTimeline.typingInterval
        let nextBlinkPeriod = ceil(holdStart / OnboardingIntroTimeline.cursorBlinkPeriod)
            * OnboardingIntroTimeline.cursorBlinkPeriod

        let visible = OnboardingIntroTimeline.frame(at: nextBlinkPeriod + 0.10)
        let hidden = OnboardingIntroTimeline.frame(
            at: nextBlinkPeriod + OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.10
        )

        XCTAssertTrue(visible.cursorVisible)
        XCTAssertEqual(visible.renderedText, "Relay Runner /")
        XCTAssertEqual(visible.cursorOpacity, 1)
        XCTAssertFalse(hidden.cursorVisible)
        XCTAssertEqual(hidden.renderedText, "Relay Runner /")
        XCTAssertEqual(hidden.cursorOpacity, 0.5)
    }

    func testCursorKeepsBlinkingWhileTitleTypesAndLaterCopyFades() {
        let typingStart = OnboardingIntroTimeline.initialBrandHold
        let typedVisible = OnboardingIntroTimeline.frame(at: typingStart + 0.01)
        let typedHidden = OnboardingIntroTimeline.frame(
            at: typingStart + OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
        )
        XCTAssertNotEqual(typedVisible.cursorVisible, typedHidden.cursorVisible)

        let source = "I need a few permissions /"
        let target = "Let’s start with your mic /"
        let fadeStart = OnboardingPromptTransitionTimeline.initialHold
        let fadingVisible = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: fadeStart + 0.01
        )
        let fadingHidden = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: fadeStart + OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
        )
        XCTAssertTrue([source, target].contains(fadingVisible.text))
        XCTAssertTrue([source, target].contains(fadingHidden.text))
        XCTAssertNotEqual(fadingVisible.cursorVisible, fadingHidden.cursorVisible)
    }

    func testHostedOnboardingTitlesBlinkTheirSlashWithoutChangingCopy() {
        XCTAssertEqual(
            OnboardingBlinkingTitle.renderedText("Choose your workspace /", at: 0),
            "Choose your workspace /"
        )
        XCTAssertEqual(
            OnboardingBlinkingTitle.renderedText(
                "Choose your workspace /",
                at: OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
            ),
            "Choose your workspace /"
        )
        XCTAssertEqual(OnboardingBlinkingTitle.cursorOpacity(at: 0), 1)
        XCTAssertLessThan(
            OnboardingBlinkingTitle.cursorOpacity(
                at: OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
            ),
            0.52
        )
        XCTAssertGreaterThan(
            OnboardingBlinkingTitle.cursorOpacity(
                at: OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
            ),
            OnboardingCursorBlink.minimumOpacity
        )
    }

    func testTimelineCompletesOnFinalPermissionPhrase() {
        let complete = OnboardingIntroTimeline.frame(at: OnboardingIntroTimeline.duration)

        XCTAssertEqual(complete.activePhrase, "I need a few permissions")
        XCTAssertEqual(complete.text, "I need a few permissions /")
        XCTAssertTrue(complete.isComplete)
    }

    func testPermissionPromptTransitionSwapsCompleteStringsAtBlurredBoundary() {
        let source = "I need a few permissions /"
        let target = "Let’s start with your mic /"
        let fadeStart = OnboardingPromptTransitionTimeline.initialHold
        let swap = fadeStart + OnboardingPostTitleTransition.fadeOutDuration

        XCTAssertEqual(
            OnboardingPromptTransitionTimeline.frame(from: source, to: target, at: 0).text,
            source
        )

        let outgoing = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: fadeStart + OnboardingPostTitleTransition.fadeOutDuration / 2
        )
        XCTAssertEqual(outgoing.text, source)
        XCTAssertEqual(outgoing.textOpacity, 0.5, accuracy: 0.01)
        XCTAssertEqual(outgoing.textBlurRadius, 3, accuracy: 0.01)

        let incoming = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: swap
        )
        XCTAssertEqual(incoming.text, target)
        XCTAssertEqual(incoming.textOpacity, 0, accuracy: 0.001)
        XCTAssertEqual(incoming.textBlurRadius, 6, accuracy: 0.001)
        XCTAssertNotEqual(incoming.text, "/")

        let complete = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: OnboardingPromptTransitionTimeline.duration(from: source, to: target) + 0.001
        )
        XCTAssertEqual(complete.text, target)
        XCTAssertTrue(complete.isComplete)

        let layoutHeight = BoardRevealTransitionPlanner.expandedSurfaceHeight
        let textRect = OnboardingIntroTextLayout.drawRect(
            in: CGRect(x: 0, y: 0, width: 1512, height: layoutHeight),
            reserveWidth: 640,
            visibleWidth: 420
        )
        XCTAssertEqual(
            OnboardingIntroTextLayout.permissionControlsTop(forHeight: layoutHeight),
            textRect.minY
                + (OnboardingIntroTextLayout.lineHeight + 54)
                * (layoutHeight / OnboardingIntroTextLayout.referenceWorkspaceHeight),
            accuracy: 0.001
        )
    }

    func testEveryPostTitlePhaseUsesSharedFadeBlurPolicy() {
        for phase in OnboardingPromptPhase.allCases {
            XCTAssertEqual(phase.transitionPolicy, .fadeBlur)
        }
    }

    func testTutorialContentTransitionRetainsIncomingViewAndDrainsQueuedReplacement() {
        let completed = expectation(description: "Queued tutorial content replacement completes")

        DispatchQueue.main.async {
            let root = OnboardingIntroRootView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            let outgoing = NSView(frame: root.bounds)
            root.replaceContent(with: outgoing, policy: .immediate)

            var incoming: NSView? = NSView(frame: root.bounds)
            weak var weakIncoming = incoming
            root.replaceContent(with: incoming!, policy: .fadeBlur)
            incoming = nil

            XCTAssertNotNil(weakIncoming)

            let queued = NSView(frame: root.bounds)
            root.replaceContent(with: queued, policy: .fadeBlur)

            DispatchQueue.main.asyncAfter(
                deadline: .now() + OnboardingFlowMotion.surfaceTransitionDuration * 2 + 0.2
            ) {
                // The corner Skip button (RR-514) and the detached window's
                // buttons (RR-583) stay above every page.
                let isSkip: (NSView) -> Bool = { $0 is NSHostingView<OnboardingSkipButton> }
                let isOverlay: (NSView) -> Bool = { isSkip($0) || $0 is NSHostingView<DetachedWindowChrome> }
                XCTAssertTrue(root.subviews.last(where: { !isOverlay($0) }) === queued)
                XCTAssertTrue(root.subviews.last.map(isSkip) == true)
                XCTAssertTrue(root.subviews.dropLast().last is NSHostingView<DetachedWindowChrome>)
                XCTAssertEqual(queued.alphaValue, 1, accuracy: 0.001)

                let final = NSView(frame: root.bounds)
                root.replaceContent(with: final, policy: .immediate)
                XCTAssertTrue(root.subviews.last(where: { !isOverlay($0) }) === final)
                XCTAssertTrue(root.subviews.last.map(isSkip) == true)
                completed.fulfill()
            }
        }

        wait(for: [completed], timeout: 2)
    }

    func testPromptTransitionPreservesUnicodeGraphemesAcrossInterruptionAndReentry() {
        let source = "Preparing 👩🏽‍💻 /"
        let target = "Codex is ready /"
        XCTAssertEqual(
            OnboardingPromptTransitionTimeline.phrase(from: source),
            Array("Preparing 👩🏽‍💻")
        )

        let interrupted = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: OnboardingPromptTransitionTimeline.duration(from: source, to: target) * 0.45
        )
        XCTAssertTrue([source, target].contains(interrupted.text))
        let reentered = OnboardingPromptTransitionTimeline.frame(
            from: interrupted.text,
            to: "Choose your workspace /",
            at: 0
        )
        XCTAssertEqual(reentered.text, interrupted.text)

        let complete = OnboardingPromptTransitionTimeline.frame(
            from: interrupted.text,
            to: "Choose your workspace /",
            at: OnboardingPromptTransitionTimeline.duration(
                from: interrupted.text,
                to: "Choose your workspace /"
            ) + 0.001
        )
        XCTAssertEqual(complete.text, "Choose your workspace /")
        XCTAssertTrue(complete.isComplete)
    }

    func testPromptTransitionQueueFinishesTheActivePhraseThenCoalescesToLatestState() {
        var queue = OnboardingPromptTransitionQueue(activeTarget: "Preparing Codex /")

        queue.request("Codex is ready /")
        queue.request("Sign in to Codex /")

        let pending = queue.beginPendingTransition()
        XCTAssertEqual(pending?.source, "Preparing Codex /")
        XCTAssertEqual(pending?.target, "Sign in to Codex /")
        XCTAssertNil(queue.pendingTarget)
    }

    func testPromptTransitionQueueCancelsStalePendingStateWhenActiveStateReturns() {
        var queue = OnboardingPromptTransitionQueue(activeTarget: "Preparing Claude /")

        queue.request("Claude is ready /")
        queue.request("Preparing Claude /")

        XCTAssertNil(queue.beginPendingTransition())
    }

    func testReduceMotionResolvesPromptTransitionDirectlyToFinalCopy() {
        let source = "Preparing Codex /"
        let target = "Codex is ready /"

        let animated = OnboardingPromptTransitionTimeline.presentationFrame(
            from: source,
            to: target,
            at: 0,
            reduceMotion: false
        )
        let reduced = OnboardingPromptTransitionTimeline.presentationFrame(
            from: source,
            to: target,
            at: 0,
            reduceMotion: true
        )

        XCTAssertEqual(animated.text, source)
        XCTAssertFalse(animated.isComplete)
        XCTAssertEqual(reduced.text, target)
        XCTAssertTrue(reduced.isComplete)
    }

    func testRuntimeAndLoginPromptCopyUsesTheSamePolicyForCodexAndClaude() {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            let preparing = OnboardingIntroPromptCopy.runtime(
                OnboardingRuntimePromptPresentation(provider: provider, status: .idle)
            )
            let ready = OnboardingIntroPromptCopy.runtime(
                OnboardingRuntimePromptPresentation(provider: provider, status: .succeeded)
            )
            let failed = OnboardingIntroPromptCopy.runtime(
                OnboardingRuntimePromptPresentation(
                    provider: provider,
                    status: .failed(message: "Unavailable")
                )
            )
            let login = OnboardingIntroPromptCopy.agentLogin(
                OnboardingAgentLoginPromptPresentation(
                    provider: provider,
                    signedIn: false,
                    message: nil
                )
            )

            XCTAssertEqual(preparing, "Preparing \(provider.displayName) /")
            XCTAssertEqual(ready, "\(provider.displayName) is ready /")
            XCTAssertEqual(failed, "\(provider.displayName) setup needs attention /")
            XCTAssertEqual(login, provider == .codex ? "Sign in with ChatGPT /" : "Sign in to Claude /")
        }
    }

    func testTimelineUsesReadablePacingTargets() {
        XCTAssertEqual(OnboardingIntroTimeline.typingInterval, 0.065 / 2.25, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(OnboardingIntroTimeline.initialBrandHold, 0.65)
        XCTAssertEqual(
            OnboardingIntroTimeline.brandSettle,
            OnboardingPromptTransitionTimeline.initialHold
        )
        XCTAssertGreaterThanOrEqual(OnboardingIntroTimeline.phraseHold, 1.0)
        XCTAssertGreaterThanOrEqual(OnboardingIntroTimeline.finalPhraseHold, 1.4)
        XCTAssertEqual(OnboardingIntroTimeline.dotFieldTravel, 4.0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(OnboardingIntroTimeline.duration, 8.0)
        XCTAssertLessThanOrEqual(OnboardingIntroTimeline.duration, 9.0)
        XCTAssertGreaterThanOrEqual(OnboardingPromptTransitionTimeline.initialHold, 0.35)
        XCTAssertGreaterThanOrEqual(OnboardingPromptTransitionTimeline.finalHold, 0.30)
        XCTAssertEqual(
            OnboardingFlowMotion.surfaceTransitionDuration,
            RelayMotion.exitDuration + RelayMotion.replacementGap + RelayMotion.enterDuration,
            accuracy: 0.0001
        )
        XCTAssertEqual(OnboardingFlowMotion.controlsRevealDuration, 0.36 * RelayMotion.durationScale, accuracy: 0.001)
        XCTAssertGreaterThan(
            OnboardingFlowMotion.completedStepHold,
            OnboardingFlowMotion.surfaceTransitionDuration
        )
        XCTAssertEqual(OnboardingPostTitleTransition.blurRadius, 6)
        let contentStyle = OnboardingPostTitleTransition.contentStyle
        XCTAssertEqual(contentStyle.blurRadius, OnboardingPostTitleTransition.blurRadius)
        XCTAssertEqual(contentStyle.blur(hidden: true, reduceMotion: true), 0)
        XCTAssertEqual(
            contentStyle.scale(hidden: true, reduceMotion: false),
            RelayMotion.Style.surface.hiddenScale
        )
        XCTAssertEqual(contentStyle.scale(hidden: true, reduceMotion: true), 1)
    }

    func testRuntimeContentAnimationUsesSharedCurveAndReduceMotionCrossfade() {
        XCTAssertEqual(
            OnboardingFlowMotion.contentAnimation,
            RelayMotion.changeCurve.animation(duration: OnboardingFlowMotion.contentTransitionDuration)
        )
        XCTAssertEqual(
            OnboardingFlowMotion.contentAnimation(reduceMotion: false),
            OnboardingFlowMotion.contentAnimation
        )
        XCTAssertEqual(
            OnboardingFlowMotion.contentAnimation(reduceMotion: true),
            RelayMotion.change(reduceMotion: true)
        )
    }

    func testHeroCopyContractsAndExpandsOnlyWhileFading() {
        XCTAssertEqual(OnboardingIntroTextLayout.swapScale(forOpacity: 1, reduceMotion: false), 1)
        XCTAssertEqual(
            OnboardingIntroTextLayout.swapScale(forOpacity: 0, reduceMotion: false),
            RelayMotion.Style.text.hiddenScale
        )
        XCTAssertEqual(
            OnboardingIntroTextLayout.swapScale(forOpacity: 0.5, reduceMotion: false),
            (1 + RelayMotion.Style.text.hiddenScale) / 2,
            accuracy: 0.001
        )
        XCTAssertEqual(OnboardingIntroTextLayout.swapScale(forOpacity: 0, reduceMotion: true), 1)

        let source = "Preparing Codex /"
        let target = "Codex is ready /"
        let fadeStart = OnboardingPromptTransitionTimeline.initialHold
        let outgoing = OnboardingPromptTransitionTimeline.frame(
            from: source,
            to: target,
            at: fadeStart + OnboardingPostTitleTransition.fadeOutDuration / 2
        )
        XCTAssertLessThan(
            OnboardingIntroTextLayout.swapScale(forOpacity: outgoing.textOpacity, reduceMotion: false),
            1
        )
    }

    func testRuntimeInstallSurfaceOmitsTechnicalProgressSubtitlesAndEasesStateChanges() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingIntroController.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let runtimeStart = try XCTUnwrap(contents.range(of: "private struct OnboardingIntroRuntimePromptView"))
        let loginStart = try XCTUnwrap(contents.range(
            of: "struct OnboardingIntroAgentLoginPromptView",
            range: runtimeStart.upperBound..<contents.endIndex
        ))
        let runtimeSource = String(contents[runtimeStart.lowerBound..<loginStart.lowerBound])

        XCTAssertFalse(runtimeSource.contains("Starting setup..."))
        XCTAssertFalse(runtimeSource.contains("Runtime and "))
        XCTAssertFalse(runtimeSource.contains("case .running(let message"))
        XCTAssertTrue(runtimeSource.contains("case .failed(let errorMessage)"))
        XCTAssertTrue(runtimeSource.contains("OnboardingFlowMotion.contentAnimation"))
        XCTAssertFalse(runtimeSource.contains("transitioningTitle"))
        XCTAssertFalse(runtimeSource.contains(".id(title)"))
        XCTAssertTrue(contents.contains("OnboardingIntroRuntimeSurfaceModel"))
        XCTAssertTrue(contents.contains("OnboardingIntroPromptSurfaceView"))
        XCTAssertTrue(
            contents.contains(
                "policy: OnboardingPromptPhase.tutorial.transitionPolicy"
            )
        )
        XCTAssertTrue(contents.contains("OnboardingPostTitleTransition.blurRadius"))
        XCTAssertTrue(contents.contains("RelayLayerMotion.animateOut(oldView, style: style"))
        XCTAssertTrue(contents.contains("RelayLayerMotion.animateIn(view, style: style, delay: RelayMotion.replacementGap)"))
    }

    func testFreshInteractiveHandoffCanStartAtAgentChoice() {
        let step = OnboardingView.initialStep(
            simplified: false,
            resumeStep: nil,
            requiresAgentChoice: true,
            requiresParentPermissionGuidance: false,
            parentPermissionsReviewed: false,
            permissionStatus: { _ in .granted },
            servicesInstalled: true,
            agentSignedIn: true,
            fullFlowInitialStep: .agentChoice
        )

        XCTAssertEqual(step, .agentChoice)
    }

    func testPermissionSurfaceVisibilityHidesOnlyWhileMatchingSetupIsActive() {
        XCTAssertTrue(OnboardingView.initialSurfaceVisible(for: .microphone))
        XCTAssertFalse(OnboardingView.surfaceVisible(
            for: .microphone,
            activePermissionSetupKind: .microphone
        ))
        XCTAssertTrue(OnboardingView.surfaceVisible(
            for: .microphone,
            activePermissionSetupKind: nil
        ))
        XCTAssertTrue(OnboardingView.surfaceVisible(
            for: .agentChoice,
            activePermissionSetupKind: .microphone
        ))
    }

    func testHeroTextLayoutMatchesReferenceTopWithinRevealSurface() {
        assertHeroTextLayoutMatchesReferenceFrame(
            screen: CGRect(x: 0, y: 0, width: 1728, height: 1117)
        )
    }

    func testHeroTextLayoutKeepsReferenceTopWithinTallerRevealSurface() {
        assertHeroTextLayoutMatchesReferenceFrame(
            screen: CGRect(x: 0, y: 0, width: 1728, height: 1600)
        )
    }

    func testHeroTextLayoutCentersWithinShortClampedRevealSurface() {
        let screen = CGRect(x: 0, y: 0, width: 960, height: 420)

        assertHeroTextLayoutMatchesReferenceFrame(screen: screen)
        XCTAssertEqual(
            BoardRevealTransitionPlanner.plan(for: screen).expandedFrame.height,
            screen.height - BoardRevealTransitionPlanner.bottomScreenMargin
        )
    }

    func testIntroUsesSharedParticleRendererInsteadOfOnboardingHalftone() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingIntroController.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(contents.contains("ParticleFieldRenderer()"))
        XCTAssertTrue(contents.contains("renderer.transition(to: .tts)"))
        XCTAssertTrue(contents.contains("particleClipView.layer?.masksToBounds = true"))
        XCTAssertTrue(contents.contains("particleClipView.addSubview(particleHost)"))
        XCTAssertTrue(contents.contains("particleHost.frame = particleClipView.bounds"))
        XCTAssertFalse(contents.contains("layer?.transform = CATransform3DMakeTranslation"))
        XCTAssertTrue(contents.contains("paragraph.alignment = .center"))
        XCTAssertFalse(contents.contains("OnboardingHalftone"))
        XCTAssertFalse(contents.contains("drawHalftone"))
        XCTAssertFalse(contents.contains(".scaleEffect(showsHover"))
    }

    func testParticleOpacityRampsInAndOutWithMessagePlayback() {
        let firstCount = Double(Array(OnboardingIntroTimeline.phrases[0]).count)
        let travelStart = OnboardingIntroTimeline.initialBrandHold
            + (firstCount - 1) * OnboardingIntroTimeline.typingInterval
        let fadeStart = travelStart + OnboardingIntroTimeline.dotFieldTravel
            + OnboardingIntroTimeline.brandSettle

        let hidden = OnboardingIntroTimeline.frame(at: travelStart)
        let appearing = OnboardingIntroTimeline.frame(at: travelStart + OnboardingIntroTimeline.dotFieldTravel * 0.25)
        let visible = OnboardingIntroTimeline.frame(at: fadeStart)
        let disappearing = OnboardingIntroTimeline.frame(
            at: fadeStart + OnboardingPostTitleTransition.fadeOutDuration * 0.50
        )
        let gone = OnboardingIntroTimeline.frame(
            at: fadeStart + OnboardingPostTitleTransition.fadeOutDuration + 0.001
        )

        XCTAssertEqual(hidden.dotFieldOpacity, 0, accuracy: 0.001)
        XCTAssertGreaterThan(appearing.dotFieldOpacity, 0)
        XCTAssertLessThan(appearing.dotFieldOpacity, 0.5)
        XCTAssertEqual(visible.dotFieldOpacity, 1, accuracy: 0.001)
        XCTAssertGreaterThan(disappearing.dotFieldOpacity, 0)
        XCTAssertLessThan(disappearing.dotFieldOpacity, 1)
        XCTAssertEqual(gone.dotFieldOpacity, 0, accuracy: 0.001)
    }

    func testWorkspaceControlsShareVisibleHeightAndCompletionSlashDoesNotChangeCopyWidth() {
        XCTAssertEqual(
            OnboardingIntroWorkspacePromptView.controlHeight,
            52 * OnboardingPermissionTreatment.actionScale,
            accuracy: 0.001
        )
        XCTAssertEqual(
            OnboardingBlinkingTitle.renderedText("You’re all set /", at: 0),
            "You’re all set /"
        )
        XCTAssertEqual(
            OnboardingBlinkingTitle.renderedText(
                "You’re all set /",
                at: OnboardingIntroTimeline.cursorBlinkPeriod / 2 + 0.01
            ),
            "You’re all set /"
        )
    }

    private func assertHeroTextLayoutMatchesReferenceFrame(
        screen: CGRect,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let plan = BoardRevealTransitionPlanner.plan(for: screen)
        let rect = OnboardingIntroTextLayout.drawRect(
            in: plan.expandedFrame,
            reserveWidth: 640,
            visibleWidth: 420
        )

        XCTAssertEqual(rect.midX, plan.expandedFrame.midX, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(
            rect.minY,
            plan.expandedFrame.minY
                + OnboardingIntroTextLayout.referenceTextTop
                * (plan.expandedFrame.height / OnboardingIntroTextLayout.referenceWorkspaceHeight),
            accuracy: 0.001,
            file: file,
            line: line
        )
        XCTAssertNotEqual(rect.midY, screen.midY, accuracy: 0.001, file: file, line: line)
    }

    private func makeSessionControlsTutorialController(
        flagURLs: OnboardingFlagURLs,
        intro: CapturingIntroPresenter,
        prepareTutorialSpeech: @escaping () -> Bool = { true },
        stopTutorialSpeech: @escaping () -> Void = {},
        workspaceOpen: @escaping () -> Void = {},
        setupReadiness: @escaping () -> SetupReadinessSnapshot = { .ready },
        retryTutorialSpeechSetup: @escaping () -> Void = {}
    ) -> OnboardingController {
        OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            setWorkingDirectory: { _ in },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            refreshSetupReadiness: { $0(setupReadiness()) },
            setupReadiness: setupReadiness,
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            runtimeItemRecheckInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { true },
            prepareTutorialSpeech: prepareTutorialSpeech,
            stopTutorialSpeech: stopTutorialSpeech,
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: workspaceOpen,
            retryTutorialSpeechSetup: retryTutorialSpeechSetup
        )
    }

    private func beginSessionControlsTutorial(
        _ controller: OnboardingController,
        intro: CapturingIntroPresenter,
        provider: GeneralConfig.AgentProvider
    ) {
        controller.showIfNeeded()
        intro.continueThroughPermissions()
        switch provider {
        case .codex:
            intro.performCodexAction()
        case .claude:
            intro.performClaudeAction()
        }
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        intro.performWorkspaceAction()
        drainMainQueue()
    }

    private func completeSessionControlsTutorial(_ controller: OnboardingController) {
        drainMainQueue()
        controller.noteTutorialRecordingStarted()
        controller.noteTutorialSpeechDetected()
        controller.noteTutorialRecordingSent()
        controller.noteTutorialResponseReady("Hello, how are you?")
        controller.noteTutorialPlaybackRequested()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialPlaybackFinished()
        controller.noteTutorialPlaybackStarted()
        controller.noteTutorialCancelRequested()
        controller.noteTutorialWorkspaceToggled()
        drainMainQueue()
    }

    // MARK: - RR-513 in-app sign-in

    func testSignInRunsInTheEmbeddedTerminalAndContinuesWhenLoginExitsForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var authenticated = false
            var readinessChecks = 0
            var terminalLaunches: [GeneralConfig.AgentProvider] = []
            var externalWindows = 0
            var logins: [FakeProviderLogin] = []
            var dismissals = 0
            intro.onDismiss = { dismissals += 1 }
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: flagURLs,
                getWorkingDirectory: { "/Users/example/current" },
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in authenticated },
                refreshAgentReadiness: { _, completion in
                    readinessChecks += 1
                    DispatchQueue.main.async { completion(authenticated ? nil : "Not signed in.") }
                },
                makeProviderLogin: { provider in
                    let login = FakeProviderLogin(provider: provider)
                    logins.append(login)
                    return login
                },
                openAgentLoginInTerminal: {
                    terminalLaunches.append($0)
                    return true
                },
                onOpenExternalWindow: { externalWindows += 1 },
                runtimePollInterval: 0.01,
                authPollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.last?.retry, false, provider.rawValue)

            intro.performLoginAction()
            XCTAssertEqual(intro.loginTerminals, [provider], provider.rawValue)
            XCTAssertEqual(logins.map(\.provider), [provider])
            XCTAssertEqual(logins.first?.startCount, 1)
            XCTAssertEqual(dismissals, 0, "sign-in stays inside Relay Runner")
            XCTAssertEqual(externalWindows, 0)

            // A second click while the login runs starts nothing new.
            intro.performLoginAction()
            XCTAssertEqual(logins.count, 1)

            // The login exits 0; the recheck runs without any user action.
            let checksBeforeExit = readinessChecks
            authenticated = true
            try XCTUnwrap(logins.first).finish(.exited(0))
            waitForMainQueue(after: 0.05)

            XCTAssertGreaterThan(readinessChecks, checksBeforeExit, provider.rawValue)
            XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"], provider.rawValue)
            XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path), provider.rawValue)
            XCTAssertEqual(terminalLaunches, [], "Terminal.app must not open on the in-app path")
        }
    }

    func testFailedOrUnverifiedSignInShowsWhyAndOffersTryAgainForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            let detail = "Relay Runner only uses your \(provider.displayName) subscription."
            var logins: [FakeProviderLogin] = []
            var terminalLaunches = 0
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: flagURLs,
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in false },
                refreshAgentReadiness: { _, completion in
                    DispatchQueue.main.async { completion(detail) }
                },
                makeProviderLogin: { provider in
                    let login = FakeProviderLogin(provider: provider)
                    logins.append(login)
                    return login
                },
                openAgentLoginInTerminal: { _ in
                    terminalLaunches += 1
                    return true
                },
                runtimePollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)

            // Non-zero exit: the code and the readiness reason, with Try again.
            intro.performLoginAction()
            try XCTUnwrap(logins.last).finish(.exited(1))
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.last?.signedIn, false)
            XCTAssertEqual(intro.loginPrompts.last?.retry, true, provider.rawValue)
            XCTAssertEqual(intro.loginPrompts.last?.message,
                           "\(provider.displayName) sign-in exited with code 1. \(detail)")

            // Try again starts a fresh login; it exits 0 but the recheck fails.
            intro.performLoginAction()
            XCTAssertEqual(logins.count, 2)
            XCTAssertEqual(intro.loginTerminals, [provider, provider])
            try XCTUnwrap(logins.last).finish(.exited(0))
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.loginPrompts.last?.retry, true)
            XCTAssertEqual(intro.loginPrompts.last?.message, detail)
            XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.agentChoice.path))
            XCTAssertEqual(terminalLaunches, 0)
        }
    }

    func testCancellingSignInStopsTheLoginAndReturnsToTryAgain() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let intro = CapturingIntroPresenter()
            var logins: [FakeProviderLogin] = []
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: OnboardingFlagURLs.testURLs(in: directory),
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in false },
                makeProviderLogin: { provider in
                    let login = FakeProviderLogin(provider: provider)
                    logins.append(login)
                    return login
                },
                runtimePollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)
            intro.performLoginAction()
            let login = try XCTUnwrap(logins.last)

            intro.performLoginTerminalCancel()
            XCTAssertEqual(login.cancelCount, 1)
            login.finish(.cancelled)
            waitForMainQueue(after: 0.05)

            XCTAssertEqual(intro.loginPrompts.last?.provider, provider)
            XCTAssertEqual(intro.loginPrompts.last?.retry, true)
            XCTAssertEqual(
                intro.loginPrompts.last?.message,
                "\(provider.displayName) sign-in stopped: it was cancelled. Try again opens sign-in when you're ready."
            )

            // Cancelling after the login has already ended does nothing.
            intro.performLoginTerminalCancel()
            XCTAssertEqual(login.cancelCount, 1)
        }
    }

    func testRealEmbeddedLoginWithAFakeBinaryRechecksAndContinuesWhenItExits() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // Prints a sign-in URL, waits, records a credential and exits 0.
        let marker = directory.appendingPathComponent("signed-in")
        let fake = directory.appendingPathComponent("fake-login")
        try """
        #!/bin/bash
        echo 'Visit https://claude.ai/oauth/authorize?state=fake to sign in'
        sleep 0.3
        touch '\(marker.path)'
        exit 0
        """.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let intro = CapturingIntroPresenter()
        var login: ProviderLoginTerminal?
        var terminalLaunches = 0
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            getWorkingDirectory: { "/Users/example/current" },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in FileManager.default.fileExists(atPath: marker.path) },
            makeProviderLogin: { provider in
                let terminal = ProviderLoginTerminal(
                    provider: provider,
                    command: ProviderLoginCommand(executable: fake.path, arguments: [], banner: "fake")
                )
                login = terminal
                return terminal
            },
            openAgentLoginInTerminal: { _ in
                terminalLaunches += 1
                return true
            },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginAction()
        XCTAssertEqual(intro.loginTerminals, [.claude])
        XCTAssertEqual(login?.isRunning, true)

        let deadline = Date().addingTimeInterval(10)
        while intro.workspacePromptPaths.isEmpty, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        XCTAssertEqual(login?.signInURL, "https://claude.ai/oauth/authorize?state=fake")
        XCTAssertEqual(login?.isRunning, false)
        XCTAssertEqual(terminalLaunches, 0)
    }

    func testInAppSignInFailureMessages() {
        XCTAssertEqual(
            OnboardingController.inAppLoginFailureMessage(provider: .codex, outcome: .exited(0), detail: nil),
            "Codex sign-in finished, but Relay Runner could not confirm that you are signed in."
        )
        XCTAssertEqual(
            OnboardingController.inAppLoginFailureMessage(provider: .claude, outcome: .exited(nil), detail: nil),
            "Claude sign-in stopped before it finished."
        )
        XCTAssertEqual(
            OnboardingController.inAppLoginFailureMessage(provider: .claude, outcome: .exited(0), detail: "Gate says no."),
            "Gate says no."
        )
    }

    // MARK: - RR-619 sign-in completion against a stub claude

    // Every test here runs the embedded terminal and the real subscription
    // gate against StubClaudeSignIn; the user's own Claude is never used.

    func testStubClaudeSignInThatExitsBringsRelayRunnerBackAndMovesOn() throws {
        let stub = try StubClaudeSignIn(mode: .exits)
        defer { stub.tearDown() }
        let intro = CapturingIntroPresenter()
        var activations = 0
        let controller = makeStubSignInController(stub, intro: intro) { activations += 1 }

        try startStubSignIn(controller, intro: intro)
        XCTAssertEqual(intro.loginTerminals, [.claude])
        XCTAssertTrue(runMainLoop(until: { !intro.workspacePromptPaths.isEmpty }), "sign-in stalled")

        let saved = try XCTUnwrap(stub.credentialsSavedAt)
        XCTAssertLessThan(Date().timeIntervalSince(saved), 2.5, "the step moves on about 2 s after sign-in")
        XCTAssertEqual(activations, 1, "Relay Runner comes back from the browser")
        XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"])
        XCTAssertFalse(intro.loginPrompts.contains(where: \.retry))
        XCTAssertTrue(runMainLoop(until: { !stub.loginIsRunning }))
    }

    func testStubClaudeSignInThatKeepsRunningMovesOnAndStopsTheLogin() throws {
        // With its success line, and quietly: readiness is polled either way.
        for mode in [StubClaudeSignIn.Mode.lingers, .lingersQuietly] {
            OnboardingResumeState.clear()
            let stub = try StubClaudeSignIn(mode: mode)
            defer { stub.tearDown() }
            let intro = CapturingIntroPresenter()
            var activations = 0
            let controller = makeStubSignInController(stub, intro: intro) { activations += 1 }

            try startStubSignIn(controller, intro: intro)
            XCTAssertTrue(runMainLoop(until: { !intro.workspacePromptPaths.isEmpty }), "\(mode) stalled")

            let saved = try XCTUnwrap(stub.credentialsSavedAt)
            XCTAssertLessThan(Date().timeIntervalSince(saved), 2.5, mode.rawValue)
            XCTAssertTrue(stub.loginIsRunning, "the step moved on before the login exited")
            XCTAssertEqual(activations, 1, mode.rawValue)
            XCTAssertFalse(intro.loginPrompts.contains(where: \.retry), mode.rawValue)
            // After its grace period the lingering login is stopped.
            XCTAssertTrue(runMainLoop(until: { !stub.loginIsRunning }), mode.rawValue)
            XCTAssertEqual(intro.workspacePromptPaths.count, 1, mode.rawValue)
        }
    }

    func testStubClaudeSignInFailureOrCancelReturnsToThePromptWithTheReason() throws {
        let failing = try StubClaudeSignIn(mode: .fails)
        defer { failing.tearDown() }
        var intro = CapturingIntroPresenter()
        var activations = 0
        var controller = makeStubSignInController(failing, intro: intro) { activations += 1 }

        try startStubSignIn(controller, intro: intro)
        XCTAssertTrue(runMainLoop(until: { intro.loginPrompts.count == 2 }), "no result after the login failed")
        let notSignedIn = try XCTUnwrap(failing.lastGateMessage)
        XCTAssertEqual(intro.loginPrompts.last?.retry, true)
        XCTAssertEqual(intro.loginPrompts.last?.message, "Claude sign-in exited with code 1. \(notSignedIn)")
        XCTAssertEqual(activations, 1)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)

        OnboardingResumeState.clear()
        let waiting = try StubClaudeSignIn(mode: .waits)
        defer { waiting.tearDown() }
        intro = CapturingIntroPresenter()
        activations = 0
        controller = makeStubSignInController(waiting, intro: intro) { activations += 1 }

        try startStubSignIn(controller, intro: intro)
        XCTAssertTrue(runMainLoop(until: { waiting.loginIsRunning }))
        intro.performLoginTerminalCancel()
        XCTAssertTrue(runMainLoop(until: { intro.loginPrompts.count == 2 }), "no result after cancelling")
        XCTAssertEqual(intro.loginPrompts.last?.retry, true)
        let cancelled = try XCTUnwrap(intro.loginPrompts.last?.message)
        XCTAssertTrue(
            cancelled.hasPrefix("Claude sign-in stopped: it was cancelled. Try again opens sign-in when you're ready."),
            cancelled
        )
        XCTAssertFalse(waiting.loginIsRunning)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
    }

    func testStubClaudeSuccessThatCannotBeConfirmedShowsTryAgain() throws {
        // The login says it worked, but the gate finds no subscription
        // sign-in, and the command keeps running.
        let stub = try StubClaudeSignIn(mode: .lingersUnconfirmed)
        defer { stub.tearDown() }
        let intro = CapturingIntroPresenter()
        var activations = 0
        let controller = makeStubSignInController(stub, intro: intro) { activations += 1 }

        try startStubSignIn(controller, intro: intro)
        XCTAssertTrue(runMainLoop(until: { intro.loginPrompts.count == 2 }), "the step sat idle")
        XCTAssertEqual(intro.loginPrompts.last?.retry, true)
        XCTAssertEqual(intro.loginPrompts.last?.message, try XCTUnwrap(stub.lastGateMessage))
        XCTAssertEqual(activations, 1)
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty)
        XCTAssertTrue(runMainLoop(until: { !stub.loginIsRunning }), "the lingering login is stopped")
    }

    /// RR-620: signed in already, the step still shows, and runs no login
    /// until the person asks to sign in again.
    func testStubClaudeAlreadySignedInShowsTheSignedInStepUntilContinue() throws {
        let stub = try StubClaudeSignIn(mode: .exits, signedIn: true)
        defer { stub.tearDown() }
        let intro = CapturingIntroPresenter()
        let controller = makeStubSignInController(stub, intro: intro) {}

        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performClaudeAction()
        XCTAssertTrue(runMainLoop(until: { !intro.loginPrompts.isEmpty }), "signed-in start stalled")
        XCTAssertTrue(intro.workspacePromptPaths.isEmpty, "the signed-in step waits for Continue")
        intro.performLoginContinue()
        XCTAssertTrue(runMainLoop(until: { !intro.workspacePromptPaths.isEmpty }), "Continue moves on")
        XCTAssertEqual(intro.loginPrompts.map(\.signedIn), [true])
        XCTAssertEqual(intro.loginTerminals, [])
        XCTAssertTrue(stub.logins.isEmpty)
        XCTAssertNil(stub.loginPID, "no login command ran")
    }

    func testInAppLoginSuccessLineFinishesTheStepWhileTheLoginRuns() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let intro = CapturingIntroPresenter()
            var authenticated = false
            var activations = 0
            var logins: [FakeProviderLogin] = []
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: OnboardingFlagURLs.testURLs(in: directory),
                getWorkingDirectory: { "/Users/example/current" },
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in authenticated },
                refreshAgentReadiness: { _, completion in
                    DispatchQueue.main.async { completion(authenticated ? nil : "Not signed in.") }
                },
                makeProviderLogin: { provider in
                    let login = FakeProviderLogin(provider: provider)
                    logins.append(login)
                    return login
                },
                activateApp: { activations += 1 },
                runtimePollInterval: 0.01,
                lingeringLoginGrace: 0,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)
            intro.performLoginAction()
            let login = try XCTUnwrap(logins.last)
            login.reportSignInPage()

            authenticated = true
            login.reportSignedIn()
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"], provider.rawValue)
            XCTAssertEqual(activations, 1, provider.rawValue)
            XCTAssertEqual(login.cancelCount, 1, "the still-running login is stopped")

            // Its later exit changes nothing.
            login.finish(.cancelled)
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.workspacePromptPaths.count, 1, provider.rawValue)
            XCTAssertFalse(intro.loginPrompts.contains(where: \.retry), provider.rawValue)
        }
    }

    private func makeStubSignInController(
        _ stub: StubClaudeSignIn,
        intro: CapturingIntroPresenter,
        activate: @escaping () -> Void
    ) -> OnboardingController {
        OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: stub.home),
            getWorkingDirectory: { "/Users/example/current" },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in stub.isAuthenticated },
            refreshAgentReadiness: stub.refreshReadiness,
            makeProviderLogin: stub.makeLogin,
            openAgentLoginInTerminal: { _ in
                XCTFail("Terminal.app must not open")
                return false
            },
            activateApp: activate,
            runtimePollInterval: 0.01,
            lingeringLoginGrace: 0.3,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )
    }

    /// Chooses Claude, waits for the sign-in prompt and starts sign-in.
    private func startStubSignIn(_ controller: OnboardingController, intro: CapturingIntroPresenter) throws {
        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performClaudeAction()
        XCTAssertTrue(runMainLoop(until: { intro.loginPrompts.count == 1 }), "no sign-in prompt")
        XCTAssertEqual(intro.loginPrompts.first?.signedIn, false)
        intro.performLoginAction()
    }

    // MARK: - RR-514 hand-offs, Skip and the trimmed sign-in step

    func testSignInBrowserHandoffStepsAsideAndReturnsToTheSameStepForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let intro = CapturingIntroPresenter()
            var events: [String] = []
            intro.onDismiss = { events.append("dismiss") }
            var authenticated = false
            var logins: [FakeProviderLogin] = []
            let controller = OnboardingController(
                permissions: PermissionsManager(),
                flagURLs: OnboardingFlagURLs.testURLs(in: directory),
                getWorkingDirectory: { "/Users/example/current" },
                permissionStatus: { _ in .granted },
                makeIntroController: { intro },
                makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
                runtimeAlreadyInstalled: { _ in false },
                isAgentAuthenticated: { _ in authenticated },
                refreshAgentReadiness: { _, completion in
                    DispatchQueue.main.async { completion(nil) }
                },
                makeProviderLogin: { provider in
                    let login = FakeProviderLogin(provider: provider)
                    logins.append(login)
                    return login
                },
                onOpenExternalWindow: { events.append("external") },
                runtimePollInterval: 0.01,
                authPollInterval: 0.01,
                introAdvanceDelay: 0,
                reduceMotion: { true }
            )

            controller.showIfNeeded()

            intro.continueThroughPermissions()
            provider == .codex ? intro.performCodexAction() : intro.performClaudeAction()
            waitForMainQueue(after: 0.05)
            intro.performLoginAction()
            let login = try XCTUnwrap(logins.last)
            let promptsWhileSigningIn = intro.loginPrompts.count
            XCTAssertEqual(intro.loginTerminals, [provider])
            XCTAssertEqual(events, [], provider.rawValue)

            // The login command opens its page in the browser: onboarding and
            // the Workspace step aside first.
            login.reportSignInPage()
            XCTAssertEqual(events, ["dismiss", "external"], provider.rawValue)
            XCTAssertEqual(intro.loginTerminals, [provider])

            // Returning to Relay Runner shows the same sign-in terminal.
            postAppDeactivated()
            postAppActivated()
            drainMainQueue()
            XCTAssertEqual(intro.loginTerminals, [provider, provider], provider.rawValue)
            XCTAssertEqual(intro.loginPrompts.count, promptsWhileSigningIn)

            // "Open sign-in page" goes through the same hand-off, and a Dock
            // click (no activation change) also brings the step back.
            login.openSignInURL()
            XCTAssertEqual(events, ["dismiss", "external", "dismiss", "external"], provider.rawValue)
            XCTAssertEqual(login.openedSignInPages, 1)
            XCTAssertTrue(controller.resumeAgentLoginIfWaiting())
            XCTAssertEqual(intro.loginTerminals, [provider, provider, provider], provider.rawValue)

            // Away again, the login finishes: the readiness recheck passes and
            // setup continues without waiting for an activation.
            login.openSignInURL()
            authenticated = true
            login.finish(.exited(0))
            waitForMainQueue(after: 0.05)
            XCTAssertEqual(intro.workspacePromptPaths, ["/Users/example/current"], provider.rawValue)

            // That return was used up; later activations restore nothing.
            postAppDeactivated()
            postAppActivated()
            drainMainQueue()
            XCTAssertEqual(intro.loginTerminals.count, 3, provider.rawValue)
            XCTAssertFalse(controller.resumeAgentLoginIfWaiting(), provider.rawValue)
        }
    }

    func testSignInPageHandoffWithoutReturningStillShowsTheFailureWhenLoginEnds() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let intro = CapturingIntroPresenter()
        var logins: [FakeProviderLogin] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in false },
            isAgentAuthenticated: { _ in false },
            refreshAgentReadiness: { _, completion in
                DispatchQueue.main.async { completion(nil) }
            },
            makeProviderLogin: { provider in
                let login = FakeProviderLogin(provider: provider)
                logins.append(login)
                return login
            },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.showIfNeeded()

        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginAction()
        try XCTUnwrap(logins.last).reportSignInPage()
        try XCTUnwrap(logins.last).finish(.exited(1))
        waitForMainQueue(after: 0.05)

        XCTAssertEqual(intro.loginPrompts.last?.retry, true)
        XCTAssertEqual(intro.loginPrompts.last?.message, "Claude sign-in exited with code 1.")
        XCTAssertFalse(controller.resumeAgentLoginIfWaiting())
    }

    func testPermissionSystemSettingsHandoffStepsAsideUntilSetupEnds() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let intro = CapturingIntroPresenter()
        var statuses: [PermissionKind: PermissionStatus] = [.microphone: .granted, .inputMonitoring: .granted]
        var events: [String] = []
        intro.onDismiss = { events.append("dismiss") }
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            requestPermissionSetup: { kind, _, _ in events.append("request:\(kind.rawValue)") },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: { intro },
            onOpenExternalWindow: { events.append("external") },
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        // RR-620: the granted steps before it show too, each with Continue.
        intro.continueThroughPermissions()
        let granted: [PermissionKind] = [.microphone, .inputMonitoring]
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), granted + [.accessibility])
        XCTAssertEqual(intro.permissionPrompts.prefix(2).map(\.buttonTitle), ["Continue", "Continue"])

        intro.performPermissionAction()
        XCTAssertEqual(events, ["dismiss", "external", "request:accessibility"])

        // The setup companion owns this return, so activation alone (the
        // person clicking the drag guide) leaves System Settings in front.
        postAppDeactivated()
        postAppActivated()
        drainMainQueue()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), granted + [.accessibility])

        // Setup ends without a grant: the same step comes back.
        postEndedWithoutGrant(.accessibility)
        drainMainQueue()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), granted + [.accessibility, .accessibility])

        // A grant moves on to the next permission.
        intro.performPermissionAction()
        statuses[.accessibility] = .granted
        postGrant(.accessibility)
        drainMainQueue()
        XCTAssertEqual(
            intro.permissionPrompts.map(\.permission),
            granted + [.accessibility, .accessibility, .screenRecording]
        )
        XCTAssertEqual(events.filter { $0 == "external" }.count, 2)
    }

    func testSkipIsOfferedOnEveryPermissionAndTutorialStepAndNoOtherStep() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let intro = CapturingIntroPresenter()
        var statuses = Dictionary(
            uniqueKeysWithValues: PermissionKind.guidedSetupOrder.map { ($0, PermissionStatus.denied) }
        )
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            setWorkingDirectory: { _ in },
            permissionStatus: { statuses[$0] ?? .denied },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            isAgentAuthenticated: { _ in true },
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() }
        )

        controller.showIfNeeded()
        for permission in PermissionKind.guidedSetupOrder {
            intro.performPermissionAction()
            statuses[permission] = .granted
            postGrant(permission)
            drainMainQueue()
        }
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)
        intro.performLoginContinue()
        intro.performWorkspaceAction()
        drainMainQueue()
        completeSessionControlsTutorial(controller)

        let skippable = intro.events.filter { $0.hasPrefix("permission:") || $0.hasPrefix("tutorial:") }
        XCTAssertEqual(intro.skipOfferedEvents, skippable)
        XCTAssertEqual(skippable.filter { $0.hasPrefix("permission:") }.count,
                       PermissionKind.guidedSetupOrder.count)
        XCTAssertEqual(
            Set(skippable.filter { $0.hasPrefix("tutorial:") }),
            ["tutorial:intro", "tutorial:recording", "tutorial:recordingActive",
             "tutorial:playback", "tutorial:cancellation", "tutorial:workspace"]
        )
        for prefix in ["agentChoice:", "runtime:", "login:", "workspace"] {
            XCTAssertTrue(intro.events.contains { $0.hasPrefix(prefix) }, prefix)
        }
    }

    func testIntroSurfaceShowsTheCornerSkipOnlyOnPermissionAndTutorialSteps() throws {
        let root = OnboardingIntroRootView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let permission = OnboardingPermissionTreatment.presentation(
            permission: .accessibility,
            status: .denied,
            explanation: "",
            likelyRestricted: false
        )
        let tutorial = OnboardingTutorialPresentation(screen: .recording, reduceMotion: true, message: nil)

        root.showPermissionPrompt(permission, transitionFrom: "", action: {}, skipAction: {})
        XCTAssertTrue(root.showsSkipButton)
        root.showAgentChoicePrompt(selectedProvider: .codex, transitionFrom: "", codexAction: {}, claudeAction: {})
        XCTAssertFalse(root.showsSkipButton)
        root.showTutorial(tutorial, retryAction: {}, skipAction: {})
        XCTAssertTrue(root.showsSkipButton)
        root.showRuntimePrompt(
            OnboardingRuntimePromptPresentation(provider: .claude, status: .idle),
            transitionFrom: "",
            retryAction: {}
        )
        XCTAssertFalse(root.showsSkipButton)
        root.showTutorial(tutorial, retryAction: {}, skipAction: {})
        root.showAgentLoginPrompt(
            OnboardingAgentLoginPromptPresentation(provider: .codex, signedIn: false, message: nil),
            transitionFrom: "",
            continueAction: nil,
            signInAction: {}
        )
        XCTAssertFalse(root.showsSkipButton)
        root.showPermissionPrompt(permission, transitionFrom: "", action: {}, skipAction: {})
        root.showWorkspacePrompt(currentPath: "/tmp", transitionFrom: "", continueAction: {}, browseAction: {})
        XCTAssertFalse(root.showsSkipButton)
        root.showTutorial(tutorial, retryAction: {}, skipAction: {})
        root.showCinematic()
        XCTAssertFalse(root.showsSkipButton)

        // A text button: the label, then a trailing arrow icon.
        XCTAssertEqual(OnboardingSkipButton.title, "Skip")
        let source = try onboardingIntroSource()
        let start = try XCTUnwrap(source.range(of: "struct OnboardingSkipButton: View"))
        let body = String(source[start.upperBound...].prefix(2400))
        let label = try XCTUnwrap(body.range(of: "Text(Self.title)"))
        let arrow = try XCTUnwrap(body.range(of: "LucideImage(.arrowRight"))
        XCTAssertLessThan(label.lowerBound, arrow.lowerBound)
        XCTAssertTrue(body.contains(".buttonStyle(.graphicalPress)"))
        XCTAssertTrue(body.contains("alignment: .bottomTrailing"))
        // Hover shimmers with the skeleton loader's dots.
        XCTAssertTrue(body.contains("FluxDotsBackground("))
        XCTAssertTrue(body.contains(".onHover { isHovered = $0 }"))
    }

    func testSkippingPermissionsMovesPastThemAndSurvivesRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var cancellations: [PermissionSetupSource?] = []
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            cancelPermissionSetup: { cancellations.append($0) },
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            reduceMotion: { true }
        )

        controller.showIfNeeded()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        intro.performSkip()

        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])
        XCTAssertTrue(cancellations.contains(.onboarding))
        XCTAssertTrue(OnboardingResumeState.permissionsSkipped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))

        // Relaunch mid-flow: setup resumes after the permissions.
        let relaunchedIntro = CapturingIntroPresenter()
        let relaunched = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            permissionStatus: { _ in .denied },
            makeIntroController: { relaunchedIntro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            reduceMotion: { true }
        )
        relaunched.showIfNeeded()
        XCTAssertTrue(relaunchedIntro.permissionPrompts.isEmpty)
        XCTAssertEqual(relaunchedIntro.agentChoiceSelectedProviders, [.codex])
        withExtendedLifetime(controller) {}
    }

    func testSkippingTheTutorialFinishesOpensTheWorkspaceAndSurvivesRelaunchForBothProviders() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var workspaceOpens = 0
            var speechStops = 0
            let controller = makeSessionControlsTutorialController(
                flagURLs: flagURLs,
                intro: intro,
                stopTutorialSpeech: { speechStops += 1 },
                workspaceOpen: { workspaceOpens += 1 }
            )
            beginSessionControlsTutorial(controller, intro: intro, provider: provider)
            drainMainQueue()
            XCTAssertEqual(intro.tutorialPresentations.last?.screen, .recording, provider.rawValue)

            intro.performSkip()
            drainMainQueue()

            XCTAssertEqual(workspaceOpens, 1, provider.rawValue)
            XCTAssertGreaterThan(speechStops, 0)
            XCTAssertFalse(controller.isSessionControlsTutorialActive)
            XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
            XCTAssertNil(OnboardingResumeState.load())

            // A second Skip (a double click) does nothing more.
            intro.performSkip()
            drainMainQueue()
            XCTAssertEqual(workspaceOpens, 1)

            let relaunchedIntro = CapturingIntroPresenter()
            let relaunched = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: relaunchedIntro)
            relaunched.showIfNeeded()
            XCTAssertTrue(relaunchedIntro.events.isEmpty, provider.rawValue)
        }
    }

    // MARK: - RR-565 setup readiness gate

    func testSkippingTheTutorialWithAnItemMissingKeepsSetupOpenAtThatItem() throws {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            OnboardingResumeState.clear()
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            let intro = CapturingIntroPresenter()
            var workspaceOpens = 0
            var speechRetries = 0
            var speech: SetupItemState = .ready
            let readiness: () -> SetupReadinessSnapshot = {
                SetupReadinessSnapshot(entries: [
                    SetupReadinessSnapshot.Entry(id: .speechModel, title: "Speech recognition model",
                                                 resumeStep: .voiceSetup, state: speech),
                    SetupReadinessSnapshot.Entry(id: .providerSignIn, title: "Coding agent sign-in",
                                                 resumeStep: .agentLogin, state: .ready),
                ])
            }
            let controller = makeSessionControlsTutorialController(
                flagURLs: flagURLs,
                intro: intro,
                workspaceOpen: { workspaceOpens += 1 },
                setupReadiness: readiness,
                retryTutorialSpeechSetup: {
                    speechRetries += 1
                    speech = .ready
                }
            )
            beginSessionControlsTutorial(controller, intro: intro, provider: provider)
            drainMainQueue()
            XCTAssertEqual(intro.tutorialPresentations.last?.screen, .recording, provider.rawValue)

            // The speech model fails ("could not prepare speech"): Skip no
            // longer finishes; setup returns to the step that fixes it.
            speech = .failed("Speech recognition couldn't start.")
            intro.performSkip()
            drainMainQueue()
            waitForMainQueue(after: 0.05)

            XCTAssertEqual(workspaceOpens, 0, provider.rawValue)
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path), provider.rawValue)
            XCTAssertFalse(controller.isSessionControlsTutorialActive, provider.rawValue)
            XCTAssertEqual(intro.events.last, "runtime:\(provider.rawValue)", provider.rawValue)
            guard case .failed(let message) = intro.runtimePrompts.last?.status else {
                return XCTFail("runtime step should show the item's failure: \(String(describing: intro.runtimePrompts.last))")
            }
            XCTAssertTrue(message.contains("Speech recognition model"), message)
            XCTAssertEqual(intro.runtimeFinishLaterOffered.last, true, "a failed step offers Finish later")

            // Retry retries speech too; once it is ready setup finishes.
            intro.performRuntimeRetry()
            waitForMainQueue(after: 0.1)
            XCTAssertEqual(speechRetries, 1, provider.rawValue)
            // RR-620: the signed-in step shows again and waits for Continue.
            XCTAssertEqual(intro.loginPrompts.last?.signedIn, true, provider.rawValue)
            intro.performLoginContinue()
            drainMainQueue()
            XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path), provider.rawValue)
            XCTAssertEqual(workspaceOpens, 0, "setup finished from its runtime step, not the tutorial")
        }
    }

    func testRuntimeStepWaitsForAnItemStillInstalling() throws {
        OnboardingResumeState.clear()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        var speech: SetupItemState = .installing("Downloading 40%")
        let controller = makeSessionControlsTutorialController(
            flagURLs: flagURLs,
            intro: intro,
            setupReadiness: {
                SetupReadinessSnapshot(entries: [
                    SetupReadinessSnapshot.Entry(id: .speechModel, title: "Speech recognition model",
                                                 resumeStep: .voiceSetup, state: speech),
                ])
            }
        )
        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performClaudeAction()
        waitForMainQueue(after: 0.05)

        XCTAssertTrue(intro.loginPrompts.isEmpty, "the installer finishing is not enough")
        XCTAssertEqual(
            intro.runtimePrompts.last?.status,
            .running(message: "Speech recognition model: Downloading 40%", progress: nil)
        )
        XCTAssertEqual(intro.runtimeFinishLaterOffered.last, false)

        speech = .ready
        waitForMainQueue(after: 0.1)
        drainMainQueue()
        XCTAssertTrue(intro.runtimePrompts.contains { $0.status == .succeeded })
        XCTAssertEqual(intro.loginPrompts.last?.provider, .claude)
    }

    func testFinishLaterOnAFailedRuntimeStepLeavesSetupUnfinished() throws {
        OnboardingResumeState.clear()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let controller = makeSessionControlsTutorialController(
            flagURLs: flagURLs,
            intro: intro,
            setupReadiness: {
                SetupReadinessSnapshot(entries: [
                    SetupReadinessSnapshot.Entry(id: .git, title: "Git", resumeStep: .voiceSetup,
                                                 state: .missing(SetupReadinessItems.gitMissingDetail)),
                ])
            }
        )
        controller.showIfNeeded()
        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.05)

        // RR-571: the step names the item, what to do and the incident.
        guard case .failed(let message)? = intro.runtimePrompts.last?.status else {
            return XCTFail("A missing Git must fail the runtime step")
        }
        XCTAssertTrue(message.hasPrefix(
            "Git is still missing. \(SetupReadinessItems.gitMissingDetail) Reinstall Relay Runner, which brings its own Git, then try again. Incident inc-"
        ), message)
        XCTAssertTrue(intro.loginPrompts.isEmpty)
        var dismissed = 0
        intro.onDismiss = { dismissed += 1 }
        intro.performRuntimeFinishLater()

        XCTAssertEqual(dismissed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        XCTAssertTrue(OnboardingController.sharedOnboardingInProgress(flagURLs: flagURLs, usesProjectRegistryV2: false))

        // Finish setup reopens it at the same step.
        let reopened = CapturingIntroPresenter()
        let relaunched = makeSessionControlsTutorialController(flagURLs: flagURLs, intro: reopened, setupReadiness: {
            SetupReadinessSnapshot(entries: [
                SetupReadinessSnapshot.Entry(id: .git, title: "Git", resumeStep: .voiceSetup,
                                             state: .missing(nil)),
            ])
        })
        relaunched.resumeSetup()
        waitForMainQueue(after: 0.05)
        XCTAssertEqual(reopened.events.first, "runtime:codex")
    }

    func testResumeSetupOpensAnOnboardedInstallAtTheFirstUnfinishedItem() throws {
        OnboardingResumeState.clear()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        var signedIn = false
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getAgentProvider: { .claude },
            permissionStatus: { _ in .granted },
            makeIntroController: { intro },
            makeSetupInstaller: { FakeRuntimeInstaller(installStatus: .succeeded) },
            runtimeAlreadyInstalled: { _ in true },
            refreshSetupReadiness: { done in
                done(SetupReadinessSnapshot(entries: [
                    SetupReadinessSnapshot.Entry(id: .providerSignIn, title: "Coding agent sign-in",
                                                 resumeStep: .agentLogin, state: signedIn ? .ready : .missing(nil)),
                ]))
            },
            isAgentAuthenticated: { _ in signedIn },
            introAdvanceDelay: 0,
            reduceMotion: { true }
        )

        controller.resumeSetup(at: .agentLogin)
        waitForMainQueue(after: 0.05)
        XCTAssertEqual(intro.events.first, "login:claude:false")
        XCTAssertEqual(intro.continueWithoutSignInOffered.last, true, "Finish later, never Sign in later")
    }

    func testFinishSetupOnAnOnboardedMacSkipsSignInAndInstallsOnlyWhatIsMissing() throws {
        OnboardingResumeState.clear()
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        let controller = makeAlreadySetUpController(
            flagURLs: flagURLs, intro: intro, installer: installer, registryV2: false
        )

        controller.resumeSetup(at: .voiceSetup)
        waitForMainQueue(after: 0.1)

        XCTAssertEqual(installer.reinstalls, [false], "Finish setup installs only what is missing")
        XCTAssertTrue(intro.loginPrompts.isEmpty, "signed in already, Finish setup moves past sign-in")
    }

    func testSignInStepShowsOnlyItsSubtitleUntilAnAttemptFails() throws {
        for (provider, subtitle) in [
            (GeneralConfig.AgentProvider.claude, "Your browser opens; pick the account with your Pro or Max plan."),
            (.codex, "Your browser opens to sign in with your ChatGPT subscription."),
        ] {
            let first = OnboardingAgentLoginPromptPresentation(provider: provider, signedIn: false, message: "Gate detail.")
            XCTAssertEqual(OnboardingIntroAgentLoginPromptView.subtitle(for: first), subtitle)
            let failed = OnboardingAgentLoginPromptPresentation(
                provider: provider,
                signedIn: false,
                message: "Gate detail.",
                retry: true
            )
            XCTAssertEqual(OnboardingIntroAgentLoginPromptView.subtitle(for: failed), "Gate detail.")
            // Signed in: title, subtitle, actions, like every other step.
            let signedIn = OnboardingAgentLoginPromptPresentation(provider: provider, signedIn: true, message: nil)
            XCTAssertEqual(OnboardingIntroAgentLoginPromptView.subtitle(for: signedIn),
                           OnboardingIntroAgentLoginPromptView.signedInSubtitle)
            XCTAssertFalse(OnboardingIntroPromptCopy.agentLogin(signedIn).hasPrefix("Sign in"))
        }
        XCTAssertEqual(OnboardingIntroPromptCopy.agentLogin(
            OnboardingAgentLoginPromptPresentation(provider: .claude, signedIn: true, message: nil)
        ), "Signed in to Claude /")
        XCTAssertEqual(OnboardingFinishLaterButton.title, "Finish later")

        // Besides the title, the step's only copy is its subtitle, the
        // sign-in button and Finish later. RR-620: signed in, it shows
        // Continue and Sign in again.
        let source = try onboardingIntroSource()
        let start = try XCTUnwrap(source.range(of: "struct OnboardingIntroAgentLoginPromptView: View"))
        let end = try XCTUnwrap(source.range(of: "struct OnboardingIntroAgentLoginTerminalView", range: start.upperBound..<source.endIndex))
        let view = String(source[start.upperBound..<end.lowerBound])
        XCTAssertEqual(view.components(separatedBy: "Text(").count - 1, 1)
        XCTAssertEqual(view.components(separatedBy: "OnboardingIntroWhiteActionButton(").count - 1, 2)
        XCTAssertEqual(view.components(separatedBy: "OnboardingFinishLaterButton(").count - 1, 1)
        XCTAssertEqual(view.components(separatedBy: "Button(Self.signInAgainTitle").count - 1, 1)
        // Those four are the only buttons.
        XCTAssertEqual(view.components(separatedBy: "Button(").count - 1, 4)
        XCTAssertEqual(OnboardingIntroAgentLoginPromptView.signInAgainTitle, "Sign in again")
    }

    private func onboardingIntroSource() throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Onboarding/OnboardingIntroController.swift")
        return try String(contentsOf: source, encoding: .utf8)
    }
}

private func postAppDeactivated() {
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
}

private func postAppActivated() {
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
}

private func postEndedWithoutGrant(_ permission: PermissionKind) {
    NotificationCenter.default.post(
        name: .relayPermissionSetupEndedWithoutGrant,
        object: PermissionSetupLifecycleEvent(permission: permission, source: .onboarding)
    )
}

/// RR-618: what onboarding does on the first launch after Reset Relay Runner.
extension OnboardingIntroTests {
    private func makeFreshLaunchController(
        in directory: URL,
        intro: CapturingIntroPresenter
    ) -> OnboardingController {
        OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: OnboardingFlagURLs.testURLs(in: directory),
            usesProjectRegistryV2: true,
            permissionStatus: { _ in .denied },
            makeIntroController: { intro },
            reduceMotion: { false }
        )
    }

    private func makeFlagDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testFreshLaunchAfterResetStartsAtWelcomeNotFinishSetupOrSignIn() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        let intro = CapturingIntroPresenter()
        let controller = makeFreshLaunchController(in: directory, intro: intro)

        // Nothing marks setup as left unfinished, so there is no Finish setup.
        XCTAssertFalse(OnboardingController.sharedOnboardingInProgress(
            flagURLs: flagURLs,
            usesProjectRegistryV2: true
        ))
        controller.showIfNeeded()
        XCTAssertEqual(intro.presentCallCount, 1, "the welcome cinematic opens onboarding")
        intro.completeCinematic()

        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertTrue(intro.runtimePrompts.isEmpty)
        XCTAssertTrue(intro.loginPrompts.isEmpty)
    }

    /// The partial uninstall left onboarding progress in defaults: the
    /// sign-in step, Claude, and skipped permissions. Without the Application
    /// Support flags it is an earlier install's, so it starts at welcome.
    func testFreshLaunchIgnoresLeftoverResumeDefaults() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        OnboardingResumeState.save(step: .agentLogin, provider: .claude, parentPermissionsReviewed: true)
        OnboardingResumeState.markPermissionsSkipped()
        let intro = CapturingIntroPresenter()
        let controller = makeFreshLaunchController(in: directory, intro: intro)

        controller.showIfNeeded()
        XCTAssertEqual(intro.presentCallCount, 1)
        intro.completeCinematic()

        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertTrue(intro.loginPrompts.isEmpty)
        XCTAssertFalse(OnboardingResumeState.permissionsSkipped)
    }

    /// What the reset must remove: an onboarded flag that survives makes the
    /// launch skip welcome, leaving only Finish setup at the first unfinished item.
    func testSurvivingOnboardedFlagSkipsWelcome() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        let controller = makeFreshLaunchController(in: directory, intro: intro)

        controller.showIfNeeded()
        XCTAssertEqual(intro.presentCallCount, 0)
        XCTAssertTrue(intro.permissionPrompts.isEmpty)
    }

    // MARK: - RR-620: every step, every run

    /// A run's steps in order. `ready`, the workspace folder, is only in the
    /// flow from before the project registry.
    private func everyStep(registryV2: Bool) -> [OnboardingStepID] {
        [.welcome, .microphone, .inputMonitoring, .parentAccessibility, .parentScreenRecording,
         .trueWhisper, .camera, .agentChoice, .voiceSetup, .agentLogin]
            + (registryV2 ? [] : [.ready])
            + [.tutorialIntro, .tutorialRecording, .tutorialRecordingActive, .tutorialPlayback,
               .tutorialCancellation, .tutorialWorkspace]
    }

    /// The steps the presenter showed, in order, a step shown again in a row once.
    private func shownSteps(_ intro: CapturingIntroPresenter) -> [OnboardingStepID] {
        var steps: [OnboardingStepID] = []
        for event in intro.events {
            let parts = event.split(separator: ":").map(String.init)
            let step: OnboardingStepID?
            switch parts[0] {
            case "cinematic": step = .welcome
            case "permission": step = PermissionKind(rawValue: parts[1]).flatMap(OnboardingStepID.init(permission:))
            case "trueWhisper": step = .trueWhisper
            case "agentChoice": step = .agentChoice
            case "runtime": step = .voiceSetup
            case "login", "loginTerminal": step = .agentLogin
            case "workspace": step = .ready
            case "tutorial":
                step = OnboardingTutorialScreen(rawValue: parts[1]).map(OnboardingSessionControlsTutorial.resumeID(for:))
            default: step = nil
            }
            if let step, steps.last != step { steps.append(step) }
        }
        return steps
    }

    /// Everything is in place already: every permission granted, every setup
    /// item ready, the runtime installed and the provider signed in.
    private func makeAlreadySetUpController(
        flagURLs: OnboardingFlagURLs,
        intro: CapturingIntroPresenter,
        installer: FakeRuntimeInstaller,
        registryV2: Bool = true,
        openWorkspace: @escaping () -> Void = {}
    ) -> OnboardingController {
        OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flagURLs,
            getWorkingDirectory: { "/Users/example/current" },
            setWorkingDirectory: { _ in },
            usesProjectRegistryV2: registryV2,
            permissionStatus: { _ in .granted },
            trueWhisper: OnboardingTrueWhisper(isOn: { false }, use: {}, leaveOff: {}),
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            runtimeAlreadyInstalled: { _ in true },
            isAgentAuthenticated: { _ in true },
            activateApp: {},
            runtimePollInterval: 0.01,
            introAdvanceDelay: 0,
            pickWorkspaceDirectory: { prepare, completion in
                prepare { completion("/Users/example/dev") }
            },
            reduceMotion: { false },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() },
            openWorkspaceAfterCompletion: openWorkspace
        )
    }

    /// Presses through the rest of the run the way a person would: Continue
    /// on each permission, Not now on True Whisper, an agent, Continue on
    /// sign-in, the folder (before the registry only) and the tutorial.
    private func walkRemainingSteps(_ controller: OnboardingController, intro: CapturingIntroPresenter) {
        intro.continueThroughPermissions()
        intro.performTrueWhisperNotNow()
        intro.continueThroughPermissions()
        intro.performCodexAction()
        waitForMainQueue(after: 0.1)
        intro.performLoginContinue()
        intro.performWorkspaceAction()
        completeSessionControlsTutorial(controller)
    }

    func testFirstLaunchWithEverythingAlreadyDoneShowsEveryStepAndInstallsAgain() throws {
        for registryV2 in [true, false] {
            OnboardingResumeState.clear()
            let directory = try makeFlagDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
            // An agent was chosen and a session run by an earlier install.
            try Data().write(to: flagURLs.agentChoice)
            try Data().write(to: flagURLs.sessionRun)
            let intro = CapturingIntroPresenter()
            let installer = FakeRuntimeInstaller(installStatus: .succeeded)
            let controller = makeAlreadySetUpController(
                flagURLs: flagURLs, intro: intro, installer: installer, registryV2: registryV2
            )

            controller.showIfNeeded()
            intro.completeCinematic()
            walkRemainingSteps(controller, intro: intro)

            XCTAssertEqual(shownSteps(intro), everyStep(registryV2: registryV2), "registryV2=\(registryV2)")
            XCTAssertTrue(intro.permissionPrompts.allSatisfy { $0.buttonTitle == "Continue" },
                          "a granted permission shows its granted state")
            XCTAssertEqual(intro.loginPrompts.map(\.signedIn), [true])
            XCTAssertEqual(installer.reinstalls, [true], "the install runs again")
            XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        }
    }

    func testManualRedoWithEverythingAlreadyDoneShowsEveryStepEachTime() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        try Data().write(to: flagURLs.agentChoice)
        try Data().write(to: flagURLs.sessionRun)

        for redo in 1...2 {
            let intro = CapturingIntroPresenter()
            let installer = FakeRuntimeInstaller(installStatus: .succeeded)
            let controller = makeAlreadySetUpController(flagURLs: flagURLs, intro: intro, installer: installer)

            controller.showManualRedo()
            intro.completeCinematic()
            walkRemainingSteps(controller, intro: intro)

            XCTAssertEqual(shownSteps(intro), everyStep(registryV2: true), "redo \(redo)")
            XCTAssertEqual(installer.reinstalls, [true], "redo \(redo) installs again")
            XCTAssertFalse(FileManager.default.fileExists(atPath: flagURLs.manualRedo.path))
        }
    }

    func testResumedRunReturnsToItsStepAndShowsEveryStepAfterIt() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.agentChoice)
        let firstIntro = CapturingIntroPresenter()
        let first = makeAlreadySetUpController(
            flagURLs: flagURLs, intro: firstIntro, installer: FakeRuntimeInstaller(installStatus: .succeeded)
        )

        first.showIfNeeded()
        firstIntro.completeCinematic()
        firstIntro.performPermissionAction()
        // Relay Runner relaunches on the Input Monitoring step, as macOS asks.
        XCTAssertEqual(OnboardingResumeState.load()?.step, .inputMonitoring)

        let resumedIntro = CapturingIntroPresenter()
        let installer = FakeRuntimeInstaller(installStatus: .succeeded)
        let resumed = makeAlreadySetUpController(flagURLs: flagURLs, intro: resumedIntro, installer: installer)
        resumed.showIfNeeded()
        XCTAssertEqual(resumedIntro.presentCallCount, 0, "the welcome was shown before the relaunch")
        walkRemainingSteps(resumed, intro: resumedIntro)

        XCTAssertEqual(shownSteps(firstIntro), [.welcome, .microphone, .inputMonitoring])
        XCTAssertEqual(shownSteps(resumedIntro), Array(everyStep(registryV2: true).dropFirst(2)),
                       "the resumed run returns to its step and skips nothing after it")
        XCTAssertEqual(installer.reinstalls, [true])
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
        withExtendedLifetime(first) {}
    }

    func testRunResumedAtSignInShowsTheSignedInStepUntilContinue() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.started)
        OnboardingResumeState.save(step: .agentLogin, provider: .claude, parentPermissionsReviewed: true)
        let intro = CapturingIntroPresenter()
        let controller = makeAlreadySetUpController(
            flagURLs: flagURLs, intro: intro, installer: FakeRuntimeInstaller(installStatus: .succeeded)
        )

        controller.showIfNeeded()
        waitForMainQueue(after: 0.1)
        XCTAssertEqual(shownSteps(intro), [.agentLogin])
        XCTAssertEqual(intro.loginPrompts.last?.signedIn, true)

        intro.performLoginContinue()
        completeSessionControlsTutorial(controller)
        XCTAssertEqual(shownSteps(intro), [.agentLogin] + Array(everyStep(registryV2: true).suffix(6)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path))
    }

    func testSkipStillWorksWhenEverythingIsAlreadyDone() throws {
        let directory = try makeFlagDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let flagURLs = OnboardingFlagURLs.testURLs(in: directory)
        try Data().write(to: flagURLs.onboarded)
        try Data(OnboardingController.currentArchitectureVersion.utf8).write(to: flagURLs.architectureVersion)
        try Data().write(to: flagURLs.agentChoice)
        let intro = CapturingIntroPresenter()
        var workspaceOpens = 0
        let controller = makeAlreadySetUpController(
            flagURLs: flagURLs,
            intro: intro,
            installer: FakeRuntimeInstaller(installStatus: .succeeded),
            openWorkspace: { workspaceOpens += 1 }
        )

        controller.showManualRedo()
        intro.completeCinematic()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone])
        XCTAssertEqual(intro.skipOfferedEvents.last, "permission:microphone")
        intro.performSkip()
        XCTAssertEqual(intro.permissionPrompts.map(\.permission), [.microphone], "Skip passes every permission")
        // RR-661: True Whisper is a choice of its own, so it still shows.
        intro.performTrueWhisperNotNow()
        XCTAssertEqual(intro.permissionPrompts.last?.permission, .camera)
        intro.continueThroughPermissions()
        XCTAssertEqual(intro.agentChoiceSelectedProviders, [.codex])

        intro.performCodexAction()
        waitForMainQueue(after: 0.1)
        intro.performLoginContinue()
        drainMainQueue()
        XCTAssertEqual(intro.tutorialPresentations.first?.screen, .intro)
        intro.performSkip()
        drainMainQueue()

        XCTAssertTrue(FileManager.default.fileExists(atPath: flagURLs.onboarded.path), "Skip ends the tutorial")
        XCTAssertEqual(workspaceOpens, 1)
    }
}

private final class CapturingIntroPresenter: OnboardingIntroPresenting {
    private(set) var presentCallCount = 0
    private(set) var events: [String] = []
    private(set) var permissionPrompts: [OnboardingPermissionPromptPresentation] = []
    private(set) var agentChoiceSelectedProviders: [GeneralConfig.AgentProvider] = []
    private(set) var runtimePrompts: [OnboardingRuntimePromptPresentation] = []
    private(set) var loginPrompts: [OnboardingAgentLoginPromptPresentation] = []
    private(set) var loginTerminals: [GeneralConfig.AgentProvider] = []
    private var loginTerminalCancelAction: (() -> Void)?
    private(set) var continueWithoutSignInOffered: [Bool] = []
    private(set) var workspacePromptPaths: [String] = []
    private(set) var tutorialPresentations: [OnboardingTutorialPresentation] = []
    private var continueWithoutSignInAction: (() -> Void)?
    private var cinematicCompletion: (() -> Void)?
    private var permissionAction: (() -> Void)?
    private var codexAction: (() -> Void)?
    private var claudeAction: (() -> Void)?
    private var runtimeRetryAction: (() -> Void)?
    private var loginAction: (() -> Void)?
    private var loginContinueAction: (() -> Void)?
    private var workspaceContinueAction: (() -> Void)?
    private var workspaceAction: (() -> Void)?
    var onDismiss: (() -> Void)?
    /// Events whose step offered the corner Skip button (RR-514).
    private(set) var skipOfferedEvents: [String] = []
    private var skipAction: (() -> Void)?

    func present(completion: @escaping () -> Void) {
        presentCallCount += 1
        events.append("cinematic")
        cinematicCompletion = completion
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void) {
        events.append("permission:\(presentation.permission.rawValue)")
        permissionPrompts.append(presentation)
        permissionAction = action
        skipAction = nil
    }

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void,
                                 skipAction: (() -> Void)?) {
        presentPermissionPrompt(presentation, action: action)
        recordSkip(skipAction)
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void,
                         recordingActions: OnboardingTutorialRecordingActions?,
                         skipAction: (() -> Void)?) {
        presentTutorial(presentation, retryAction: retryAction)
        recordSkip(skipAction)
    }

    private func recordSkip(_ action: (() -> Void)?) {
        skipAction = action
        if action != nil, let event = events.last {
            skipOfferedEvents.append(event)
        }
    }

    func performSkip() {
        skipAction?()
    }

    func presentAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                                  codexAction: @escaping () -> Void,
                                  claudeAction: @escaping () -> Void) {
        events.append("agentChoice:\(selectedProvider.rawValue)")
        skipAction = nil
        agentChoiceSelectedProviders.append(selectedProvider)
        self.codexAction = codexAction
        self.claudeAction = claudeAction
    }

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void) {
        events.append("runtime:\(presentation.provider.rawValue)")
        runtimePrompts.append(presentation)
        runtimeRetryAction = retryAction
    }

    private(set) var runtimeFinishLaterOffered: [Bool] = []
    private var runtimeFinishLaterAction: (() -> Void)?

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void,
                              finishLaterAction: (() -> Void)?) {
        presentRuntimePrompt(presentation, retryAction: retryAction)
        runtimeFinishLaterOffered.append(finishLaterAction != nil)
        runtimeFinishLaterAction = finishLaterAction
    }

    func performRuntimeFinishLater() {
        runtimeFinishLaterAction?()
    }

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void) {
        events.append("login:\(presentation.provider.rawValue):\(presentation.signedIn)")
        loginPrompts.append(presentation)
        loginAction = signInAction
        loginContinueAction = continueAction
    }

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void,
                                 continueWithoutSignInAction: (() -> Void)?) {
        continueWithoutSignInOffered.append(continueWithoutSignInAction != nil)
        self.continueWithoutSignInAction = continueWithoutSignInAction
        presentAgentLoginPrompt(presentation, continueAction: continueAction, signInAction: signInAction)
    }

    func performContinueWithoutSignIn() {
        continueWithoutSignInAction?()
    }

    func presentAgentLoginTerminal(_ login: any ProviderLoginRunning,
                                   cancelAction: @escaping () -> Void) {
        events.append("loginTerminal:\(login.provider.rawValue)")
        loginTerminals.append(login.provider)
        loginTerminalCancelAction = cancelAction
    }

    func performLoginTerminalCancel() {
        loginTerminalCancelAction?()
    }

    func presentWorkspacePrompt(currentPath: String,
                                continueAction: @escaping () -> Void,
                                browseAction: @escaping () -> Void) {
        events.append("workspace")
        workspacePromptPaths.append(currentPath)
        workspaceContinueAction = continueAction
        workspaceAction = browseAction
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void) {
        events.append("tutorial:\(presentation.screen.rawValue)")
        tutorialPresentations.append(presentation)
        runtimeRetryAction = retryAction
        skipAction = nil
    }

    func dismiss(completion: @escaping () -> Void) {
        onDismiss?()
        completion()
    }

    private var windowCloseHandler: (() -> Void)?

    func setWindowCloseHandler(_ handler: @escaping () -> Void) {
        windowCloseHandler = handler
    }

    /// The detached window's red button.
    func performWindowClose() {
        windowCloseHandler?()
    }

    func completeCinematic() {
        cinematicCompletion?()
        cinematicCompletion = nil
    }

    func performPermissionAction() {
        permissionAction?()
    }

    /// RR-620: granted permission steps still show; this presses Continue on
    /// each one until a step that isn't a granted permission shows.
    func continueThroughPermissions() {
        var presses = 0
        while let last = events.last, last.hasPrefix("permission:"),
              permissionPrompts.last?.buttonTitle == "Continue", presses < 8 {
            performPermissionAction()
            presses += 1
        }
    }

    private var trueWhisperNotNowAction: (() -> Void)?

    func presentTrueWhisperPrompt(selected: OnboardingResumeState.TrueWhisperAnswer?,
                                  useAction: @escaping () -> Void,
                                  notNowAction: @escaping () -> Void) {
        events.append("trueWhisper:\(selected?.rawValue ?? "none")")
        skipAction = nil
        trueWhisperNotNowAction = notNowAction
    }

    func performTrueWhisperNotNow() {
        trueWhisperNotNowAction?()
    }

    func performCodexAction() {
        codexAction?()
    }

    func performClaudeAction() {
        claudeAction?()
    }

    func performRuntimeRetry() {
        runtimeRetryAction?()
    }

    func performLoginAction() {
        loginAction?()
    }

    /// RR-620: Continue on the signed-in step.
    func performLoginContinue() {
        loginContinueAction?()
    }

    func performWorkspaceContinueAction() {
        workspaceContinueAction?()
    }

    func performWorkspaceAction() {
        workspaceAction?()
    }

}

private final class DeferredDismissIntroPresenterFactory {
    weak var presenter: DeferredDismissIntroPresenter?

    private let eventSink: (String) -> Void

    init(eventSink: @escaping (String) -> Void) {
        self.eventSink = eventSink
    }

    func makePresenter() -> any OnboardingIntroPresenting {
        let presenter = DeferredDismissIntroPresenter(eventSink: eventSink)
        self.presenter = presenter
        return presenter
    }
}

private final class DeferredDismissIntroPresenter: OnboardingIntroPresenting {
    private let eventSink: (String) -> Void
    private var codexAction: (() -> Void)?
    private var workspaceContinueAction: (() -> Void)?
    private var workspaceAction: (() -> Void)?
    private var dismissCompletion: (() -> Void)?
    private var defersDismissal = false

    init(eventSink: @escaping (String) -> Void) {
        self.eventSink = eventSink
    }

    deinit {
        eventSink("deinit")
    }

    func present(completion: @escaping () -> Void) {
        completion()
    }

    private var permissionAction: (() -> Void)?
    private var permissionContinues = false

    func presentPermissionPrompt(_ presentation: OnboardingPermissionPromptPresentation,
                                 action: @escaping () -> Void) {
        permissionAction = action
        permissionContinues = presentation.buttonTitle == "Continue"
    }

    /// RR-620: presses Continue on each granted permission step.
    func continueThroughPermissions() {
        var presses = 0
        while permissionContinues, presses < 8 {
            permissionContinues = false
            permissionAction?()
            presses += 1
        }
    }

    func presentAgentChoicePrompt(selectedProvider: GeneralConfig.AgentProvider,
                                  codexAction: @escaping () -> Void,
                                  claudeAction: @escaping () -> Void) {
        self.codexAction = codexAction
    }

    func presentRuntimePrompt(_ presentation: OnboardingRuntimePromptPresentation,
                              retryAction: @escaping () -> Void) {}

    func presentAgentLoginPrompt(_ presentation: OnboardingAgentLoginPromptPresentation,
                                 continueAction: (() -> Void)?,
                                 signInAction: @escaping () -> Void) {
        // The person presses Continue on the signed-in step.
        continueAction?()
    }

    func presentAgentLoginTerminal(_ login: any ProviderLoginRunning,
                                   cancelAction: @escaping () -> Void) {}

    func presentWorkspacePrompt(currentPath: String,
                                continueAction: @escaping () -> Void,
                                browseAction: @escaping () -> Void) {
        workspaceContinueAction = continueAction
        workspaceAction = browseAction
    }

    func presentTutorial(_ presentation: OnboardingTutorialPresentation,
                         retryAction: @escaping () -> Void) {
        if presentation.screen == .workspace {
            defersDismissal = true
        }
    }

    func dismiss(completion: @escaping () -> Void) {
        eventSink("dismiss")
        guard defersDismissal else {
            completion()
            return
        }
        defersDismissal = false
        dismissCompletion = completion
    }

    func performCodexAction() {
        codexAction?()
    }

    func performWorkspaceAction() {
        workspaceAction?()
    }

    func performWorkspaceContinueAction() {
        workspaceContinueAction?()
    }

    func completeDismissal() {
        let completion = dismissCompletion
        dismissCompletion = nil
        completion?()
    }
}

/// Stands in for the embedded sign-in terminal; no login process runs.
private final class FakeProviderLogin: ProviderLoginRunning {
    let provider: GeneralConfig.AgentProvider
    let terminalView = NSView()
    var signInURL: String?
    private(set) var isCancelling = false
    private(set) var startCount = 0
    private(set) var cancelCount = 0
    private let startError: Error?
    private var onExit: ((ProviderLoginOutcome) -> Void)?
    var onStart: (() -> Void)?
    var onBrowserHandoff: ((_ open: (() -> Void)?) -> Void)?
    var onSignInReported: (() -> Void)?
    private(set) var openedSignInPages = 0

    init(provider: GeneralConfig.AgentProvider, startError: Error? = nil) {
        self.provider = provider
        self.startError = startError
    }

    var isRunning: Bool { onExit != nil }

    func start(onExit: @escaping (ProviderLoginOutcome) -> Void) throws {
        startCount += 1
        if let startError { throw startError }
        self.onExit = onExit
        onStart?()
    }

    func cancel() {
        cancelCount += 1
        isCancelling = true
    }

    func finish(_ outcome: ProviderLoginOutcome) {
        let exit = onExit
        onExit = nil
        exit?(outcome)
    }

    /// The login command printed its success line and is still running.
    func reportSignedIn() {
        let report = onSignInReported
        onSignInReported = nil
        report?()
    }

    /// The login command printed its page and opened the browser itself.
    func reportSignInPage(_ url: String = "https://example.com/sign-in") {
        let isFirstPage = signInURL == nil
        signInURL = url
        if isFirstPage { onBrowserHandoff?(nil) }
    }

    func openSignInURL() {
        let open: () -> Void = { [weak self] in self?.openedSignInPages += 1 }
        guard let onBrowserHandoff else {
            open()
            return
        }
        onBrowserHandoff(open)
    }

    func copySignInURL() {}
}

private final class FakeRuntimeInstaller: OnboardingRuntimeInstalling {
    private(set) var installProviders: [GeneralConfig.AgentProvider?] = []
    /// RR-620: whether each install was asked to run everything again.
    private(set) var reinstalls: [Bool] = []
    private let installStatus: RelaySetupInstaller.Status
    var status: RelaySetupInstaller.Status

    init(status: RelaySetupInstaller.Status = .idle,
         installStatus: RelaySetupInstaller.Status = .idle) {
        self.status = status
        self.installStatus = installStatus
    }

    func install(for provider: GeneralConfig.AgentProvider?, reinstall: Bool) {
        installProviders.append(provider)
        reinstalls.append(reinstall)
        status = installStatus
    }
}

private func postGrant(_ permission: PermissionKind) {
    NotificationCenter.default.post(
        name: .relayPermissionSetupGrantReady,
        object: permission.rawValue
    )
}

/// Runs the main run loop until `condition` holds; false on timeout.
private func runMainLoop(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    return true
}

/// RR-619: a stub `claude` in a throwaway HOME, so no real account takes
/// part. `auth login --claudeai` prints its sign-in page and the paste
/// prompt like the real command, waits as a browser sign-in would, then
/// behaves as `mode` says. `auth status --json` reports whether it saved
/// credentials, and the real `relay-rs claude-subscription` gate reads it.
private final class StubClaudeSignIn {
    enum Mode: String {
        /// Saves credentials, prints its success line and exits 0.
        case exits
        /// Saves credentials and prints its success line, then keeps running.
        case lingers
        /// Saves credentials and keeps running without printing anything.
        case lingersQuietly = "lingers-quietly"
        /// Prints its success line but saves nothing, then keeps running.
        case lingersUnconfirmed = "lingers-unconfirmed"
        /// Fails the way a refused or abandoned sign-in does: exit 1.
        case fails
        /// Waits for the browser until it is stopped.
        case waits
    }

    let home: URL
    let claude: URL
    private let state: URL
    private let monitor: ClaudeSubscriptionMonitor
    private(set) var logins: [ProviderLoginTerminal] = []

    init(mode: Mode, signedIn: Bool = false) throws {
        guard let relayRS = BuiltRelayRS.path else { throw XCTSkip(BuiltRelayRS.notBuilt) }
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("rr619-\(UUID().uuidString)", isDirectory: true)
        state = home.appendingPathComponent(".stub-claude", isDirectory: true)
        claude = home.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try mode.rawValue.write(to: state.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
        if signedIn {
            FileManager.default.createFile(atPath: state.appendingPathComponent("credentials").path, contents: nil)
        }
        try """
        #!/bin/bash
        state="$HOME/.stub-claude"
        if [ "$1 $2" = "auth status" ]; then
          if [ -f "$state/credentials" ]; then
            echo '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "Max"}'
          else
            echo '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}'
          fi
          exit 0
        fi
        [ "$1 $2 $3" = "auth login --claudeai" ] || exit 64
        echo $$ > "$state/login.pid"
        echo 'Opening browser to sign in...'
        echo "If the browser didn't open, visit:"
        echo 'https://claude.ai/oauth/authorize?code=true&state=stub'
        printf 'Paste code here if prompted > '
        sleep 0.3
        case "$(cat "$state/mode")" in
          exits) touch "$state/credentials"; echo 'Login successful.'; exit 0 ;;
          lingers) touch "$state/credentials"; echo 'Login successful.'; exec sleep 600 ;;
          lingers-quietly) touch "$state/credentials"; exec sleep 600 ;;
          lingers-unconfirmed) echo 'Login successful.'; exec sleep 600 ;;
          fails) echo "Couldn't log in: Request failed with status code 400" >&2; exit 1 ;;
          waits) exec sleep 600 ;;
        esac
        """.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let claudePath = claude.path
        let homePath = home.path
        monitor = ClaudeSubscriptionMonitor(check: { _ in
            ProcessManager.checkClaudeSubscription(
                agentBinary: claudePath,
                workingDirectory: homePath,
                shellPrelude: "",
                relayRS: relayRS,
                environment: ["HOME": homePath, "PATH": "/usr/bin:/bin"]
            )
        })
    }

    var hasCredentials: Bool {
        FileManager.default.fileExists(atPath: state.appendingPathComponent("credentials").path)
    }

    var credentialsSavedAt: Date? {
        try? FileManager.default.attributesOfItem(
            atPath: state.appendingPathComponent("credentials").path
        )[.modificationDate] as? Date
    }

    /// The `auth login` process, once it has started.
    var loginPID: pid_t? {
        (try? String(contentsOf: state.appendingPathComponent("login.pid"), encoding: .utf8))
            .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    var loginIsRunning: Bool {
        guard let pid = loginPID else { return false }
        return Darwin.kill(pid, 0) == 0
    }

    var isAuthenticated: Bool { monitor.latest?.isVerified == true }

    /// Why the gate last found Claude not ready.
    var lastGateMessage: String? { monitor.latest?.message }

    func refreshReadiness(_ provider: GeneralConfig.AgentProvider, completion: @escaping (String?) -> Void) {
        monitor.refresh(workingDirectory: home.path) { completion($0.message) }
    }

    func makeLogin(_ provider: GeneralConfig.AgentProvider) -> any ProviderLoginRunning {
        let login = ProviderLoginTerminal(
            provider: provider,
            command: ProviderLoginCommand(
                executable: "/usr/bin/env",
                arguments: ["HOME=\(home.path)", claude.path, "auth", "login", "--claudeai"],
                banner: "stub",
                successLine: ProviderLoginCommand.claude(binary: claude.path).successLine
            ),
            killGracePeriod: 0.5,
            openURL: { _ in }
        )
        logins.append(login)
        return login
    }

    func tearDown() {
        if let pid = loginPID { Darwin.kill(pid, SIGKILL) }
        try? FileManager.default.removeItem(at: home)
    }
}

private func drainMainQueue(file: StaticString = #filePath, line: UInt = #line) {
    let expectation = XCTestExpectation(description: "Drain main queue")
    DispatchQueue.main.async {
        expectation.fulfill()
    }
    XCTWaiter().wait(for: [expectation], timeout: 1)
}

private func waitForMainQueue(after delay: TimeInterval,
                              file: StaticString = #filePath,
                              line: UInt = #line) {
    let expectation = XCTestExpectation(description: "Wait for main queue")
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        expectation.fulfill()
    }
    let result = XCTWaiter().wait(for: [expectation], timeout: delay + 1)
    XCTAssertEqual(result, .completed, file: file, line: line)
}

extension OnboardingFlagURLs {
    static func testURLs(in directory: URL) -> OnboardingFlagURLs {
        OnboardingFlagURLs(
            onboarded: directory.appendingPathComponent(".onboarded"),
            architectureVersion: directory.appendingPathComponent(".onboarding-architecture-version"),
            started: directory.appendingPathComponent(".onboarding-started"),
            sessionRun: directory.appendingPathComponent(".session-run"),
            agentChoice: directory.appendingPathComponent(".agent-choice-v1"),
            manualRedo: directory.appendingPathComponent(".onboarding-manual-redo")
        )
    }
}
