import SwiftUI
import XCTest
@testable import relay_runner

/// RR-564: the Workspace reveals docked under the notch, detaches into a
/// standard window, and docks back to close.
final class WorkspaceWindowTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)

    // MARK: Placement

    func testDockedFrameHangsFromTheTopOfTheScreenAtFullWidth() {
        let docked = WorkspaceWindowPlacement.dockedFrame(screenFrame: screen, surfaceHeight: 748)
        XCTAssertEqual(docked, CGRect(x: 0, y: 234, width: 1512, height: 748))

        let external = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
        XCTAssertEqual(
            WorkspaceWindowPlacement.dockedFrame(screenFrame: external, surfaceHeight: 748),
            CGRect(x: 1512, y: 492, width: 2560, height: 748)
        )
    }

    func testFirstPlacementDropsJustBelowTheMenuBarAtTheSameSize() {
        let docked = WorkspaceWindowPlacement.dockedFrame(screenFrame: screen, surfaceHeight: 748)
        let first = WorkspaceWindowPlacement.firstPlacement(docked: docked, visibleFrame: visible)
        XCTAssertEqual(first.size, docked.size)
        XCTAssertEqual(first.maxY, visible.maxY - WorkspaceWindowPlacement.detachGap)
        XCTAssertLessThan(first.maxY, docked.maxY, "It moves away from the notch")
        XCTAssertTrue(visible.contains(first))
    }

    func testFirstPlacementShrinksToFitAShortDisplay() {
        let short = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let shortVisible = CGRect(x: 0, y: 70, width: 1280, height: 705)
        let docked = WorkspaceWindowPlacement.dockedFrame(screenFrame: short, surfaceHeight: 746)
        let first = WorkspaceWindowPlacement.firstPlacement(docked: docked, visibleFrame: shortVisible)
        XCTAssertEqual(first.width, 1280)
        XCTAssertEqual(first.minY, shortVisible.minY)
        XCTAssertEqual(first.maxY, shortVisible.maxY - WorkspaceWindowPlacement.detachGap)
    }

    func testRememberedFrameIsRestoredWhileItsTopBarIsOnScreen() {
        let fallback = CGRect(x: 0, y: 188, width: 1512, height: 748)
        let saved = CGRect(x: 200, y: 120, width: 1000, height: 640)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: saved, visibleFrames: [visible], fallback: fallback),
            saved
        )

        // Mostly off the right edge, with enough of its top bar still showing.
        let edge = CGRect(x: 1300, y: 120, width: 1000, height: 640)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: edge, visibleFrames: [visible], fallback: fallback),
            edge
        )
    }

    func testOffScreenRememberedFrameFallsBackToTheFirstPlacement() {
        let fallback = CGRect(x: 0, y: 188, width: 1512, height: 748)
        // On a display that has since been disconnected.
        let detachedDisplay = CGRect(x: 3000, y: 100, width: 1000, height: 640)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: detachedDisplay, visibleFrames: [visible], fallback: fallback),
            fallback
        )
        // Only a sliver of the top bar left on screen.
        let sliver = CGRect(x: 1450, y: 120, width: 1000, height: 640)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: sliver, visibleFrames: [visible], fallback: fallback),
            fallback
        )
        // Top bar pushed below the bottom of the screen.
        let below = CGRect(x: 100, y: -700, width: 1000, height: 640)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: below, visibleFrames: [visible], fallback: fallback),
            fallback
        )
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: nil, visibleFrames: [visible], fallback: fallback),
            fallback
        )
    }

    func testRememberedFrameOnASecondDisplayIsKeptWhileThatDisplayIsAttached() {
        let external = CGRect(x: 1512, y: 0, width: 2560, height: 1415)
        let saved = CGRect(x: 2000, y: 300, width: 1400, height: 800)
        let fallback = CGRect(x: 0, y: 188, width: 1512, height: 748)
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: saved, visibleFrames: [visible, external], fallback: fallback),
            saved
        )
        XCTAssertEqual(
            WorkspaceWindowPlacement.restoredFrame(saved: saved, visibleFrames: [visible], fallback: fallback),
            fallback
        )
    }

    func testDocksToTheBuiltInDisplayElseTheMainDisplay() {
        XCTAssertEqual(WorkspaceWindowPlacement.dockScreenIndex(builtInFlags: [false, true]), 1)
        XCTAssertEqual(WorkspaceWindowPlacement.dockScreenIndex(builtInFlags: [true, false]), 0)
        XCTAssertEqual(WorkspaceWindowPlacement.dockScreenIndex(builtInFlags: [false, false]), 0)
        XCTAssertNil(WorkspaceWindowPlacement.dockScreenIndex(builtInFlags: []))
    }

    func testCloseDocksToThePointersDisplayThenTheWindowsThenTheDockDisplay() {
        let frames = [
            CGRect(x: 0, y: 0, width: 1512, height: 982),
            CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        ]
        XCTAssertEqual(WorkspaceWindowPlacement.screenIndex(containing: CGPoint(x: 2000, y: 700), in: frames), 1)
        XCTAssertEqual(WorkspaceWindowPlacement.screenIndex(containing: CGPoint(x: 10, y: 10), in: frames), 0)
        XCTAssertNil(WorkspaceWindowPlacement.screenIndex(containing: CGPoint(x: -50, y: 10), in: frames))

        // The pointer wins over the window and the built-in display.
        XCTAssertEqual(
            WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: 1, windowIndex: 0, builtInFlags: [true, false]),
            1
        )
        XCTAssertEqual(
            WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: 0, windowIndex: 1, builtInFlags: [false, true]),
            0
        )
        // With no pointer display the window's display is next.
        XCTAssertEqual(
            WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: nil, windowIndex: 1, builtInFlags: [true, false]),
            1
        )
        // With neither, the built-in display, else the main one.
        XCTAssertEqual(
            WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: nil, windowIndex: nil, builtInFlags: [false, true]),
            1
        )
        XCTAssertEqual(
            WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: nil, windowIndex: nil, builtInFlags: [false, false]),
            0
        )
        XCTAssertNil(WorkspaceWindowPlacement.closeScreenIndex(pointerIndex: nil, windowIndex: nil, builtInFlags: []))
    }

    func testDockedFrameOnADisplayWithoutANotchHangsFromItsTopCentre() {
        let external = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        let geometry = NotchStatusDisplayGeometry(screenFrame: external)
        let plan = BoardRevealTransitionPlanner.plan(for: geometry)

        let docked = ProgramBoardOverlayController.dockedFrame(for: geometry)

        XCTAssertEqual(docked.minX, external.minX)
        XCTAssertEqual(docked.width, external.width)
        XCTAssertEqual(docked.maxY, external.maxY)
        XCTAssertEqual(docked.height, plan.expandedFrame.height)
        // The pull-in lands on the display's centre, as there is no notch.
        XCTAssertEqual(plan.compactFrame.midX, external.width / 2, accuracy: 0.5)
    }

    // MARK: Close paths

    func testToggleDocksAndAnimatesWhileTheWindowButtonAndShortcutHideAtOnce() {
        XCTAssertEqual(WorkspaceCloseRoute.resolve(.toggle), .dockAndAnimate)
        XCTAssertEqual(WorkspaceCloseRoute.resolve(.closeButton), .hideImmediately)
        XCTAssertEqual(WorkspaceCloseRoute.resolve(.closeShortcut), .hideImmediately)
    }

    func testDockingFirstRestoresAMinimisedOrFullScreenWindow() {
        XCTAssertEqual(WorkspaceDockPreparation.resolve(isMiniaturized: false, isFullScreen: false), .none)
        XCTAssertEqual(WorkspaceDockPreparation.resolve(isMiniaturized: true, isFullScreen: false), .deminiaturize)
        XCTAssertEqual(WorkspaceDockPreparation.resolve(isMiniaturized: false, isFullScreen: true), .exitFullScreen)
    }

    func testClosingTheLastWindowNeverQuitsTheApp() {
        XCTAssertFalse(
            RelayRunnerAppDelegate().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared)
        )
    }

    // MARK: Window

    @MainActor
    func testDetachedPanelIsAStandardWindowAndDockingRestoresTheOverlay() throws {
        _ = NSApplication.shared
        let panel = BoardOverlayPanel()
        let docked = CGRect(x: 0, y: 400, width: 1200, height: 600)
        panel.reframeDocked(to: docked)
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertEqual(panel.level, .screenSaver)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.styleMask.contains(.titled))

        let target = CGRect(x: 100, y: 200, width: 1000, height: 560)
        let detached = expectation(description: "Detached")
        panel.detach(to: target, reduceMotion: false) { detached.fulfill() }
        XCTAssertEqual(panel.frame, docked, "It leaves from where the reveal ended")
        wait(for: [detached], timeout: 3)

        XCTAssertEqual(panel.presentation, .detached)
        XCTAssertEqual(panel.frame, target)
        XCTAssertEqual(panel.level, .normal)
        XCTAssertTrue(panel.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
        XCTAssertTrue(panel.collectionBehavior.contains(.managed))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenPrimary))
        XCTAssertTrue(panel.collectionBehavior.contains(.participatesInCycle))
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.canBecomeMain)
        XCTAssertTrue(panel.hasShadow)
        XCTAssertEqual(panel.minSize, WorkspaceWindowPlacement.minimumSize)

        let dockedAgain = expectation(description: "Docked")
        panel.dock(to: { docked }, reduceMotion: false) { dockedAgain.fulfill() }
        XCTAssertEqual(panel.level, .screenSaver, "It flies back above everything")
        wait(for: [dockedAgain], timeout: 3)

        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertEqual(panel.frame, docked)
        XCTAssertEqual(panel.level, .screenSaver)
        XCTAssertEqual(panel.styleMask, [.borderless])
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(panel.canBecomeMain)
    }

    @MainActor
    func testRedButtonRoutesToTheWorkspaceInsteadOfClosingTheWindow() throws {
        _ = NSApplication.shared
        let panel = BoardOverlayPanel()
        panel.reframeDocked(to: CGRect(x: 0, y: 400, width: 1200, height: 600))
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        var requests = 0
        panel.closeRequestHandler = { requests += 1 }

        let detached = expectation(description: "Detached")
        panel.detach(to: CGRect(x: 100, y: 200, width: 1000, height: 560), reduceMotion: true) {
            detached.fulfill()
        }
        wait(for: [detached], timeout: 3)

        panel.performClose(nil)
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(panel.isVisible, "The Workspace decides how it hides")

        let hidden = expectation(description: "Hidden")
        panel.closeImmediately { hidden.fulfill() }
        wait(for: [hidden], timeout: 3)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertEqual(panel.styleMask, [.borderless])
        XCTAssertEqual(panel.alphaValue, 1)
    }

    @MainActor
    func testShowDigestsOpensTheWorkspaceOnTheDigestsTab() throws {
        // RR-627: the Digests tab opens from showDigests(), and moves there
        // when the Workspace is already open.
        _ = NSApplication.shared
        let controller = ProgramBoardOverlayController(boardRouteResolver: { .unavailable })
        defer { controller.suspendForExternalWindow() }
        controller.showDigests()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.relayAppWindow.tab, "digests")
        controller.showNotes()
        XCTAssertEqual(controller.relayAppWindow.tab, "notes")
        controller.showDigests()
        XCTAssertEqual(controller.relayAppWindow.tab, "digests")
    }

    @MainActor
    func testWorkspaceDetachesAfterItsRevealAndAlwaysReopensAtTheDefaultFrame() throws {
        _ = NSApplication.shared
        let controller = ProgramBoardOverlayController(boardRouteResolver: { .unavailable })
        controller.setSettingsContentProvider { AnyView(Text("Settings")) }
        defer { controller.suspendForExternalWindow() }
        let existing = Set(NSApp.windows.map(ObjectIdentifier.init))

        controller.showSettings()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? BoardOverlayPanel }.first {
            !existing.contains(ObjectIdentifier($0)) && $0.isVisible
        })
        let screen = try XCTUnwrap(panel.screen ?? NSScreen.main)
        XCTAssertEqual(panel.presentation, .docked)
        XCTAssertEqual(panel.frame, ProgramBoardOverlayController.dockedFrame(on: screen),
                       "The reveal plays in the docked surface under the notch")

        waitUntil("detached") { panel.presentation == .detached && !panel.isAnimatingFrame }
        let first = WorkspaceWindowPlacement.firstPlacement(
            docked: ProgramBoardOverlayController.dockedFrame(on: screen),
            visibleFrame: screen.visibleFrame
        )
        XCTAssertEqual(panel.frame, first)

        // The user moves and resizes it, then closes it with the red button.
        let moved = CGRect(
            x: screen.visibleFrame.minX + 80,
            y: screen.visibleFrame.minY + 60,
            width: 1000,
            height: 600
        )
        panel.setFrame(moved, display: true)
        panel.performClose(nil)
        XCTAssertFalse(controller.isVisible)
        waitUntil("hidden at once") { !panel.isVisible }

        // It reopens from the notch at the default frame, not where it was left.
        controller.showSettings()
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(panel.presentation, .docked)
        waitUntil("detached again") { panel.presentation == .detached && !panel.isAnimatingFrame }
        XCTAssertEqual(panel.frame, first)

        // Double tap Shift docks it back under the notch, then closes.
        controller.hide()
        XCTAssertFalse(controller.isVisible)
        waitUntil("docked") { panel.presentation == .docked }
        if let dockScreen = WorkspaceWindowPlacement.dockScreen() {
            XCTAssertEqual(panel.frame, ProgramBoardOverlayController.dockedFrame(on: dockScreen))
        }
        waitUntil("closed into the notch") { !panel.isVisible }
    }

    private func waitUntil(_ label: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), "Timed out waiting until \(label)")
    }

    // MARK: RR-586 toggle exposure

    private typealias Exposure = WorkspaceToggleExposure
    private let ownPID: Int32 = 100
    private let panelBounds = CGRect(x: 100, y: 100, width: 1000, height: 600)

    private func window(
        _ number: Int, pid: Int32 = 200, layer: Int = 0, alpha: Double = 1, _ bounds: CGRect
    ) -> Exposure.ListedWindow {
        Exposure.ListedWindow(number: number, ownerPID: pid, layer: layer, alpha: alpha, bounds: bounds)
    }

    private func exposureAction(
        detached: Bool = true,
        miniaturized: Bool = false,
        onActiveSpace: Bool = true,
        fullScreen: Bool = false,
        appActive: Bool = false,
        keyOrMain: Bool = false,
        windows: [Exposure.ListedWindow]
    ) -> Exposure.Action {
        Exposure.action(
            isDetached: detached,
            isMiniaturized: miniaturized,
            isOnActiveSpace: onActiveSpace,
            isFullScreen: fullScreen,
            appIsActive: appActive,
            panelIsKeyOrMain: keyOrMain,
            panelNumber: 1,
            panelBounds: panelBounds,
            ownPID: ownPID,
            windows: windows
        )
    }

    func testExposedWithNoOverlapDocks() {
        let other = window(2, CGRect(x: 1200, y: 0, width: 300, height: 300))
        XCTAssertEqual(exposureAction(windows: [other, window(1, panelBounds)]), .dock)
    }

    func testCoveredByAHigherWindowRaises() {
        let cover = window(2, CGRect(x: 0, y: 0, width: 800, height: 500))
        XCTAssertEqual(exposureAction(windows: [cover, window(1, panelBounds)]), .raise)
    }

    func testOverlapByALowerWindowDocks() {
        let behind = window(2, CGRect(x: 0, y: 0, width: 2000, height: 1000))
        XCTAssertEqual(exposureAction(windows: [window(1, panelBounds), behind]), .dock)
    }

    func testMinimisedPanelRaises() {
        XCTAssertEqual(exposureAction(miniaturized: true, windows: []), .raise)
    }

    func testInactiveAppWithNoOverlapDocks() {
        XCTAssertEqual(
            exposureAction(appActive: false, keyOrMain: false, windows: [window(1, panelBounds)]),
            .dock
        )
    }

    func testActiveKeyPanelDocksEvenWithAnOverlappingWindowListed() {
        let cover = window(2, CGRect(x: 0, y: 0, width: 800, height: 500))
        XCTAssertEqual(
            exposureAction(appActive: true, keyOrMain: true, windows: [cover, window(1, panelBounds)]),
            .dock
        )
    }

    func testOwnDockAndSliverWindowsDoNotCover() {
        let windows = [
            window(2, pid: ownPID, CGRect(x: 0, y: 0, width: 2000, height: 1000)),
            window(3, layer: 20, CGRect(x: 0, y: 0, width: 2000, height: 1000)),
            window(4, alpha: 0, CGRect(x: 0, y: 0, width: 2000, height: 1000)),
            window(5, CGRect(x: 0, y: 0, width: 105, height: 105)),
            window(1, panelBounds),
        ]
        XCTAssertEqual(exposureAction(windows: windows), .dock)
    }

    func testPanelMissingFromTheOnScreenListOrOnAnotherSpaceRaises() {
        XCTAssertEqual(exposureAction(windows: []), .raise)
        XCTAssertEqual(exposureAction(onActiveSpace: false, windows: [window(1, panelBounds)]), .raise)
        XCTAssertEqual(exposureAction(fullScreen: true, windows: [window(1, panelBounds)]), .raise)
    }

    func testDockedPanelAlwaysDocks() {
        XCTAssertEqual(exposureAction(detached: false, windows: []), .dock)
    }
}
