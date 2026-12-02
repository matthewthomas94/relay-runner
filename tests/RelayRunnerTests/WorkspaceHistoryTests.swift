import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

final class WorkspaceHistoryTests: XCTestCase {
    func testArchiveStateBadgesUseTruthfulLocalityWording() {
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "materialized_recent"),
            WorkspaceHistoryBadge(label: "Materialized", isWarning: false)
        )
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "materialized_exempt"),
            WorkspaceHistoryBadge(label: "Temporary Safety Overage", isWarning: true)
        )
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "archive_pending_sync"),
            WorkspaceHistoryBadge(label: "Local Archive Only", isWarning: true)
        )
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "archived"),
            WorkspaceHistoryBadge(
                label: "GitHub-backed • Locally Reachable Through Git",
                isWarning: false
            )
        )
    }

    func testUnavailableBadgesOverrideArchiveState() {
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "archived", availability: "needs_network").label,
            "Needs Network"
        )
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "archived", availability: "not_found").label,
            "Missing"
        )
        XCTAssertEqual(
            WorkspaceHistoryBadge.resolve(state: "archived", availability: "tampered").label,
            "Tampered"
        )
    }

    func testHistoryDetailDecodesMarkdownWithoutMaterializing() throws {
        let markdown = "---\nid: RR-1\n---\n## Description\nArchived"
        let json = """
        {
          "availability": "available",
          "card": {
            "artifact_id": "artifact-RR-1",
            "ticket_id": "RR-1",
            "title": "Archived",
            "status": "done",
            "state": "archived",
            "activity_at": "2026-08-20T00:00:00Z"
          },
          "markdown_base64": "\(Data(markdown.utf8).base64EncodedString())",
          "attachments": [{"path":"attachments/RR-1/proof.png","filename":"proof.png","mime_type":"image/png","size":42}],
          "recovery": null,
          "materialized": false
        }
        """

        let detail = try JSONDecoder().decode(
            ArtifactHistoryDetailResponse.self,
            from: Data(json.utf8)
        )

        XCTAssertEqual(detail.markdown, markdown)
        XCTAssertFalse(detail.materialized)
        XCTAssertEqual(detail.attachments.first?.displayName, "proof.png")
    }

    func testHistoryGETRequestCarriesProjectScopeAndSearch() throws {
        let request = try XCTUnwrap(OrchestratorClient.artifactGetRequest(
            path: "/v1/artifacts/history/search",
            repoPath: "/tmp/My Project",
            projectScopeToken: "scope-token",
            values: [URLQueryItem(name: "query", value: "canceled release")],
            port: 7634
        ))
        let components = try XCTUnwrap(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
        let values = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value) })

        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(values["repo_path"], "/tmp/My Project")
        XCTAssertEqual(values["project_scope_token"], "scope-token")
        XCTAssertEqual(values["query"], "canceled release")
        XCTAssertEqual(request.timeoutInterval, 120)
    }

    func testRetentionMutationRequestAllowsVerifiedLargeCorpusCleanup() throws {
        let request = try XCTUnwrap(OrchestratorClient.artifactPostRequest(
            path: "/v1/artifacts/retention/apply",
            payload: [
                "repo_path": "/tmp/My Project",
                "project_scope_token": "scope-token",
                "request_id": "retention-1",
            ],
            port: 7634
        ))

        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.timeoutInterval, 600)
    }

    @MainActor
    func testBoardModelPresentsAndClosesScopedHistory() {
        let model = ProgramBoardViewModel(fetchDashboard: { .empty() })

        model.presentHistory(
            repoPath: "/tmp/project",
            projectName: "Project",
            projectScopeToken: "scope"
        )

        XCTAssertEqual(model.history?.repoPath, "/tmp/project")
        XCTAssertEqual(model.history?.projectScopeToken, "scope")
        model.closeHistory()
        XCTAssertNil(model.history)
    }

    /// History opens straight onto a project: the one asked for, else the
    /// board's selection, else the session's project, else the first one.
    func testHistoryOpensOnTheBestKnownProjectWithoutAPrompt() {
        let general = ProgramBoardProjectTarget(name: "general", path: "/tmp/general-tasks")
        let cad = ProgramBoardProjectTarget(name: "cad-engine", path: "/tmp/cad-engine")
        let projects = [general, cad]
        typealias C = ProgramBoardOverlayController
        XCTAssertEqual(C.historyTarget(in: projects, preferring: ["/tmp/cad-engine", "/tmp/general-tasks"]), cad)
        XCTAssertEqual(C.historyTarget(in: projects, preferring: [nil, "/tmp/missing", "/tmp/general-tasks"]), general)
        XCTAssertEqual(C.historyTarget(in: projects, preferring: [nil, nil]), general, "No preference opens the first project")
        XCTAssertNil(C.historyTarget(in: [], preferring: ["/tmp/cad-engine"]))
    }

    /// The History screen is the heading, the dropdown and the archive. Its
    /// dropdown switches History's project only: it never selects a board
    /// project, which would change context and jump to the Work tab.
    func testHistoryScreenHasNoExplainersAndItsPickerStaysOnHistory() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Board")
        let view = try String(contentsOf: root.appendingPathComponent("WorkspaceHistoryView.swift"), encoding: .utf8)
        let model = try String(contentsOf: root.appendingPathComponent("WorkspaceHistory.swift"), encoding: .utf8)
        let board = try String(contentsOf: root.appendingPathComponent("ProgramBoardOverlayView.swift"), encoding: .utf8)
        XCTAssertFalse(view.contains("Text(model.projectName)"), "No project-name subtitle")
        XCTAssertFalse(view.contains("policySummary"), "No retention paragraph")
        XCTAssertFalse(model.contains("notice = response.recovery"), "No GitHub-backup banner")
        let start = try XCTUnwrap(board.range(of: "private var historyTab: some View {"))
        let end = try XCTUnwrap(board.range(of: "private var notesLibrary: some View {"))
        let tab = String(board[start.upperBound..<end.lowerBound])
        XCTAssertTrue(tab.contains("onSelectHistoryProject(path)"))
        XCTAssertFalse(tab.contains("onSelectProject("), "Picking a History project must not select a board project")
        XCTAssertFalse(tab.contains("Choose a project"), "History never stops on a project prompt")
        XCTAssertTrue(tab.contains("model.historyProjects"))
    }

    func testClosingTheOpenTicketClearsItAndItsError() {
        let model = WorkspaceHistoryViewModel(repoPath: "/tmp/repo", projectName: "repo", projectScopeToken: nil)
        model.selectedCard = ArtifactHistoryCard(
            artifactID: "ticket-a", ticketID: "RR-1", title: "A", status: "done",
            activityAt: "2026-11-26T00:00:00Z", state: "archived", attachmentCount: 0, attachmentBytes: 0
        )
        model.detailErrorMessage = "Could not open"
        model.errorMessage = "List error"
        model.close()
        XCTAssertNil(model.selectedCard)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.dependencies)
        XCTAssertNil(model.detailErrorMessage)
        XCTAssertEqual(model.errorMessage, "List error", "Closing a ticket leaves the list's error alone")
    }

    func testViewTicketOpensTheArchivedTicketInTheTicketModal() throws {
        let model = WorkspaceHistoryViewModel(repoPath: "/tmp/repo", projectName: "repo", projectScopeToken: nil)
        let card = ArtifactHistoryCard(
            artifactID: "ticket-a", ticketID: "RR-7", title: "Archived", status: "done",
            activityAt: "2026-11-26T00:00:00Z", state: "archived", attachmentCount: 0, attachmentBytes: 0
        )
        model.selectedCard = card
        model.viewTicket()
        XCTAssertNil(model.viewedTicket, "Nothing to view before the ticket text loads")

        let markdown = """
        ---
        id: RR-7
        title: Archived ticket
        status: done
        priority: high
        depends_on: [RR-5, RR-6]
        run_id: 12
        canceled: false
        ---

        ## Description

        What it did.

        ## Acceptance criteria

        - It works.
        """
        model.detail = try JSONDecoder().decode(ArtifactHistoryDetailResponse.self, from: Data("""
        {"availability":"available","card":null,"markdown_base64":"\(Data(markdown.utf8).base64EncodedString())","attachments":[],"recovery":null,"materialized":false}
        """.utf8))
        model.dependencies = try JSONDecoder().decode(ArtifactDependencySummary.self, from: Data("""
        {"ticket_id":"RR-7","satisfied":false,"dependencies":[{"ticket_id":"RR-5","satisfied":true,"availability":"available","recovery":null},{"ticket_id":"RR-6","satisfied":false,"availability":"not_found","recovery":null}]}
        """.utf8))
        model.viewTicket()

        let detail = try XCTUnwrap(model.viewedTicket)
        XCTAssertTrue(detail.isArchived)
        XCTAssertNil(detail.ticketPath, "An archived ticket has no file on this Mac")
        XCTAssertEqual(detail.identity?.ticketID, "RR-7")
        XCTAssertEqual(detail.identity?.projectPath, "/tmp/repo")
        XCTAssertEqual(detail.title, "Archived ticket")
        XCTAssertEqual(detail.description, "What it did.")
        XCTAssertEqual(detail.acceptanceCriteria, "- It works.")
        XCTAssertEqual(detail.item.status, "done")
        XCTAssertEqual(detail.item.dependsOn, ["RR-5", "RR-6"])
        XCTAssertEqual(detail.item.blockedBy, ["RR-6"])
        XCTAssertNil(detail.unavailableMessage)

        model.close()
        XCTAssertNil(model.viewedTicket, "Closing the ticket closes its modal")
    }

    func testHistoryDetailHasOneScrollViewAndAViewTicketButton() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Board")
        let view = try String(contentsOf: root.appendingPathComponent("WorkspaceHistoryView.swift"), encoding: .utf8)
        let start = try XCTUnwrap(view.range(of: "private func historyDetail("))
        let end = try XCTUnwrap(view.range(of: "private func messageStrip("))
        let detail = String(view[start.upperBound..<end.lowerBound])
        XCTAssertTrue(detail.contains("title: \"View ticket\""))
        XCTAssertFalse(detail.contains("ScrollView"), "The chat is the pane's only scroll view")
        XCTAssertFalse(detail.contains("monospacedFont"), "No raw ticket text in the pane")
        XCTAssertTrue(detail.contains("NoteChatPanel("))
    }

    func testHistoryDetailUsesTheNotesDetailControls() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Board")
        let view = try String(contentsOf: root.appendingPathComponent("WorkspaceHistoryView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("ProgramIconButton(icon: .x, help: \"Close ticket\")"))
        XCTAssertTrue(view.contains("ProgramDetailActionButton("))
        XCTAssertFalse(view.contains(".disabled(model.detail?.availability"), "Buttons carry their own disabled style")
    }

    /// RR-604: while its first list loads, History shows one dot-matrix
    /// skeleton across both panels, the list and the chat, as the Note
    /// taker does; while a ticket opens, a skeleton of its chat. No spinner.
    @MainActor
    func testHistoryLoadsBehindFullSkeletonsWithoutASpinner() throws {
        XCTAssertEqual(WorkspaceHistoryView.loadingLayout, .history)
        XCTAssertEqual(WorkspaceHistoryView.openingLayout, .chat)
        let bounds = CGRect(x: 0, y: 0, width: 1_400, height: 760)
        let panels = SkeletonLoaderView.panels(for: .history, in: bounds)
        XCTAssertEqual(panels.count, 2, "The list's panel and the chat's panel")
        XCTAssertEqual(panels.first?.minX, bounds.minX)
        XCTAssertEqual(panels.last?.maxX, bounds.maxX)
        let bones = SkeletonLoaderView.bones(for: .history, in: bounds)
        for panel in panels {
            XCTAssertTrue(bones.contains { $0.style == .fill && panel.contains($0.rect) }, "Dots in \(panel)")
        }

        let model = WorkspaceHistoryViewModel(repoPath: "/tmp/rr604-history", projectName: "repo", projectScopeToken: nil)
        let host = NSHostingView(rootView: WorkspaceHistoryView(
            model: model, chat: WorkspaceHistoryChatModel(), onClose: {}, isEmbedded: true
        ))
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        let loading = skeletons(in: host)
        XCTAssertEqual(loading.map(\.skeleton), [.history], "One skeleton covers the whole tab")
        XCTAssertEqual(loading.first.map { $0.convert($0.bounds, to: host).size }, bounds.size)

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Board")
        let view = try String(contentsOf: root.appendingPathComponent("WorkspaceHistoryView.swift"), encoding: .utf8)
        XCTAssertFalse(view.contains("ProgressView"), "History never shows a spinner")
        XCTAssertFalse(view.contains("Opening ticket…"))
        let start = try XCTUnwrap(view.range(of: "private func historyDetail("))
        let end = try XCTUnwrap(view.range(of: "private func messageStrip("))
        XCTAssertTrue(String(view[start.upperBound..<end.lowerBound]).contains("SkeletonLoader(layout: Self.openingLayout"),
                      "An opening ticket shows the chat's skeleton")
    }

    private func skeletons(in view: NSView) -> [SkeletonLoaderView] {
        ((view as? SkeletonLoaderView).map { [$0] } ?? []) + view.subviews.flatMap { skeletons(in: $0) }
    }
}
