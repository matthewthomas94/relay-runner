import AppKit
import Observation
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-622: the Mac app audit fixes that can be checked without a window.
final class MacAppAuditFixTests: XCTestCase {

    // MARK: - Shell output drain (item 3)

    func testRunShellReturnsWhenABackgroundChildKeepsThePipesOpen() throws {
        // The child inherits stdout and outlives the shell, so the pipe
        // never reaches end of file inside the drain timeout.
        let started = Date()
        let result = try XCTUnwrap(ProcessManager.runShell(
            "sleep 4 & echo ready",
            timeout: 5,
            drainTimeout: 0.3
        ))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "The drain wait must be bounded")
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "ready")
    }

    func testRunShellStillCollectsAllOutputWhenThePipesClose() throws {
        let result = try XCTUnwrap(ProcessManager.runShell(
            "printf out; printf err >&2; exit 3",
            timeout: 5
        ))
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(result.stdout, "out")
        XCTAssertEqual(result.stderr, "err")
    }

    // MARK: - Git availability (item 4)

    func testGitAvailabilityAnswersFromTheCacheAndChecksOffTheCallingThread() {
        let cache = RelayGit.AvailabilityCache()
        let queue = DispatchQueue(label: "rr622.git-availability")
        queue.suspend()
        var checks = 0

        // Nothing is known yet: the answer is yes, and it did not wait for
        // the check, which is still parked on the suspended queue.
        XCTAssertTrue(cache.value(check: { checks += 1; return false }, queue: queue))
        XCTAssertTrue(cache.value(check: { checks += 1; return false }, queue: queue))
        XCTAssertEqual(checks, 0)

        queue.resume()
        queue.sync {}
        XCTAssertEqual(checks, 1, "A second check never starts while one is running")
        XCTAssertFalse(cache.value(check: { true }, queue: queue))
        queue.sync {}
        XCTAssertTrue(cache.value(check: { true }, queue: queue))
        queue.sync {}
    }

    func testGitAvailabilityUsesTheLaunchResultWithoutProbing() {
        let cache = RelayGit.AvailabilityCache()
        let queue = DispatchQueue(label: "rr622.git-availability.recorded")
        queue.suspend()
        cache.record(false)
        XCTAssertFalse(cache.value(check: { true }, queue: queue))
        queue.resume()
        queue.sync {}
    }

    // MARK: - Workspace redraws (item 6)

    func testAnUnchangedWorkspaceContextNotifiesNoObserver() {
        let workspace = WorkspaceViewModel()
        workspace.setContext(isGeneral: false, path: "/repo/project")

        let notified = Flag()
        withObservationTracking {
            _ = workspace.isGeneralContext
            _ = workspace.contextPath
        } onChange: {
            notified.value = true
        }
        for _ in 0..<10 {
            workspace.setContext(isGeneral: false, path: "/repo/project")
        }
        XCTAssertFalse(notified.value, "Polling the same context must not redraw the Workspace")

        workspace.setContext(isGeneral: true, path: nil)
        XCTAssertTrue(notified.value)
        XCTAssertTrue(workspace.isGeneralContext)
        XCTAssertNil(workspace.contextPath)
    }

    // MARK: - Idle timers and polling (item 7)

    func testTheSpeechPollRunsOnlyWhileSomethingNeedsIt() {
        XCTAssertFalse(AppState.sttPollRunsContinuously(
            hasActiveSession: false, isRecording: false, sessionPromptShown: false, onboardingActive: false
        ))
        XCTAssertTrue(AppState.sttPollRunsContinuously(
            hasActiveSession: true, isRecording: false, sessionPromptShown: false, onboardingActive: false
        ))
        XCTAssertTrue(AppState.sttPollRunsContinuously(
            hasActiveSession: false, isRecording: true, sessionPromptShown: false, onboardingActive: false
        ))
        XCTAssertTrue(AppState.sttPollRunsContinuously(
            hasActiveSession: false, isRecording: false, sessionPromptShown: true, onboardingActive: false
        ))
        XCTAssertTrue(AppState.sttPollRunsContinuously(
            hasActiveSession: false, isRecording: false, sessionPromptShown: false, onboardingActive: true
        ))
    }

    func testThePermissionsRuntimeCheckIsSpacedOutAndNeverOverlaps() {
        let last = Date(timeIntervalSinceReferenceDate: 1_000)
        let interval = PermissionsSettingsTab.runtimeCheckInterval
        XCTAssertGreaterThan(interval, 1, "The check used to spawn pgrep every second")
        XCTAssertFalse(PermissionsSettingsTab.runtimeCheckIsDue(
            inFlight: false, lastCheck: last, now: last.addingTimeInterval(interval - 0.5)
        ))
        XCTAssertTrue(PermissionsSettingsTab.runtimeCheckIsDue(
            inFlight: false, lastCheck: last, now: last.addingTimeInterval(interval)
        ))
        XCTAssertFalse(PermissionsSettingsTab.runtimeCheckIsDue(
            inFlight: true, lastCheck: last, now: last.addingTimeInterval(interval * 10)
        ))
    }

    func testThePerimeterGlowNoLongerPollsItsStateOnATimer() throws {
        let source = try Self.source("Sources/relay-runner/Overlay/PerimeterOverlay.swift")
        XCTAssertFalse(source.contains("stateTimer"))
        XCTAssertFalse(source.contains("Timer.scheduledTimer"))
        XCTAssertTrue(source.contains("withObservationTracking"))
    }

    // MARK: - Reduce Motion glow (item 8)

    func testReduceMotionGlowHasNoMovingDotsAndNoPulse() {
        for pulsing in [false, true] {
            let motion = PerimeterParticleField.motion(pulsing: pulsing, reduceMotion: true)
            XCTAssertFalse(motion.animatesDots)
            XCTAssertFalse(motion.pulses)
            XCTAssertGreaterThan(motion.brightness, 0, "The glow still shows, as a static one")
        }
        let moving = PerimeterParticleField.motion(pulsing: true, reduceMotion: false)
        XCTAssertTrue(moving.animatesDots)
        XCTAssertTrue(moving.pulses)
        XCTAssertFalse(PerimeterParticleField.motion(pulsing: false, reduceMotion: false).pulses)
    }

    // MARK: - Session wheel submenus (item 11)

    func testSubmenuControlsTakeClicksAsSoonAsTheyShowUnderThePointer() {
        // 0.6 is well inside the spring's travel: the controls are visible
        // but the spring has about 0.2 s left to run.
        let opening = SessionWheelSubmenuPresentation(progress: 0.6)
        XCTAssertGreaterThan(opening.controlsOpacity, 0)
        XCTAssertTrue(opening.controlsTakeClicks(pointerOnRing: true))
        XCTAssertFalse(opening.controlsTakeClicks(pointerOnRing: false),
                       "Over the disc a click still belongs to the tile above")

        let hidden = SessionWheelSubmenuPresentation(progress: 0.2)
        XCTAssertEqual(hidden.controlsOpacity, 0)
        XCTAssertFalse(hidden.controlsTakeClicks(pointerOnRing: true))

        XCTAssertTrue(SessionWheelSubmenuPresentation(progress: 0.95).controlsTakeClicks(pointerOnRing: false))
        XCTAssertTrue(
            SessionWheelSubmenuPresentation(progress: 0.1, reduceMotion: true).controlsTakeClicks(pointerOnRing: false)
        )
    }

    // MARK: - Copied feedback (item 13)

    func testCopyButtonsSayCopiedBriefly() throws {
        XCTAssertEqual(ProgramCopyActionButton.label(title: "Copy note", copied: false), "Copy note")
        XCTAssertEqual(ProgramCopyActionButton.label(title: "Copy note", copied: true), "Copied")
        XCTAssertEqual(ProgramCopyActionButton.label(title: "Copy transcript", copied: true), "Copied")
        XCTAssertGreaterThan(ProgramCopyActionButton.copiedDuration, 0.5)
        XCTAssertLessThan(ProgramCopyActionButton.copiedDuration, 3)

        let source = try Self.source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        XCTAssertTrue(source.contains("icon: .copy, title: \"Copy note\","))
        XCTAssertTrue(source.contains("icon: .fileText, title: \"Copy transcript\","))
        XCTAssertEqual(source.components(separatedBy: "ProgramCopyActionButton(\n").count - 1, 2)
    }

    // MARK: - Keyboard focus (items 10, 16, 17)

    func testTheFocusRingShowsForKeyboardFocusOnly() {
        typealias Ring = KeyboardFocusRing<Rectangle>
        XCTAssertTrue(Ring.shows(focused: true, event: .keyDown))
        XCTAssertFalse(Ring.shows(focused: true, event: .leftMouseDown), "A clicked control keeps its look")
        XCTAssertFalse(Ring.shows(focused: true, event: nil))
        XCTAssertFalse(Ring.shows(focused: false, event: .keyDown))
    }

    func testWorkspaceControlsDrawTheKeyboardFocusRing() throws {
        let shell = try Self.source("Sources/relay-runner/Board/WorkspaceOverlayShell.swift")
        let tab = try Self.section(of: shell, from: "struct WorkspaceNavigationButton: View", to: "\n}\n")
        XCTAssertTrue(tab.contains(".keyboardFocusRing("), "Workspace tabs")

        let board = try Self.source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        for (name, anchor) in [
            ("project rows", "private struct ProgramProjectCard: View"),
            ("Add project", "private struct ProgramAddProjectMenu: View"),
            ("Start and End session", "struct ProgramSessionPrimaryButton: View"),
            ("ticket cards", "private struct DraggableProgramWorkCard: View"),
        ] {
            let section = try Self.section(of: board, from: anchor, to: "\n}\n")
            XCTAssertTrue(section.contains(".keyboardFocusRing("), name)
        }
    }

    func testTicketCardsAreButtonsForTheKeyboardAndVoiceOver() throws {
        let board = try Self.source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let card = try Self.section(of: board, from: "private struct DraggableProgramWorkCard: View", to: "\n}\n")
        XCTAssertTrue(card.contains(".focusable(interactions: .activate)"))
        XCTAssertTrue(card.contains(".onKeyPress(.return) { onSelect(); return .handled }"))
        XCTAssertTrue(card.contains(".onKeyPress(.space) { onSelect(); return .handled }"))
        XCTAssertTrue(card.contains(".accessibilityLabel(item.programCardAccessibilityLabel)"))
        XCTAssertTrue(card.contains(".isButton"))
        XCTAssertTrue(card.contains(".accessibilityAction(.default, onSelect)"))
    }

    func testSettingsSidebarAnimatesPointerClicksButNotArrowKeys() throws {
        let source = try Self.source("Sources/relay-runner/Settings/SettingsWindow.swift")
        // The page animates on its own trigger, which only a click moves.
        XCTAssertTrue(source.contains("SettingsCategorySidebar(selection: $selectedCategory, onClick: selectCategoryAnimated)"))
        XCTAssertTrue(source.contains("value: pageTransitionID"))
        let animated = try Self.section(of: source, from: "func selectCategoryAnimated(", to: "\n    }\n")
        XCTAssertTrue(animated.contains("pageTransitionID"))
    }

    // MARK: - Copy (item 19)

    func testSettingsButtonsUseSentenceCaseAndOneSpellingOfAutoplay() throws {
        let remote = try Self.source("Sources/relay-runner/Settings/RelayRemoteSettingsTab.swift")
        XCTAssertFalse(remote.contains("Check Again"))
        XCTAssertTrue(remote.contains("Check again"))

        let takes = try Self.source("Sources/relay-runner/Settings/TrueWhisperSettingsSection.swift")
        XCTAssertFalse(takes.contains("Clear All Takes"))

        for path in [
            "Sources/relay-runner/Settings/AwarenessSettingsTab.swift",
            "Sources/relay-runner/Board/SessionWheelModel.swift",
            "Sources/relay-runner/Board/SessionWheelController.swift",
            "Sources/relay-runner/Board/SessionWheelView.swift",
        ] {
            let source = try Self.source(path)
            for spelling in ["Auto-play", "auto-play", "Auto play", "auto play"] {
                XCTAssertFalse(source.contains(spelling), "\(path) spells Autoplay as \(spelling)")
            }
        }

        let board = try Self.source("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        XCTAssertFalse(board.contains("Add Existing Project"))
    }

    // MARK: - Helpers

    private final class Flag: @unchecked Sendable {
        var value = false
    }

    private static func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// The text from `start` up to the first `end` after it.
    private static func section(of source: String, from start: String, to end: String) throws -> String {
        let startRange = try XCTUnwrap(source.range(of: start), "Missing \(start)")
        let endRange = try XCTUnwrap(
            source.range(of: end, range: startRange.upperBound..<source.endIndex),
            "Missing the end of \(start)"
        )
        return String(source[startRange.lowerBound..<endRange.upperBound])
    }
}
