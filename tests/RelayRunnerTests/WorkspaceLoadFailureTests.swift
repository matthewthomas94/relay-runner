import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-566: the Workspace always opens fully and, when its board can't load,
/// says why instead of stalling; closing works from any point.
@MainActor
final class WorkspaceLoadFailureTests: XCTestCase {
    private var diagnosticsRoot: URL!
    private var frameDefaultsSuite: String!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        diagnosticsRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("rr-566-\(UUID().uuidString)")
        frameDefaultsSuite = "RR-566-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: diagnosticsRoot)
        UserDefaults(suiteName: frameDefaultsSuite)?.removePersistentDomain(forName: frameDefaultsSuite)
        super.tearDown()
    }

    func testABoardThatNeverAnswersOpensFullyThenShowsTheFailureAfterTheBoundedWait() throws {
        var fetches = 0
        let model = makeModel { _ in
            fetches += 1
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return .empty()
        }
        let controller = makeController(model: model, route: .project(project))
        // Longer than the reveal and its start on a busy test machine, so the
        // surface is seen open on its loader before the bounded wait ends.
        controller.firstLoadTimeout = revealTimeout + 1
        var loadingStates: [ProgramBoardLoadingState] = []
        controller.setLoadingStateHandler { loadingStates.append($0) }
        let existing = openPanels()

        XCTAssertTrue(controller.show())
        let panel = try XCTUnwrap(newPanel(excluding: existing))
        let container = try XCTUnwrap(panel.contentView as? BoardRevealContainerView)
        XCTAssertEqual(loadingStates.last, .loadingContent)

        // The surface opens on its loader while the board has not answered.
        waitUntil("the surface opened", timeout: revealTimeout) {
            container.isRevealExpanded
        }
        XCTAssertTrue(model.hasReloadInFlight, "The board is still loading")
        XCTAssertNil(model.errorMessage)

        waitUntil("the failure replaced the loader", timeout: controller.firstLoadTimeout + 2) {
            if case .failed = model.reloadState { return true }
            return false
        }
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertTrue(message.hasPrefix(WorkspaceSetupBlocker.serviceNotRespondingMessage), message)
        XCTAssertTrue(message.contains("Incident inc-"), message)
        XCTAssertFalse(model.hasReloadInFlight)
        XCTAssertFalse(model.setupBlocked)
        XCTAssertEqual(loadingStates.last, .idle)
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: model.snapshot != nil,
                hasRegisteredProjects: false,
                reloadState: model.reloadState,
                gitReady: model.gitReady
            ),
            .loadFailure
        )
        XCTAssertEqual(fetches, 1)

        controller.hide()
        XCTAssertFalse(controller.isVisible)
        waitUntil("closed into the notch") { !panel.isVisible }
    }

    func testUnfinishedSetupNamesTheDeveloperToolsAndOffersFinishSetup() throws {
        let model = makeModel { _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return .empty()
        }
        let controller = makeController(model: model, route: .project(project))
        controller.firstLoadTimeout = 0.2
        var finishSetupRequests = 0
        controller.setSetupHandlers(
            blocker: { .developerTools },
            finishSetup: { finishSetupRequests += 1 }
        )
        let existing = openPanels()

        controller.show()
        let panel = try XCTUnwrap(newPanel(excluding: existing))
        defer { controller.suspendForExternalWindow() }
        waitUntil("failed") {
            if case .failed = model.reloadState { return true }
            return false
        }
        XCTAssertTrue(try XCTUnwrap(model.errorMessage).hasPrefix(WorkspaceSetupBlocker.developerToolsMessage))
        XCTAssertTrue(model.setupBlocked, "The failure offers Finish setup")
        XCTAssertTrue(panel.isVisible)
    }

    func testMissingGitOpensOnTheDeveloperToolsFailureWithoutAskingTheDaemon() throws {
        var fetches = 0
        let model = makeModel { _ in
            fetches += 1
            return .empty()
        }
        model.gitAvailability = { false }
        let controller = makeController(model: model, route: .project(project))
        let existing = openPanels()

        controller.show()
        let panel = try XCTUnwrap(newPanel(excluding: existing))
        let container = try XCTUnwrap(panel.contentView as? BoardRevealContainerView)
        defer { controller.suspendForExternalWindow() }
        waitUntil("failed") {
            if case .failed = model.reloadState { return true }
            return false
        }
        XCTAssertEqual(fetches, 0)
        XCTAssertTrue(try XCTUnwrap(model.errorMessage).hasPrefix(WorkspaceSetupBlocker.developerToolsMessage))
        XCTAssertTrue(model.setupBlocked)
        waitUntil("the surface opened", timeout: revealTimeout) {
            container.isRevealExpanded
        }
    }

    func testNoGeneralTasksProjectOpensOnAnExplanationInsteadOfLoadingForEver() throws {
        let model = makeModel { _ in .empty() }
        let controller = makeController(model: model, route: .unavailable, generalContext: true)
        let existing = openPanels()

        controller.show()
        let panel = try XCTUnwrap(newPanel(excluding: existing))
        let container = try XCTUnwrap(panel.contentView as? BoardRevealContainerView)
        defer { controller.suspendForExternalWindow() }
        waitUntil("failed") {
            if case .failed = model.reloadState { return true }
            return false
        }
        XCTAssertTrue(try XCTUnwrap(model.errorMessage).hasPrefix(WorkspaceSetupBlocker.boardUnavailableMessage))
        XCTAssertNotNil(model.workspaceIncidentID)
        waitUntil("the surface opened", timeout: revealTimeout) {
            container.isRevealExpanded
        }
    }

    func testCloseWorksFromEveryPointOfTheReveal() throws {
        let model = makeModel { _ in
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return .empty()
        }
        let controller = makeController(model: model, route: .project(project))
        controller.firstLoadTimeout = 60
        let existing = openPanels()

        for delay in [0, 0.12, 0.4, BoardRevealTransitionTiming.revealDeadline + 0.2] {
            XCTAssertTrue(controller.toggle())
            let panel = try XCTUnwrap(newPanel(excluding: existing))
            if delay > 0 { RunLoop.main.run(until: Date().addingTimeInterval(delay)) }
            XCTAssertTrue(controller.toggle(), "The toggle closes the Workspace \(delay) s into its reveal")
            XCTAssertFalse(controller.isVisible)
            XCTAssertFalse(model.hasReloadInFlight, "Closing drops the load")
            waitUntil("closed \(delay) s into the reveal", timeout: 4) { !panel.isVisible }
        }
    }

    // MARK: - Helpers

    /// The reveal's deadline plus the main-thread delay before it starts,
    /// which reaches a couple of seconds when the test machine is busy.
    private let revealTimeout = BoardRevealTransitionTiming.revealDeadline + 3

    private let project = ProjectResolver.LinkedProject(repoPath: URL(fileURLWithPath: "/tmp/rr-566-project"))

    private func makeModel(
        fetch: @escaping (ProgramBoardDashboardRequest) async throws -> ProgramDashboardSnapshot
    ) -> ProgramBoardViewModel {
        let model = ProgramBoardViewModel(
            fetchDashboardRequest: fetch,
            diagnostics: RelayDiagnostics(directory: diagnosticsRoot)
        )
        model.gitAvailability = { true }
        return model
    }

    private func makeController(
        model: ProgramBoardViewModel,
        route: ProjectResolver.BoardRoute,
        generalContext: Bool = false
    ) -> ProgramBoardOverlayController {
        let defaults = UserDefaults(suiteName: frameDefaultsSuite)!
        let controller = ProgramBoardOverlayController(
            boardRouteResolver: { route },
            diagnostics: RelayDiagnostics(directory: diagnosticsRoot),
            model: model,
            windowFrameStore: WorkspaceWindowFrameStore(defaults: defaults)
        )
        controller.setGeneralContextProvider { generalContext }
        controller.setProjectScopeProvider { [self] in [project.repoPath.path] }
        return controller
    }

    private func openPanels() -> Set<ObjectIdentifier> {
        Set(NSApp.windows.map(ObjectIdentifier.init))
    }

    private func newPanel(excluding existing: Set<ObjectIdentifier>) -> BoardOverlayPanel? {
        NSApp.windows.compactMap { $0 as? BoardOverlayPanel }.first {
            !existing.contains(ObjectIdentifier($0))
        }
    }

    private func waitUntil(_ label: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "Timed out waiting until \(label)")
    }
}
