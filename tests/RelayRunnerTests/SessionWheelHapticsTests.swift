import AppKit
import XCTest
@testable import relay_runner

final class SessionWheelHapticsTests: XCTestCase {
    private let geometry = SessionWheelGeometry.self

    func testHoverRequiresMovementAndDeduplicatesWithAnImmediateCooldown() {
        var time: TimeInterval = 1
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let haptics = SessionWheelHaptics(now: { time }, perform: { pulses.append($0) })
        haptics.reset(at: .zero)
        haptics.hover(.center, at: .zero)
        haptics.hover(.center, at: CGPoint(x: 3, y: 0))
        XCTAssertTrue(pulses.isEmpty, "Opening under the pointer must be silent")

        haptics.hover(.slot(0), at: CGPoint(x: 10, y: 0))
        haptics.hover(.slot(0), at: CGPoint(x: 20, y: 0))
        XCTAssertEqual(pulses, [.generic])
        time += 0.02
        haptics.hover(.slot(1), at: CGPoint(x: 30, y: 0))
        time += 1
        haptics.hover(.slot(1), at: CGPoint(x: 31, y: 0))
        XCTAssertEqual(pulses, [.generic], "A suppressed tick is never queued for later")
        haptics.hover(.action(slot: 1, index: 0), at: CGPoint(x: 40, y: 0))
        XCTAssertEqual(pulses, [.generic, .generic])

        time += 1
        haptics.hover(.action(slot: 1, index: 1), at: CGPoint(x: 40, y: 0))
        XCTAssertEqual(pulses.count, 2, "A changed target under a stationary pointer is silent")
        haptics.hover(.action(slot: 1, index: 1), at: CGPoint(x: 41, y: 0))
        XCTAssertEqual(pulses.count, 3)
        haptics.hover(nil, at: nil)
        time += 1
        haptics.hover(.action(slot: 1, index: 1), at: CGPoint(x: 41, y: 0))
        XCTAssertEqual(pulses.count, 4, "Re-entering a control is a new hover")
    }

    func testPreferenceAppliesImmediatelyToHoverAndActions() {
        var time: TimeInterval = 1
        var enabled = false
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let haptics = SessionWheelHaptics(now: { time }, perform: { pulses.append($0) })
        haptics.isEnabled = { enabled }
        haptics.hover(.slot(0), at: .zero)
        haptics.activate()
        XCTAssertTrue(pulses.isEmpty)

        enabled = true
        haptics.activate()
        XCTAssertEqual(pulses, [.generic], "An accepted action is not throttled by hover")
        time += 0.02
        haptics.hover(.slot(1), at: CGPoint(x: 1, y: 0))
        XCTAssertEqual(pulses, [.generic], "Do not echo a hover immediately after activation")
        time += 1
        haptics.hover(.center, at: CGPoint(x: 2, y: 0))
        XCTAssertEqual(pulses, [.generic, .generic])
        enabled = false
        haptics.activate()
        time += 1
        haptics.hover(.slot(2), at: CGPoint(x: 3, y: 0))
        XCTAssertEqual(pulses.count, 2)
    }

    func testOnlyEnabledVisibleControlsResolveAsTargets() {
        let model = SessionWheelModel()
        let session = geometry.sessionSlots[0]
        let noteTaker = SessionWheelShortcut.noteTaker.rawValue
        let settings = SessionWheelShortcut.settings.rawValue
        func target(slot: Int, radius: CGFloat = 119, offset: CGFloat = 0) -> SessionWheelHaptics.Target? {
            let point = geometry.position(slot: slot, radius: radius, offset: offset)
            model.hover(at: point)
            return SessionWheelHaptics.target(at: point, model: model)
        }
        // The session slot and the three shortcuts are all targets.
        for slot in 0..<geometry.slotCount {
            XCTAssertEqual(target(slot: slot), .slot(slot))
        }
        XCTAssertEqual(SessionWheelHaptics.target(at: geometry.center, model: model), .center)
        XCTAssertNil(target(slot: session, radius: geometry.segmentInnerRadius - 2))
        XCTAssertNil(target(slot: session, offset: geometry.sliceAngle / 2), "Between wedges")

        // RR-521: the four agents are targets with no session running; a start
        // is silent while another is starting, and switching never is.
        _ = target(slot: session)
        func agent(_ index: Int) -> SessionWheelHaptics.Target? {
            let arc = geometry.sessionItemArc(index)
            return target(slot: session, radius: geometry.actionRadius, offset: arc.start + arc.width / 2)
        }
        for index in 0..<4 {
            XCTAssertEqual(agent(index), .action(slot: session, index: index))
        }
        model.startUnavailableReason = "Agent starting"
        XCTAssertNil(agent(0))
        model.refresh(sessions: [.init(id: "a", name: "A")])
        model.runningAgents = [.puck]
        model.activeAgent = .puck
        XCTAssertEqual(agent(0), .action(slot: session, index: 0), "Switching to a running agent is always a target")
        XCTAssertNil(agent(1))
        model.startUnavailableReason = nil
        XCTAssertEqual(agent(1), .action(slot: session, index: 1))
        XCTAssertNil(target(slot: session, radius: geometry.wheelRadius + 4), "The radial gap is silent")

        for phase in [MeetingNoteCoordinatorPhase.idle, .recording, .paused, .transcribing] {
            model.notePhase = phase
            _ = target(slot: noteTaker)
            for action in SessionWheelNoteAction.allCases {
                let resolved = target(slot: noteTaker, radius: geometry.actionRadius,
                                      offset: geometry.actionOffset(action.rawValue))
                XCTAssertEqual(resolved, action.isEnabled(for: phase) ? .action(slot: noteTaker, index: action.rawValue) : nil)
            }
        }

        _ = target(slot: settings)
        for index in 0..<5 {
            XCTAssertEqual(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(index, subdivisions: 6)),
                           .action(slot: settings, index: index), "Each choice of the voice input switch is a target")
        }
        // RR-645: Remote mode is silent with no phone connected.
        XCTAssertNil(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(5, subdivisions: 6)))
        model.remoteMode = .off
        XCTAssertEqual(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(5, subdivisions: 6)),
                       .action(slot: settings, index: 5))
        model.keepAwake = .enabling
        XCTAssertNil(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(3, subdivisions: 6)))
        XCTAssertEqual(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(4, subdivisions: 6)),
                       .action(slot: settings, index: 4), "Auto-play is independent of Keep Awake approval")
        // RR-662: silent while a choice is pending or not offered.
        model.voiceInput = SessionWheelVoiceInput(pending: .trueWhisper,
                                                  availability: [.trueWhisper: .downloading, .both: .notOffered])
        for (index, expected) in [(0, true), (1, false), (2, false)] {
            XCTAssertEqual(target(slot: settings, radius: geometry.actionRadius, offset: geometry.actionOffset(index, subdivisions: 6)),
                           expected ? .action(slot: settings, index: index) : nil)
        }

        XCTAssertEqual(target(slot: session), .slot(session))
        XCTAssertEqual(target(slot: SessionWheelShortcut.workspace.rawValue), .slot(SessionWheelShortcut.workspace.rawValue),
                       "Workspace stays a target while a session runs")
        model.refresh(sessions: [])
        model.startUnavailableReason = "Agent starting"
        XCTAssertEqual(target(slot: session), .slot(session), "The session slot only opens the terminal, so it is always a target")
    }

    @MainActor
    func testControllerConfirmsOnlyAcceptedActionsAndNeverRefreshOrDismissal() {
        _ = NSApplication.shared
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let controller = SessionWheelController(haptics: .init(perform: { pulses.append($0) }))
        defer { controller.dismiss() }
        var accepted = false
        var live: [SessionWheelSession] = []
        controller.agentAction = { _ in
            if accepted { live = [.init(id: "a", name: "A")] }
            return accepted
        }
        controller.noteAction = { _ in accepted }
        controller.openShortcut = { _ in }
        controller.openTerminal = {}
        controller.refresh = { model in
            model.refresh(sessions: live)
            model.runningAgents = live.isEmpty ? [] : [.puck]
        }
        controller.toggle()
        XCTAssertTrue(pulses.isEmpty)
        controller.refresh?(controller.model)
        controller.performAgentAction(.start(.puck)) // Rejected launch.
        XCTAssertTrue(pulses.isEmpty)
        let terminal = SessionWheelGeometry.sessionSlots[0]
        controller.selectSlot(terminal, fromPointer: false) // Opens the terminal.
        XCTAssertEqual(pulses, [.generic])
        controller.model.startUnavailableReason = "Agent starting"
        controller.performAgentAction(.start(.puck)) // Disabled.
        controller.model.startUnavailableReason = nil
        controller.performNoteAction(.pause) // Disabled.
        controller.performNoteAction(.recording) // Rejected.
        XCTAssertEqual(pulses.count, 1)
        accepted = true
        controller.performAgentAction(.start(.puck)) // Accepted launch.
        controller.performNoteAction(.recording)
        controller.selectSlot(terminal, fromPointer: false) // Opens the terminal.
        controller.selectSlot(SessionWheelShortcut.noteTaker.rawValue, fromPointer: false) // Notetaker shortcut.
        XCTAssertEqual(pulses, Array(repeating: .generic, count: 5))
        XCTAssertTrue(controller.isVisible)
        controller.refresh?(controller.model)
        controller.selectCenter() // Closes the wheel.
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(pulses, Array(repeating: .generic, count: 6))
        controller.hoverFeedback(at: geometry.center, target: .center)
        controller.performNoteAction(.recording)
        controller.selectCenter()
        XCTAssertEqual(pulses.count, 6)
        controller.toggle()
        XCTAssertEqual(pulses.count, 6, "Reopening a closing wheel does not pulse")
    }
}
