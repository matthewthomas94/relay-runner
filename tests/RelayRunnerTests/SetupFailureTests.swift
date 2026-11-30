import Foundation
import XCTest
@testable import relay_runner

/// RR-571: setup failures name the item and the cause, Retry continues the
/// same incident, and the support journal carries the item and code.
final class SetupFailureTests: XCTestCase {

    func testMarkerParsesItemAndReasonAndRejectsOtherLines() {
        XCTAssertEqual(
            SetupFailure.parse("RELAY_ERROR:voice-model:no_network"),
            SetupFailure(item: .voiceModel, reason: .noNetwork)
        )
        XCTAssertEqual(
            SetupFailure.parse("RELAY_ERROR:orchestrator:service_not_started"),
            SetupFailure(item: .orchestrator, reason: .serviceNotStarted)
        )
        // Unknown items and reasons stay failures, reported generically.
        XCTAssertEqual(
            SetupFailure.parse("RELAY_ERROR:/Users/someone/secret:weird"),
            SetupFailure(item: .setup, reason: .unknown)
        )
        XCTAssertNil(SetupFailure.parse("RELAY_PROGRESS:10:Downloading"))
        XCTAssertNil(SetupFailure.parse("RELAY_ERROR:no-reason"))
        XCTAssertNil(SetupFailure.parse("[relay-orchestrator] setup failed — see relay-bridge output."))
    }

    func testEveryReasonHasItsOwnPlainLanguageCopy() {
        let messages = SetupFailureReason.allCases.map {
            SetupFailure(item: .voiceModel, reason: $0).message()
        }
        XCTAssertEqual(Set(messages).count, SetupFailureReason.allCases.count)
        for message in messages {
            XCTAssertTrue(message.hasPrefix("The voice download stopped: "), message)
            XCTAssertFalse(message.contains("RELAY_"), message)
            XCTAssertFalse(message.contains("_"), message)
        }
        XCTAssertEqual(
            SetupFailure(item: .voiceModel, reason: .noNetwork).message(),
            "The voice download stopped: no internet. Check your connection. Try again picks up where it left off."
        )
    }

    func testRequiredFailuresEachNameTheirItemAndCause() {
        let cases: [(SetupFailure, String)] = [
            (.init(item: .voiceModel, reason: .noNetwork), "The voice download stopped: no internet."),
            (.init(item: .voiceModel, reason: .proxyBlocked), "blocked it"),
            (.init(item: .voiceModel, reason: .diskFull), "out of disk space"),
            (.init(item: .voiceModel, reason: .checksumMismatch), "arrived damaged"),
            (.init(item: .providerCLI, reason: .installerFailed), "The Claude install stopped: its installer didn't finish."),
            (.init(item: .providerSignIn, reason: .signInCancelled), "Claude sign-in stopped: it was cancelled."),
            (.init(item: .orchestrator, reason: .permissionDenied), "didn't let Relay Runner save its files"),
            (.init(item: .orchestrator, reason: .serviceNotStarted), "The Relay background service stopped: it didn't start."),
            (.init(item: .git, reason: .gitUnavailable), "Setting up Git stopped: Relay Runner couldn't find a working Git."),
        ]
        for (failure, expected) in cases {
            XCTAssertTrue(failure.message(providerName: "Claude").contains(expected), failure.message(providerName: "Claude"))
        }
        XCTAssertEqual(
            SetupFailure(item: .providerCLI, reason: .installerFailed).subject(),
            "The coding agent install"
        )
    }

    func testProgressStateKeepsTheFirstReportedFailureAndHidesTheMarker() {
        var state = RelaySetupProgressState()
        state.consume(Data("RELAY_PROGRESS:10:Downloading speech model...\nRELAY_ERROR:voice-model:disk_full\n".utf8))
        state.consume(Data("RELAY_ERROR:setup:unknown\n[relay-orchestrator] setup failed — see relay-bridge output.\n".utf8))

        XCTAssertEqual(state.failure, SetupFailure(item: .voiceModel, reason: .diskFull))

        state.reset()
        XCTAssertNil(state.failure)
    }

    func testEachSimulatedFailureShowsItsOwnMessageWithTheIncident() {
        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            var messages: Set<String> = []
            for reason in SetupFailureReason.allCases {
                guard case .failed(let message) = RelaySetupInstaller.terminalStatus(
                    terminationStatus: 1,
                    provider: provider,
                    providerReady: true,
                    failure: SetupFailure(item: .voiceModel, reason: reason),
                    incidentID: "inc-0123456789ab"
                ) else {
                    return XCTFail("A non-zero exit must fail")
                }
                XCTAssertTrue(message.hasSuffix("Incident inc-0123456789ab."), message)
                XCTAssertFalse(message.contains("see relay-bridge output"), message)
                messages.insert(message)
            }
            XCTAssertEqual(messages.count, SetupFailureReason.allCases.count)

            // An exit with no reported cause is still a failure, named generically.
            guard case .failed(let unreported) = RelaySetupInstaller.terminalStatus(
                terminationStatus: 1,
                provider: provider,
                providerReady: true,
                failure: nil,
                incidentID: "inc-0123456789ab"
            ) else {
                return XCTFail("A non-zero exit must fail")
            }
            XCTAssertTrue(unreported.hasPrefix("Setup stopped: something unexpected went wrong."), unreported)
        }
    }

    func testRetryContinuesTheIncidentAcrossInstallersUntilSetupFinishes() {
        var ids = ["inc-aaaaaaaaaaaa", "inc-bbbbbbbbbbbb"]
        let incident = SetupIncident(makeID: { ids.removeFirst() })

        let first = incident.beginAttempt()
        incident.fail(SetupFailure(item: .voiceModel, reason: .noNetwork))
        let retry = incident.beginAttempt()

        XCTAssertEqual(first.incidentID, "inc-aaaaaaaaaaaa")
        XCTAssertEqual(first.attempt, 1)
        XCTAssertEqual(retry.incidentID, "inc-aaaaaaaaaaaa")
        XCTAssertEqual(retry.attempt, 2)
        XCTAssertEqual(incident.lastFailure, SetupFailure(item: .voiceModel, reason: .noNetwork))

        incident.finish()
        let next = incident.beginAttempt()
        XCTAssertEqual(next.incidentID, "inc-bbbbbbbbbbbb")
        XCTAssertEqual(next.attempt, 1)
        XCTAssertNil(incident.lastFailure)
    }

    func testItemsStillUnreadyAfterSetupAreTypedFailures() {
        XCTAssertEqual(SetupFailure.unready(.git), SetupFailure(item: .git, reason: .gitUnavailable))
        XCTAssertEqual(SetupFailure.unready(.orchestrator).reason, .serviceNotStarted)
        XCTAssertEqual(SetupFailure.unready(.providerCLI).reason, .installerFailed)
        XCTAssertEqual(SetupFailure.unready(.speechModel), SetupFailure(item: .speechModel, reason: .unknown))

        let snapshot = SetupReadinessSnapshot(entries: [
            .init(id: .speechModel, title: "Speech recognition model", resumeStep: .voiceSetup, state: .installing(nil)),
            .init(id: .git, title: "Git", resumeStep: .voiceSetup, state: .missing(nil)),
        ])
        XCTAssertEqual(SetupGate.runtimeBlocker(snapshot)?.id, .git)
        XCTAssertNil(SetupGate.runtimeBlocker(SetupReadinessSnapshot(entries: [snapshot.entries[0]])))
    }

    func testAFailureAfterSetupFinishedReopensTheIncidentAndRetryContinuesIt() {
        var ids = ["inc-aaaaaaaaaaaa", "inc-bbbbbbbbbbbb"]
        let incident = SetupIncident(makeID: { ids.removeFirst() })
        _ = incident.beginAttempt()
        incident.finish()

        let reopened = incident.failAfterSetup(SetupFailure(item: .git, reason: .gitUnavailable))
        XCTAssertEqual(reopened.incidentID, "inc-bbbbbbbbbbbb")
        XCTAssertEqual(reopened.attempt, 1)
        let retry = incident.beginAttempt()
        XCTAssertEqual(retry.incidentID, "inc-bbbbbbbbbbbb")
        XCTAssertEqual(retry.attempt, 2)

        // A failure during an open incident keeps its ID and attempt.
        XCTAssertEqual(incident.failAfterSetup(SetupFailure(item: .git, reason: .gitUnavailable)).attempt, 2)
    }

    func testSignInFailuresUseTheirOwnCodes() {
        XCTAssertEqual(
            OnboardingController.inAppLoginFailure(outcome: .cancelled),
            SetupFailure(item: .providerSignIn, reason: .signInCancelled)
        )
        XCTAssertEqual(
            OnboardingController.inAppLoginFailure(outcome: .exited(1)).reason,
            .signInFailed
        )
    }

    func testExportedBundleNamesTheFailedItemCodeAndAttempt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("rr571-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let destination = root.deletingLastPathComponent()
            .appendingPathComponent("rr571-support-\(UUID().uuidString).zip")
        let extracted = root.deletingLastPathComponent()
            .appendingPathComponent("rr571-extracted-\(UUID().uuidString)", isDirectory: true)
        defer {
            for url in [root, destination, extracted] { try? FileManager.default.removeItem(at: url) }
        }
        let diagnostics = RelayDiagnostics(directory: root, appSessionID: "11111111-1111-4111-8111-111111111111")
        let failure = SetupFailure(item: .voiceModel, reason: .checksumMismatch)
        XCTAssertNotNil(diagnostics.record(
            process: "setup",
            phase: "setup",
            outcome: "failed",
            incidentID: "inc-0123456789ab",
            retryAttempt: 2,
            attributes: failure.diagnosticAttributes.merging(["exit_code": "1"]) { current, _ in current }
        ))

        try diagnostics.createSupportBundle(at: destination)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", destination.path, extracted.path]
        try ditto.run()
        ditto.waitUntilExit()
        XCTAssertEqual(ditto.terminationStatus, 0)

        let files = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        let contents = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertTrue(contents.contains("\"setup_item\":\"voice-model\""), contents)
        XCTAssertTrue(contents.contains("\"error_code\":\"checksum_mismatch\""), contents)
        XCTAssertTrue(contents.contains("\"retry_attempt\":2"), contents)
        XCTAssertTrue(contents.contains("inc-0123456789ab"), contents)
    }
}
