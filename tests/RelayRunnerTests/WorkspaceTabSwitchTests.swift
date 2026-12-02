import XCTest
@testable import relay_runner

/// Tab switches answer at once: no exit, rest and spring before the new page
/// shows, and a tab selects on press rather than on release.
final class WorkspaceTabSwitchTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testTabPagesBlurAndShrinkWithNoReplacementGap() throws {
        let view = try source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let start = try XCTUnwrap(view.range(of: "// Tabs, and the Workspace states within the work tab, swap as pages"))
        let end = try XCTUnwrap(view.range(of: "value: boardContentPresentation)", range: start.upperBound..<view.endIndex))
        let pages = String(view[start.lowerBound..<end.upperBound])
        XCTAssertEqual(pages.components(separatedBy: ".transition(.workspaceTabPage)").count - 1, 5)
        XCTAssertFalse(pages.contains("replacing: true"), "A tab page never waits for the old page to leave")
        XCTAssertTrue(view.contains("static var workspaceTabPage: AnyTransition {\n        programBoardLeaving(.surface)\n"),
                      "Tab pages blur and shrink with the surface style")
    }

    func testTopTabsSelectOnPress() throws {
        let shell = try source("Sources/relay-runner/Board/WorkspaceOverlayShell.swift")
        XCTAssertTrue(shell.contains("DragGesture(minimumDistance: 0).onChanged"))
        XCTAssertTrue(shell.contains("if workspace.selectedTab != tab { workspace.select(tab) }"))
    }

    func testTheTabHighlightIsOneSlidingPill() throws {
        let shell = try source("Sources/relay-runner/Board/WorkspaceOverlayShell.swift")
        XCTAssertFalse(shell.contains("matchedGeometryEffect"), "The highlight slides between measured tab frames")
        XCTAssertTrue(shell.contains(".animation(reduceMotion ? nil : WorkspaceTabMotion.highlight, value: frame)"))
    }

    func testTabsLeaveBeforeTheWindowDocks() throws {
        XCTAssertEqual(WorkspaceTabMotion.exitBeforeDock, RelayMotion.exitDuration)
        let controller = try source("Sources/relay-runner/Board/ProgramBoardOverlayController.swift")
        let close = try XCTUnwrap(controller.range(of: "workspace.isClosing = true"))
        let dock = try XCTUnwrap(controller.range(of: "self.dockAndDismiss(", range: close.upperBound..<controller.endIndex))
        XCTAssertTrue(controller[close.upperBound..<dock.lowerBound].contains("WorkspaceTabMotion.exitBeforeDock"))
        XCTAssertFalse(WorkspaceViewModel().isClosing)
    }

    func testMenuHighlightsAreConcentricWithTheMenu() {
        XCTAssertEqual(
            SettingsMenuOptions<Int>.rowCornerRadius,
            BoardDarkSurfaceStyle.floatingPanelCornerRadius - GraphicalTheme.spaceXXS
        )
    }

    func testHistoryHoldsItsSkeletonForAMinimumOnFirstLoad() throws {
        XCTAssertGreaterThanOrEqual(WorkspaceHistoryViewModel.minimumSkeletonDuration, 0.5)
        let model = try source("Sources/relay-runner/Board/WorkspaceHistory.swift")
        let refresh = try XCTUnwrap(model.range(of: "func refresh(quiet: Bool = false) async {"))
        let loaded = try XCTUnwrap(model.range(of: "historyLoaded = true", range: refresh.upperBound..<model.endIndex))
        let body = model[refresh.upperBound..<loaded.lowerBound]
        XCTAssertTrue(body.contains("let skeletonShownAt = historyLoaded ? nil : Date()"), "Only the first load waits")
        XCTAssertTrue(body.contains("Self.minimumSkeletonDuration"))
    }

    func testHistoryStaysLoadedBetweenVisits() throws {
        let view = try source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        XCTAssertFalse(view.contains(".onDisappear(perform: onHistoryClose)"), "Leaving the tab keeps History's list")
        let controller = try source("Sources/relay-runner/Board/ProgramBoardOverlayController.swift")
        XCTAssertTrue(controller.contains("Task { await history.refresh(quiet: true) }"), "Opening preloads History")
        XCTAssertTrue(controller.contains("(model.history != nil && workspace.selectedTab == .history)"))
        let historyView = try source("Sources/relay-runner/Board/WorkspaceHistoryView.swift")
        XCTAssertFalse(historyView.contains("await model.refresh()"), "Returning refreshes without dimming the list")
    }
}
