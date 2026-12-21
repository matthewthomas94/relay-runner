import XCTest
@testable import relay_runner

/// RR-565: the setup readiness model, its gate decisions and the greeting gate.
final class SetupReadinessTests: XCTestCase {
    private func entry(
        _ id: SetupItemID,
        _ state: SetupItemState,
        step: OnboardingStepID = .voiceSetup,
        title: String? = nil
    ) -> SetupReadinessSnapshot.Entry {
        SetupReadinessSnapshot.Entry(id: id, title: title ?? id.rawValue, resumeStep: step, state: state)
    }

    // MARK: - Start Session gate

    func testStartSessionStartsOnlyWhenEveryItemIsReady() {
        let ready = SetupReadinessSnapshot(entries: [
            entry(.git, .ready), entry(.providerSignIn, .ready, step: .agentLogin),
        ])
        XCTAssertEqual(SetupGate.sessionStart(ready, rechecked: false), .start)
        XCTAssertEqual(SetupGate.sessionStart(ready, rechecked: true), .start)
    }

    func testStartSessionRechecksBeforeOpeningSetup() {
        let unchecked = SetupReadinessSnapshot(entries: [entry(.git, .unknown)])
        XCTAssertEqual(SetupGate.sessionStart(unchecked, rechecked: false), .recheck)

        let missing = SetupReadinessSnapshot(entries: [
            entry(.git, .ready),
            entry(.speechModel, .failed("Speech failed.")),
            entry(.providerSignIn, .missing(nil), step: .agentLogin),
        ])
        XCTAssertEqual(SetupGate.sessionStart(missing, rechecked: false), .recheck,
                       "a stale result is probed again before setup opens")
        XCTAssertEqual(SetupGate.sessionStart(missing, rechecked: true), .openSetup(.speechModel, .voiceSetup),
                       "setup opens at the first unfinished item, and the bridge never starts")
    }

    func testStartSessionOpensSetupAtSignInWhenOnlySignInIsMissing() {
        let snapshot = SetupReadinessSnapshot(entries: [
            entry(.git, .ready),
            entry(.providerSignIn, .missing("Sign in."), step: .agentLogin),
        ])
        XCTAssertEqual(SetupGate.sessionStart(snapshot, rechecked: true), .openSetup(.providerSignIn, .agentLogin))
    }

    // MARK: - Finish guard

    func testOnboardingFinishesOnlyWithEveryItemReady() {
        XCTAssertEqual(SetupGate.onboardingFinish(.ready), .finish)
        XCTAssertEqual(SetupGate.onboardingFinish(SetupReadinessSnapshot(entries: [entry(.git, .ready)])), .finish)
        for state: SetupItemState in [.unknown, .missing(nil), .installing("Downloading"), .failed("No.")] {
            let snapshot = SetupReadinessSnapshot(entries: [
                entry(.git, .ready),
                entry(.orchestrator, state),
                entry(.providerSignIn, .missing(nil), step: .agentLogin),
            ])
            XCTAssertEqual(SetupGate.onboardingFinish(snapshot), .resume(.orchestrator, .voiceSetup), "\(state)")
        }
    }

    func testRuntimeStepWaitsForInstallsAndFailsOnMissingItems() {
        XCTAssertEqual(SetupGate.runtimeStep(SetupReadinessSnapshot(entries: [
            entry(.git, .ready),
            entry(.providerSignIn, .missing(nil), step: .agentLogin),
        ])), .advance, "sign-in belongs to the next step")

        XCTAssertEqual(SetupGate.runtimeStep(SetupReadinessSnapshot(entries: [
            entry(.speechModel, .installing("Downloading 40%"), title: "Speech recognition model"),
        ])), .waiting("Speech recognition model: Downloading 40%"))

        XCTAssertEqual(SetupGate.runtimeStep(SetupReadinessSnapshot(entries: [
            entry(.speechModel, .installing("Downloading"), title: "Speech recognition model"),
            entry(.git, .missing(SetupReadinessItems.gitMissingDetail), title: "Git"),
        ])), .failed("Git is still missing. \(SetupReadinessItems.gitMissingDetail)"),
            "a missing item fails the step even while another downloads")

        XCTAssertEqual(SetupGate.runtimeStep(SetupReadinessSnapshot(entries: [
            entry(.orchestrator, .failed("It stopped."), title: "Relay background service"),
        ])), .failed("Relay background service couldn't be set up. It stopped."))
    }

    func testFinishSetupLabelShowsUntilEverythingIsReady() {
        XCTAssertNil(SetupGate.finishSetupLabel(for: .ready))
        XCTAssertNil(SetupGate.finishSetupLabel(for: SetupReadinessSnapshot(entries: [entry(.git, .unknown)])),
                     "nothing is claimed before the first probe answers")
        XCTAssertEqual(
            SetupGate.finishSetupLabel(for: SetupReadinessSnapshot(entries: [entry(.git, .ready), entry(.voiceModel, .missing(nil))])),
            "Finish setup"
        )
    }

    // MARK: - Resume step

    func testSetupResumesAtTheFirstUnfinishedItemNeverLater() {
        let signInMissing = SetupReadinessSnapshot(entries: [
            entry(.git, .ready), entry(.providerSignIn, .missing(nil), step: .agentLogin),
        ])
        XCTAssertEqual(OnboardingController.setupResumeStep(saved: .tutorialRecording, readiness: signInMissing), .agentLogin)
        XCTAssertEqual(OnboardingController.setupResumeStep(saved: .ready, readiness: signInMissing), .agentLogin)
        XCTAssertEqual(OnboardingController.setupResumeStep(saved: .voiceSetup, readiness: signInMissing), .voiceSetup,
                       "an earlier saved step is kept")
        XCTAssertEqual(OnboardingController.setupResumeStep(saved: .agentChoice, readiness: signInMissing), .agentChoice)
        XCTAssertEqual(
            OnboardingController.setupResumeStep(saved: .tutorialIntro, readiness: SetupReadinessSnapshot(entries: [
                entry(.git, .unknown),
            ])),
            .tutorialIntro,
            "an unchecked item never moves the resume step"
        )
        XCTAssertEqual(OnboardingController.setupResumeStep(saved: .tutorialIntro, readiness: .ready), .tutorialIntro)
    }

    // MARK: - Model

    func testModelProbesOffTheCallerAndListsItemsInOrder() {
        var queued: [() -> Void] = []
        let model = SetupReadinessModel(runProbes: { queued.append($0) }, deliver: { $0() })
        var gitState: SetupItemState = .missing(nil)
        model.register(SetupItem(id: .orchestrator, title: "Service", order: 60, resumeStep: .voiceSetup,
                                 makeProbe: { { .ready } }))
        model.register(SetupItem(id: .git, title: "Git", order: 10, resumeStep: .voiceSetup,
                                 makeProbe: { let state = gitState; return { state } }))

        XCTAssertEqual(model.snapshot.entries.map(\.id), [.git, .orchestrator])
        XCTAssertTrue(model.snapshot.hasUnknown)

        var answers: [SetupReadinessSnapshot] = []
        model.refresh { answers.append($0) }
        XCTAssertTrue(answers.isEmpty, "probes run on the probe queue, not inline")
        XCTAssertEqual(queued.count, 1)
        queued.removeFirst()()
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers.last?.state(of: .git), .missing(nil))
        XCTAssertEqual(answers.last?.state(of: .orchestrator), .ready)
        XCTAssertFalse(model.snapshot.isReady)

        gitState = .ready
        model.refresh { answers.append($0) }
        model.refresh { answers.append($0) }
        // The first of two overlapping refreshes is superseded; both callers
        // get the newest result.
        queued.removeFirst()()
        XCTAssertEqual(answers.count, 1)
        queued.removeFirst()()
        XCTAssertEqual(answers.count, 3)
        XCTAssertTrue(answers[1].isReady && answers[2].isReady)
        XCTAssertTrue(model.snapshot.isReady)
    }

    func testRegisteringAnItemWithTheSameIDReplacesIt() {
        let model = SetupReadinessModel(runProbes: { $0() }, deliver: { $0() })
        model.register(SetupReadinessItems.orchestrator())
        model.register(SetupItem(id: .orchestrator, title: "Replacement", order: 5, resumeStep: .agentLogin,
                                 makeProbe: { { .ready } }))
        XCTAssertEqual(model.snapshot.entries.map(\.title), ["Replacement"])
        model.refresh()
        XCTAssertTrue(model.snapshot.isReady)
    }

    func testLiveStateRefinesTheProbe() {
        let model = SetupReadinessModel(runProbes: { $0() }, deliver: { $0() })
        var live: SetupRuntimeReadiness = .notStarted
        var item = SetupItem(id: .speechModel, title: "Speech", order: 30, resumeStep: .voiceSetup,
                             makeProbe: { { .missing(nil) } })
        item.current = { SetupReadinessItems.speechState(probed: $0, readiness: live) }
        model.register(item)
        model.refresh()
        XCTAssertEqual(model.snapshot.state(of: .speechModel), .missing(nil))
        live = .preparing("Downloading")
        XCTAssertEqual(model.snapshot.state(of: .speechModel), .installing("Downloading"))
        live = .ready
        XCTAssertEqual(model.snapshot.state(of: .speechModel), .ready)
    }

    func testSpeechOnDiskIsReadyWhileItLoadsButAFailureBlocks() {
        XCTAssertEqual(SetupReadinessItems.speechState(probed: .ready, readiness: .preparing("Loading")), .ready,
                       "a normal launch never waits on a model it already has")
        XCTAssertEqual(SetupReadinessItems.speechState(probed: .missing(nil), readiness: .preparing("Downloading")),
                       .installing("Downloading"))
        XCTAssertEqual(SetupReadinessItems.speechState(probed: .ready, readiness: .failed("Could not load.")),
                       .failed("Could not load."))
        XCTAssertEqual(SetupReadinessItems.speechState(probed: .missing(nil), readiness: .ready), .ready)
        XCTAssertEqual(SetupReadinessItems.speechState(probed: .unknown, readiness: .notStarted), .unknown)
    }

    // MARK: - Git probe

    func testGitProbeTreatsApplesStubsAsMissingOnABaseMac() throws {
        let stubs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stubs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stubs) }
        let stub = stubs.appendingPathComponent("git")
        try """
        #!/bin/sh
        echo "xcode-select: note: No developer tools were found, requesting install." >&2
        exit 1
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        // A stub-tool PATH: the stub git answers like Apple's and exits 1.
        XCTAssertEqual(
            SetupReadinessItems.gitState(searchPath: stubs.path, extraDirectories: []),
            .missing(SetupReadinessItems.gitMissingDetail)
        )

        // /usr/bin/git is never run; without a developer folder it is the stub.
        var ran: [String] = []
        let noTools = SetupReadinessItems.gitState(
            searchPath: "/usr/bin:/bin",
            extraDirectories: [],
            isExecutable: { $0 == "/usr/bin/git" },
            run: { tool, _ in
                ran.append(tool)
                return tool == "/usr/bin/xcode-select" ? (2, "") : (0, "git version 2.0")
            }
        )
        XCTAssertEqual(noTools, .missing(SetupReadinessItems.gitMissingDetail))
        XCTAssertEqual(ran, ["/usr/bin/xcode-select"])
    }

    func testGitProbeFindsTheCommandLineToolsOrAnotherGit() {
        let withTools = SetupReadinessItems.gitState(
            searchPath: "/usr/bin",
            extraDirectories: [],
            isExecutable: { ["/usr/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git"].contains($0) },
            run: { tool, _ in tool == "/usr/bin/xcode-select" ? (0, "/Library/Developer/CommandLineTools\n") : nil }
        )
        XCTAssertEqual(withTools, .ready)

        let homebrew = SetupReadinessItems.gitState(
            searchPath: "/usr/bin:/bin",
            isExecutable: { $0 == "/opt/homebrew/bin/git" },
            run: { tool, args in
                tool == "/opt/homebrew/bin/git" && args == ["--version"] ? (0, "git version 2.47.0\n") : nil
            }
        )
        XCTAssertEqual(homebrew, .ready)
    }

    // MARK: - Greeting gate

    func testGreetingWaitsForTheProviderOnEveryEmbeddedLaunch() {
        func waits(_ route: AppState.StartupGreetingRoute, starts: Bool = true, embedded: Bool = true) -> Bool {
            StartupGreetingGate.waitsForProvider(route: route, startsVoiceBridge: starts, embedded: embedded)
        }
        XCTAssertTrue(waits(.bridge))
        XCTAssertTrue(waits(.joinedBridge))
        XCTAssertTrue(waits(.afterRemoteDevice))
        XCTAssertFalse(waits(.none))
        XCTAssertFalse(waits(.bridge, starts: false), "a recovery that keeps its bridge has no greeting to hold")
        XCTAssertFalse(waits(.bridge, embedded: false), "a Terminal session's bridge is started by the provider")
    }

    func testNoGreetingUntilTheProviderPassesItsGate() {
        var gate = StartupGreetingGate()
        gate.hold(contextID: "puck", key: "key-puck", waitsForRemoteDevice: false)
        XCTAssertTrue(gate.remoteDeviceSettled().isEmpty, "a phone report alone does not greet")
        XCTAssertEqual(gate.providerReady(contextID: "other"), nil)
        XCTAssertEqual(gate.providerReady(contextID: "puck"), "key-puck")
        XCTAssertEqual(gate.providerReady(contextID: "puck"), nil, "it greets once")
    }

    func testAProviderThatStopsAtItsGateNeverGreets() {
        var gate = StartupGreetingGate()
        gate.hold(contextID: "puck", key: "key-puck", waitsForRemoteDevice: false)
        gate.drop(contextID: "puck")
        XCTAssertEqual(gate.providerReady(contextID: "puck"), nil)
        XCTAssertTrue(gate.pending.isEmpty)
    }

    func testRemoteModeGreetingWaitsForBothThePhoneAndTheProvider() {
        var gate = StartupGreetingGate()
        gate.hold(contextID: "puck", key: "key-puck", waitsForRemoteDevice: true)
        gate.hold(contextID: "sky", key: "key-sky", waitsForRemoteDevice: true)
        XCTAssertNil(gate.providerReady(contextID: "puck"), "RR-563: the phone has not reattached yet")
        let released = gate.remoteDeviceSettled()
        XCTAssertEqual(released.map(\.contextID), ["puck"])
        XCTAssertEqual(released.map(\.key), ["key-puck"])
        XCTAssertEqual(gate.providerReady(contextID: "sky"), "key-sky")
        XCTAssertTrue(gate.pending.isEmpty)
    }

    /// Just after a restart the background service gets longer to answer
    /// before setup counts it as missing.
    func testBackgroundServiceGetsLongerJustAfterTheMacStarts() {
        XCTAssertEqual(RelaySetupInstaller.orchestratorGrace(uptime: 40), RelaySetupInstaller.orchestratorBootGrace)
        XCTAssertEqual(RelaySetupInstaller.orchestratorGrace(uptime: 4 * 60 * 60), RelaySetupInstaller.orchestratorRestartGrace)
        XCTAssertGreaterThan(RelaySetupInstaller.orchestratorBootGrace, RelaySetupInstaller.orchestratorRestartGrace)
    }
}
