import XCTest
@testable import relay_runner

/// RR-593: every destructive Delete takes two presses.
final class ConfirmDeleteButtonTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func testFirstPressArmsWithoutPerforming() {
        var confirmation = TwoStepConfirmation()
        XCTAssertFalse(confirmation.press(at: start))
        XCTAssertTrue(confirmation.isArmed)
    }

    func testSecondPressWithinTheWindowPerformsAndDisarms() {
        var confirmation = TwoStepConfirmation()
        XCTAssertFalse(confirmation.press(at: start))
        XCTAssertTrue(confirmation.press(at: start.addingTimeInterval(TwoStepConfirmation.armedDuration - 0.1)))
        XCTAssertFalse(confirmation.isArmed)
        // The press after a delete starts over.
        XCTAssertFalse(confirmation.press(at: start.addingTimeInterval(TwoStepConfirmation.armedDuration)))
    }

    func testPressAfterTheWindowOnlyArmsAgain() {
        var confirmation = TwoStepConfirmation()
        XCTAssertFalse(confirmation.press(at: start))
        let late = start.addingTimeInterval(TwoStepConfirmation.armedDuration)
        XCTAssertFalse(confirmation.press(at: late))
        XCTAssertTrue(confirmation.isArmed)
        XCTAssertTrue(confirmation.press(at: late.addingTimeInterval(1)))
    }

    func testExpiryResetsOnlyOnceTheWindowLapses() {
        var confirmation = TwoStepConfirmation()
        _ = confirmation.press(at: start)
        confirmation.expire(at: start.addingTimeInterval(TwoStepConfirmation.armedDuration - 0.5))
        XCTAssertTrue(confirmation.isArmed)
        confirmation.expire(at: start.addingTimeInterval(TwoStepConfirmation.armedDuration))
        XCTAssertFalse(confirmation.isArmed)
    }

    func testDisarmMeansTheNextPressOnlyArms() {
        var confirmation = TwoStepConfirmation()
        _ = confirmation.press(at: start)
        confirmation.disarm()
        XCTAssertFalse(confirmation.isArmed)
        XCTAssertFalse(confirmation.press(at: start.addingTimeInterval(0.5)))
    }

    func testSinglePressesNeverPerform() {
        var confirmation = TwoStepConfirmation()
        for second in stride(from: 0.0, to: 60, by: TwoStepConfirmation.armedDuration + 1) {
            XCTAssertFalse(confirmation.press(at: start.addingTimeInterval(second)))
        }
    }

    func testLabelsAndTimeout() {
        XCTAssertEqual(ConfirmDeleteButton.title, "Delete")
        XCTAssertEqual(ConfirmDeleteButton.confirmTitle, "Confirm?")
        XCTAssertEqual(TwoStepConfirmation.armedDuration, 4)
    }

    /// Every ticket and note Delete is the shared control; none deletes on a
    /// single press or asks through an alert.
    func testEveryDeleteUsesTheSharedControl() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let board = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift"),
            encoding: .utf8
        )
        XCTAssertEqual(board.components(separatedBy: "ConfirmDeleteButton(").count - 1, 3)
        XCTAssertFalse(board.contains("Delete this note?"))
        XCTAssertFalse(board.contains("title: \"Delete\""))
        XCTAssertFalse(board.contains("help: \"Delete ticket\",\n                    iconColor"))

        let control = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Board/ConfirmDeleteButton.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(control.contains("RelaySwap(label, style: .text"))
        XCTAssertTrue(control.contains(".onHover"))
        XCTAssertTrue(control.contains("onFocusChange"))
        XCTAssertTrue(control.contains(".onDisappear"))
        XCTAssertTrue(control.contains("controlActiveState"))
    }
}

/// RR-593: the ticket modal shows only the kept fields, then Description and
/// Acceptance criteria. The rest stays in the ticket file.
final class ProgramTicketModalFieldTests: XCTestCase {
    func testTicketModalShowsOnlyTheKeptFields() {
        let item = ProgramStatusItem(
            project: ProgramStatusProject(name: "relay-runner", path: "/repo/relay-runner"),
            ticketID: "RR-588",
            title: "Agents send images, GIFs and videos to the phone",
            status: "in_progress",
            priority: "high",
            executionMode: "implementation",
            ticketState: "in_progress",
            runID: "491",
            attempt: "2",
            runState: "running",
            provider: "claude",
            branch: "relay/rr-588",
            activity: "Running checks",
            lastError: "worker exited 1",
            workerModel: "strong",
            workerEffort: "high",
            workerSizingRationale: "Touches the phone and the Mac.",
            workerProviderNotes: "No Codex access.",
            dependsOn: ["RR-587"],
            blockedBy: ["RR-587"]
        )
        let detail = ProgramTicketDetail(
            item: item,
            identity: ProgramTicketIdentity(item: item),
            ticket: nil,
            ticketPath: "/repo/relay-runner/.orchestrator/RR-588.md",
            description: "Send media.",
            acceptanceCriteria: "- [ ] Media arrives.",
            imageAttachments: [],
            unavailableMessage: nil
        )

        XCTAssertEqual(ProgramTicketDetail.metadataLabels, [
            "Status", "Priority", "Ticket state", "Branch", "Provider", "Worker effort", "Activity",
        ])
        XCTAssertEqual(detail.metadataRows.map(\.label), ProgramTicketDetail.metadataLabels)
        XCTAssertEqual(detail.metadataRows.first { $0.label == "Branch" }?.value, "relay/rr-588")
        for removed in ["Execution mode", "Run state", "Run ID", "Attempt", "Worker model",
                        "Sizing rationale", "Provider notes", "Last error"] {
            XCTAssertFalse(detail.metadataRows.contains { $0.label == removed }, removed)
        }
    }

    func testTicketModalHeaderIsIdAndTitleOnly() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let board = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift"),
            encoding: .utf8
        )
        let start = try XCTUnwrap(board.range(of: "struct ProgramTicketDetailPanel: View"))
        let end = try XCTUnwrap(board.range(of: "private struct ProgramTicketPanelChrome", range: start.upperBound..<board.endIndex))
        let panel = String(board[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(panel.contains("detail.projectName"))
        XCTAssertFalse(panel.contains("projectPath)\n"))
        XCTAssertFalse(panel.contains("Text(projectPath)"))
        XCTAssertTrue(panel.contains("ProgramDetailMetadata(rows: detail.metadataRows)"))
        XCTAssertTrue(panel.contains("title: \"Description\""))
        XCTAssertTrue(panel.contains("title: \"Acceptance criteria\""))
    }
}
