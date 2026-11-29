import XCTest
@testable import relay_runner

final class BridgeRecoveryTests: XCTestCase {

    func testWatchdogKeepsActiveDaemonWhenConsumerHeartbeatStales() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: true,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120
            ),
            .keepDaemon
        )
    }

    func testWatchdogRecoversMenuStartedDaemonAfterItWasSeen() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120
            ),
            .recoverDaemon
        )
    }

    /// RR-447: during provider resume the bridge answers slowly and its
    /// consumer heartbeat goes stale; a live bridge process is not relaunched.
    func testWatchdogKeepsLiveBridgeProcessThroughSlowHeartbeatDuringResume() {
        func action(processAlive: Bool, unreachableFor: TimeInterval) -> AppState.BridgeWatchdogAction {
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                bridgeProcessAlive: processAlive,
                bridgeUnreachableFor: unreachableFor
            )
        }

        XCTAssertEqual(action(processAlive: true, unreachableFor: 0), .keepDaemon)
        XCTAssertEqual(action(processAlive: true, unreachableFor: 59), .keepDaemon)
        XCTAssertEqual(
            action(processAlive: true, unreachableFor: AppState.liveBridgeUnreachableGrace),
            .recoverDaemon,
            "an unreachable bridge is still recovered after the bounded grace"
        )
        XCTAssertEqual(action(processAlive: false, unreachableFor: 0), .recoverDaemon)
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: true,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 600,
                bridgeProcessAlive: true
            ),
            .keepDaemon,
            "a context-backed session keeps its live bridge too"
        )
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 10,
                bridgeProcessAlive: true
            ),
            .waitForLaunch,
            "the launch grace is unchanged"
        )
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 120,
                bridgeProcessAlive: true
            ),
            .markDead,
            "a stray bridge process never adopts a session"
        )
    }

    func testRecordingStartWaitsForLiveBridgeProcessInsteadOfRelaunching() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: true,
                pendingDeliveryState: .none,
                bridgeProcessAlive: true
            ),
            .waitForBridgeRecovery
        )
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: false,
                pendingDeliveryState: .none,
                bridgeProcessAlive: true
            ),
            .promptForSession
        )
    }

    func testBridgeRecoveryStaysSilentOnceTheSessionBridgeWasSeen() {
        XCTAssertTrue(AppState.bridgeRecoverySuppressesGreeting(
            sessionSuppressesGreeting: false, sessionBridgeSeen: true
        ))
        XCTAssertTrue(AppState.bridgeRecoverySuppressesGreeting(
            sessionSuppressesGreeting: true, sessionBridgeSeen: false
        ))
        XCTAssertFalse(AppState.bridgeRecoverySuppressesGreeting(
            sessionSuppressesGreeting: false, sessionBridgeSeen: false
        ), "a bridge that never came up still greets once it does")
    }

    /// RR-563: a phone in Remote mode hears the greeting of the bridge a
    /// session starts; with the mode off the bridge greets as before.
    func testStartupGreetingWaitsForAPhoneInRemoteModeOnlyWhenTheLaunchStartsTheBridge() {
        func route(suppresses: Bool = false, starts: Bool = true, joins: Bool = false, remote: Bool)
            -> AppState.StartupGreetingRoute {
            AppState.startupGreetingRoute(suppressesStartupGreeting: suppresses, startsVoiceBridge: starts,
                                          joinsVoiceBridge: joins, phoneInRemoteMode: remote)
        }
        XCTAssertEqual(route(remote: false), .bridge, "remote mode off: the bridge greets on the Mac as before")
        XCTAssertEqual(route(remote: true), .afterRemoteDevice)
        XCTAssertEqual(route(joins: true, remote: false), .joinedBridge)
        XCTAssertEqual(route(joins: true, remote: true), .joinedBridge,
                       "a running bridge already routes the join greeting to the attached phone")
        XCTAssertEqual(route(starts: false, remote: true), .bridge, "a launch that keeps its bridge is unchanged")
        XCTAssertEqual(route(suppresses: true, remote: false), .none)
        XCTAssertEqual(route(suppresses: true, remote: true), .none)
        XCTAssertEqual(route(suppresses: true, joins: true, remote: true), .none)
    }

    func testVoicePausedPresentationNamesTheMessageAndItsSkipAction() {
        let presentation = AppState.voicePausedPresentation(commandSeq: 60)

        XCTAssertEqual(presentation.title, "Voice paused")
        XCTAssertTrue(presentation.body.contains("Message 60"))
        XCTAssertTrue(presentation.body.contains("Skip uncertain message"))
        XCTAssertTrue(presentation.body.contains("check its outcome before repeating it"))
    }

    func testWatchdogWaitsDuringInitialMenuLaunchGrace() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 10
            ),
            .waitForLaunch
        )
    }

    func testWatchdogMarksExternalDaemonDeadWithoutRecovery() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .markDead
        )
    }

    func testWatchdogKeepsObservedExternalDaemonWhenConsumerHeartbeatStales() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: true,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .keepDaemon
        )
    }

    func testWatchdogKeepsContextBackedDaemonWhenCodexTaskCompletes() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: true,
                consumerAlive: false,
                hasSessionContext: true,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .keepDaemon
        )
    }

    func testWatchdogRecoversContextBackedBridgeAfterForegroundTurnCompletes() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: true,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .recoverDaemon
        )
    }

    func testWatchdogDoesNotRecoverStaleContextBeforeBridgeWasObserved() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: true,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .markDead
        )
    }

    func testWatchdogWaitsForConsumerWhenLiveDaemonHasTimedOutPendingVoiceCommand() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: true,
                consumerAlive: false,
                hasSessionContext: true,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0,
                pendingDeliveryTimedOut: true
            ),
            .waitForConsumer
        )
    }

    func testWatchdogSurfacesQueuedCommandWhenConsumerIsHealthy() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: true,
                consumerAlive: true,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                pendingDeliveryState: .waiting
            ),
            .voiceCommandQueued
        )
    }

    func testVoiceCommandQueuedPresentationUsesPassiveReplacementCopy() {
        let presentation = AppState.voiceCommandQueuedPresentation

        XCTAssertEqual(presentation.statusText, "Command queued")
        XCTAssertEqual(presentation.title, "Command queued")
        XCTAssertTrue(presentation.body.contains("Speak again to replace"))
        XCTAssertFalse(presentation.body.contains("listener"))
        XCTAssertFalse(presentation.body.contains("new session"))
    }

    func testRecordingStartAllowsQueuedVoiceCommandWhenConsumerIsHealthy() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: true,
                consumerAlive: true,
                hasSessionContext: true,
                pendingDeliveryState: .waiting
            ),
            .allowRecording
        )
    }

    func testRecordingStartBlocksWhenVoiceCommandDeliveryTimedOut() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: true,
                consumerAlive: true,
                hasSessionContext: true,
                pendingDeliveryState: .timedOut
            ),
            .waitForPendingCommand
        )
    }

    func testRecordingStartRecoversMissingContextBackedBridge() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: true,
                pendingDeliveryState: .none
            ),
            .recoverBridge
        )
    }

    func testRecordingStartPromptsWithoutSessionContext() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: false,
                consumerAlive: false,
                hasSessionContext: false,
                pendingDeliveryState: .none
            ),
            .promptForSession
        )
    }

    func testRecordingStartIgnoresClaimedOrStaleVoiceCommandState() {
        for state in [
            ProcessManager.PendingVoiceCommandDeliveryState.claimed,
            ProcessManager.PendingVoiceCommandDeliveryState.stale,
        ] {
            XCTAssertEqual(
                AppState.recordingStartBridgeAction(
                    bridgeRecoveryInFlight: false,
                    daemonAlive: true,
                    consumerAlive: true,
                    hasSessionContext: true,
                    pendingDeliveryState: state
                ),
                .allowRecording
            )
        }
    }

    func testRecordingStartBlocksWhenDaemonHasNoLiveConsumer() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: true,
                consumerAlive: false,
                hasSessionContext: true,
                pendingDeliveryState: .none
            ),
            .waitForConsumer
        )

        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: true,
                consumerAlive: false,
                hasSessionContext: true,
                pendingDeliveryState: .waiting
            ),
            .waitForConsumer
        )
    }

    func testRecordingStartAllowsHealthyBridge() {
        XCTAssertEqual(
            AppState.recordingStartBridgeAction(
                bridgeRecoveryInFlight: false,
                daemonAlive: true,
                consumerAlive: true,
                hasSessionContext: true,
                pendingDeliveryState: .none
            ),
            .allowRecording
        )
    }

    func testWatchdogRecoversTimedOutPendingVoiceCommandWhenDaemonIsMissing() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                pendingDeliveryTimedOut: true
            ),
            .recoverDaemon
        )
    }

    func testWatchdogSuppressesRecoveryDuringSparkleRelaunch() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0,
                recoverySuppressed: true
            ),
            .markDead
        )
    }

    func testWatchdogReapsDaemonWhenSessionStopWasRequested() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: true,
                consumerAlive: true,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                stopRequested: true
            ),
            .reapOrphan
        )

        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: false,
                consumerAlive: false,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                stopRequested: true
            ),
            .markDead
        )
    }

    func testWatchdogStillReapsPreexistingOrphanDaemon() {
        XCTAssertEqual(
            AppState.bridgeWatchdogAction(
                menuSessionActive: false,
                daemonAlive: true,
                consumerAlive: false,
                wasAlive: false,
                sessionBridgeSeen: false,
                elapsedSinceSessionStart: 0
            ),
            .reapOrphan
        )
    }

    func testRecoveryContextReadsBridgeMetadata() throws {
        let root = try makeFixture()
        let cwdFile = root.appendingPathComponent("voice_bridge.cwd")
        let providerFile = root.appendingPathComponent("voice_bridge.provider")
        try Data("/Users/example/dev repo\n".utf8).write(to: cwdFile)
        try Data("Claude\n".utf8).write(to: providerFile)

        let context = try XCTUnwrap(ProcessManager.bridgeRecoveryContext(
            cwdFile: cwdFile,
            providerFile: providerFile
        ))

        XCTAssertEqual(context.workingDirectory, "/Users/example/dev repo")
        XCTAssertEqual(context.provider, "claude")
    }

    func testRecoveryContextAllowsManualBridgeWithoutProviderMetadata() throws {
        let root = try makeFixture()
        let cwdFile = root.appendingPathComponent("voice_bridge.cwd")
        try Data("/Users/example/manual\n".utf8).write(to: cwdFile)

        let context = try XCTUnwrap(ProcessManager.bridgeRecoveryContext(
            cwdFile: cwdFile,
            providerFile: root.appendingPathComponent("voice_bridge.provider")
        ))

        XCTAssertEqual(context.workingDirectory, "/Users/example/manual")
        XCTAssertNil(context.provider)
    }

    func testRecoveryScriptPreservesWorkspaceAndProviderForCodexAndClaude() {
        for provider in ["codex", "claude"] {
            let script = ProcessManager.bridgeRecoveryScript(
                relayBridge: "/Applications/Relay Runner.app/Contents/SharedSupport/scripts/relay-bridge",
                context: .init(workingDirectory: "/Users/example/dev repo", provider: provider)
            )

            XCTAssertTrue(script.contains("RELAY_CWD='/Users/example/dev repo'"))
            XCTAssertTrue(script.contains("RELAY_PROVIDER='\(provider)'"))
            XCTAssertTrue(script.contains("export RELAY_RUNNER_PROVIDER=\"$3\""))
            XCTAssertTrue(script.contains("VOICE_BRIDGE_LOG_REASON=watchdog-recovery"))
            XCTAssertTrue(script.contains("\"$2\" --relay >> \"$4\""))
            XCTAssertTrue(script.contains("launchctl bridge process exited status=$status"))
            XCTAssertTrue(script.contains("launchctl produced socket provider=${RELAY_PROVIDER:-none}"))
            XCTAssertTrue(script.contains("launchctl print follows"))
            XCTAssertTrue(script.contains("direct bridge process exited status=$status"))
            XCTAssertTrue(script.contains("direct fallback produced socket provider=${RELAY_PROVIDER:-none}"))
            XCTAssertTrue(script.contains("mv \"$SPOOL\"/voice_cmd_ready \"$REPLAY_DIR/voice_cmd_ready\""))
            XCTAssertTrue(script.contains("restore_replayed_command"))
            XCTAssertTrue(script.contains("app watchdog replayed pending voice command after bridge recovery"))
            XCTAssertTrue(script.contains("[ -f /tmp/voice_bridge_stop_requested ] && exit 1"))
            XCTAssertTrue(script.contains("SPOOL=\"${RELAY_SESSION_SPOOL_DIR:-/tmp}\""))
            XCTAssertTrue(script.contains("RELAY_SESSION_SPOOL_DIR=''"))
            XCTAssertTrue(script.contains("\"$SPOOL\"/voice_cmd_ready.meta"))
            XCTAssertTrue(script.contains("\"$SPOOL\"/voice_command_state.json"))
            XCTAssertTrue(script.contains("\"$SPOOL\"/voice_cmd_claimed.json"))
            XCTAssertTrue(script.contains("nohup /bin/bash -lc"))
        }
    }

    func testGeneralRecoveryLaunchesForwardScopeInCleanDaemonEnvironment() throws {
        for provider in ["codex", "claude"] {
            let root = try makeFixture()
            let files = root.appendingPathComponent("General files")
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            let bridge = root.appendingPathComponent("test-bridge")
            try Data("""
            #!/bin/bash
            printf '%s\\n' "$RELAY_SESSION_SCOPE" "$RELAY_GENERAL_FILES_ROOT" "$RELAY_PRESERVE_CONTEXT_AUTHORIZATION" "$RELAY_RUNNER_PROVIDER" > "$HANDOFF_FILE"
            """.utf8).write(to: bridge)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bridge.path)
            let script = ProcessManager.bridgeRecoveryScript(relayBridge: bridge.path, context: .init(
                workingDirectory: files.path, provider: provider, sessionScope: "general",
                generalFilesRoot: files.path, preservesContextAuthorization: true))
            XCTAssertTrue(script.contains("[ \"$RELAY_PRESERVE_CONTEXT_AUTHORIZATION\" = \"1\" ] || rm -f /tmp/voice_command_authorizations.json"))
            let lines = script.components(separatedBy: "\n")
            let launches = [try XCTUnwrap(lines.first { $0.contains("launchctl submit") }),
                            try XCTUnwrap(lines.first { $0.contains("nohup /bin/bash -lc") })]
            for (index, launch) in launches.enumerated() {
                let handoff = root.appendingPathComponent("handoff-\(index)")
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                // Execute only the generated child launch command. The watchdog's real
                // process cleanup, replay, and shared /tmp runtime paths are never run.
                process.arguments = ["-c", """
                launchctl() { while [ "$1" != -- ]; do shift; done; shift; /usr/bin/env -u RELAY_SESSION_SCOPE -u RELAY_GENERAL_FILES_ROOT -u RELAY_PRESERVE_CONTEXT_AUTHORIZATION "$@"; }
                nohup() { /usr/bin/env -u RELAY_SESSION_SCOPE -u RELAY_GENERAL_FILES_ROOT -u RELAY_PRESERVE_CONTEXT_AUTHORIZATION "$@"; }
                \(launch)
                wait
                """]
                process.environment = ProcessInfo.processInfo.environment.merging([
                    "RELAY_CWD": files.path, "RELAY_BRIDGE": bridge.path, "RELAY_PROVIDER": provider,
                    "RELAY_PROVIDER_SESSION_ID": "transport", "RELAY_RECOVERY_GENERATION": "generation",
                    "RELAY_CONTINUITY_RECOVERY_PENDING": "0", "RELAY_SESSION_SCOPE": "general",
                    "RELAY_GENERAL_FILES_ROOT": files.path, "RELAY_PRESERVE_CONTEXT_AUTHORIZATION": "1",
                    "VOICE_BRIDGE_LOG": root.appendingPathComponent("voice.log").path, "HANDOFF_FILE": handoff.path,
                ], uniquingKeysWith: { _, supplied in supplied })
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
                XCTAssertEqual(try String(contentsOf: handoff, encoding: .utf8).components(separatedBy: "\n"),
                               ["general", files.path, "1", provider, ""])
            }
        }
    }

    func testRecoveryScriptAllowsColdBridgeStartupBeforeFallingBack() {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(workingDirectory: "/Users/example/dev", provider: "codex")
        )

        XCTAssertEqual(script.components(separatedBy: "seq 1 60").count - 1, 2)
    }

    func testRecoveryScriptHandlesManualBridgeWithoutProvider() {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(workingDirectory: "/Users/example/manual", provider: nil)
        )

        XCTAssertTrue(script.contains("RELAY_PROVIDER=''"))
        XCTAssertTrue(script.contains("unset RELAY_RUNNER_PROVIDER"))
        XCTAssertTrue(script.contains("provider=${3:-none}"))
    }

    func testRecoveryScriptPreservesProviderSessionIDForBothLaunchPaths() throws {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(
                workingDirectory: "/Users/example/dev",
                provider: "codex",
                recoveryGeneration: "12345678-1234-4abc-8def-1234567890ab"
            )
        )
        let lines = script.split(separator: "\n").map(String.init)
        let launchctl = try XCTUnwrap(lines.first { $0.contains("launchctl submit") })
        let direct = try XCTUnwrap(lines.first { $0.contains("nohup /bin/bash -lc") })

        for launch in [launchctl, direct] {
            XCTAssertTrue(launch.contains("export RELAY_PROVIDER_SESSION_ID=\"$5\""))
            XCTAssertTrue(launch.contains("\"$VOICE_BRIDGE_LOG\" \"$RELAY_PROVIDER_SESSION_ID\""))
            XCTAssertTrue(launch.contains("export RELAY_RECOVERY_GENERATION=\"$6\""))
            XCTAssertTrue(launch.contains(
                "\"$RELAY_PROVIDER_SESSION_ID\" \"$RELAY_RECOVERY_GENERATION\""
            ))
        }
        XCTAssertTrue(script.contains(
            "RELAY_RECOVERY_GENERATION='12345678-1234-4abc-8def-1234567890ab'"
        ))
    }

    func testContinuityRecoveryDefersPendingCommandUntilStableHandoff() {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(
                workingDirectory: "/Users/example/dev",
                provider: "codex",
                recoveryGeneration: "generation-7",
                continuityRecoveryPending: true
            )
        )

        XCTAssertTrue(script.contains("RELAY_CONTINUITY_RECOVERY_PENDING='1'"))
        XCTAssertTrue(script.contains(
            "[ \"$RELAY_CONTINUITY_RECOVERY_PENDING\" = \"1\" ] && return 0"
        ))
        XCTAssertTrue(script.contains("export RELAY_CONTINUITY_RECOVERY_PENDING=1"))
        XCTAssertTrue(script.contains(
            "[ \"$RELAY_CONTINUITY_RECOVERY_PENDING\" = \"1\" ] || rm -f \"$SPOOL\"/voice_command_state.json /tmp/voice_command_state.json"
        ))
    }

    func testRecoveryScriptPreservesTutorialGreetingSuppression() {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(workingDirectory: "/Users/example/tutorial", provider: "codex"),
            suppressStartupGreeting: true
        )

        XCTAssertTrue(script.contains("\"$2\" --relay --suppress-startup-greeting"))
        XCTAssertFalse(
            ProcessManager.bridgeRecoveryScript(
                relayBridge: "/usr/local/bin/relay-bridge",
                context: .init(workingDirectory: "/Users/example/normal", provider: "codex")
            ).contains("--suppress-startup-greeting")
        )
    }

    func testPendingVoiceCommandTimesOutAfterDocumentedDeliveryTimeout() throws {
        let root = try makeFixture()
        let command = root.appendingPathComponent("voice_cmd_ready")
        let meta = root.appendingPathComponent("voice_cmd_ready.meta")
        let state = root.appendingPathComponent("voice_command_state.json")
        let claimed = root.appendingPathComponent("voice_cmd_claimed.json")
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let metadata: [String: Any] = [
            "relay_command_seq": 7,
            "relay_command_id": "cmd-7",
            "action": "create_ticket",
        ]

        try Data("dispatch RR-7".utf8).write(to: command)
        try setModified(command, to: now.addingTimeInterval(-(ProcessManager.pendingVoiceCommandTimeout + 1)))
        try writeJSON(metadata, to: meta)
        try writeJSON(metadata, to: state)

        XCTAssertEqual(
            ProcessManager.pendingVoiceCommandDeliveryState(
                commandURL: command,
                metaURL: meta,
                stateURL: state,
                claimedURL: claimed,
                now: now
            ),
            .timedOut
        )

        try setModified(command, to: now.addingTimeInterval(-(ProcessManager.pendingVoiceCommandTimeout - 1)))

        XCTAssertEqual(
            ProcessManager.pendingVoiceCommandDeliveryState(
                commandURL: command,
                metaURL: meta,
                stateURL: state,
                claimedURL: claimed,
                now: now
            ),
            .waiting
        )
    }

    func testPendingVoiceCommandSuppressesStaleReplayWhenSuperseded() throws {
        let root = try makeFixture()
        let command = root.appendingPathComponent("voice_cmd_ready")
        let meta = root.appendingPathComponent("voice_cmd_ready.meta")
        let state = root.appendingPathComponent("voice_command_state.json")
        let claimed = root.appendingPathComponent("voice_cmd_claimed.json")
        let now = Date(timeIntervalSinceReferenceDate: 10_000)

        try Data("old command".utf8).write(to: command)
        try setModified(command, to: now.addingTimeInterval(-20))
        try writeJSON(["relay_command_seq": 1, "relay_command_id": "old"], to: meta)
        try writeJSON(["relay_command_seq": 2, "relay_command_id": "new"], to: state)

        XCTAssertEqual(
            ProcessManager.pendingVoiceCommandDeliveryState(
                commandURL: command,
                metaURL: meta,
                stateURL: state,
                claimedURL: claimed,
                now: now
            ),
            .stale
        )
    }

    func testPendingVoiceCommandSuppressesDuplicateReplayWhenAlreadyClaimed() throws {
        let root = try makeFixture()
        let command = root.appendingPathComponent("voice_cmd_ready")
        let meta = root.appendingPathComponent("voice_cmd_ready.meta")
        let state = root.appendingPathComponent("voice_command_state.json")
        let claimed = root.appendingPathComponent("voice_cmd_claimed.json")
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let metadata: [String: Any] = ["relay_command_seq": 3, "relay_command_id": "claimed"]

        try Data("claimed command".utf8).write(to: command)
        try setModified(command, to: now.addingTimeInterval(-20))
        try writeJSON(metadata, to: meta)
        try writeJSON(metadata, to: state)
        try writeJSON(metadata, to: claimed)

        XCTAssertEqual(
            ProcessManager.pendingVoiceCommandDeliveryState(
                commandURL: command,
                metaURL: meta,
                stateURL: state,
                claimedURL: claimed,
                now: now
            ),
            .claimed
        )
    }

    func testRecoveryScriptDocumentsStaleAndDuplicateReplaySuppression() {
        let script = ProcessManager.bridgeRecoveryScript(
            relayBridge: "/usr/local/bin/relay-bridge",
            context: .init(workingDirectory: "/Users/example/dev", provider: "codex")
        )

        XCTAssertTrue(script.contains("Relay command state was superseded"))
        XCTAssertTrue(script.contains("Relay command was already claimed"))
        XCTAssertTrue(script.contains("another voice command is already pending"))
    }

    // MARK: - RR-465 two-sample liveness rule

    private enum Sample { case alive, dead, unknown }

    /// Feeds watchdog samples 3 s apart through the liveness history and the
    /// watchdog decision, as `applyBridgeWatchdogSample` does.
    private func watchdogActions(_ samples: [Sample], interval: TimeInterval = 3) -> [AppState.BridgeWatchdogAction] {
        var history = AppState.BridgeLivenessHistory()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return samples.enumerated().map { index, sample in
            let now = start.addingTimeInterval(TimeInterval(index) * interval)
            history.record(
                daemonAlive: sample == .alive,
                livenessUnknown: sample == .unknown,
                bridgeProcessAlive: false,
                now: now
            )
            return AppState.bridgeWatchdogAction(
                menuSessionActive: true,
                daemonAlive: sample == .alive,
                consumerAlive: sample == .alive,
                wasAlive: true,
                sessionBridgeSeen: true,
                elapsedSinceSessionStart: 120,
                bridgeUnreachableFor: history.unreachableFor(now: now),
                livenessUnknown: sample == .unknown,
                consecutiveDeadSamples: history.consecutiveDeadSamples
            )
        }
    }

    func testUnknownProbeSamplesNeverRecoverALiveBridge() {
        let actions = watchdogActions([.alive, .unknown, .unknown, .alive])
        XCTAssertFalse(actions.contains(.recoverDaemon))
        XCTAssertEqual(actions, [.alive, .awaitLivenessConfirmation, .awaitLivenessConfirmation, .alive])
    }

    func testTwoConsecutiveDeadSamplesRecoverTheBridge() {
        XCTAssertEqual(watchdogActions([.dead, .dead]), [.awaitLivenessConfirmation, .recoverDaemon])
        XCTAssertEqual(watchdogActions([.alive, .dead, .alive, .dead]).filter { $0 == .recoverDaemon }, [],
                       "dead samples separated by a live one are not consecutive")
        XCTAssertEqual(watchdogActions([.dead, .unknown, .dead]).last, .awaitLivenessConfirmation,
                       "an unknown sample never counts as dead")
    }

    func testPersistentUnknownProbeRecoversAfterTheGrace() {
        let samples = [Sample](repeating: .unknown, count: 22)
        let actions = watchdogActions(samples)
        XCTAssertEqual(actions.firstIndex(of: .recoverDaemon), 20, "60 s after the first unreachable sample")
    }

    func testProbeSummaryNamesFailedProbes() {
        XCTAssertEqual(AppState.probeSummary([]), "none")
        XCTAssertEqual(
            AppState.probeSummary(AppState.uniqueProbes(["pid_signal", "pgrep", "pid_signal"])),
            "pid_signal,pgrep"
        )
    }

    func testRecoveryFailurePresentationSurfacesUndeliveredCommand() {
        let presentation = AppState.bridgeRecoveryFailurePresentation(reason: "voice-delivery-timeout")

        XCTAssertEqual(presentation.statusText, "Voice bridge recovery failed")
        XCTAssertEqual(presentation.title, "Voice command not delivered")
        XCTAssertTrue(presentation.body.contains("voice delivery timeout"))
        XCTAssertTrue(presentation.body.contains("Start a new session"))
    }

    private func makeFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayRunnerBridgeRecoveryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func writeJSON(_ payload: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try data.write(to: url)
    }

    private func setModified(_ url: URL, to date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}
