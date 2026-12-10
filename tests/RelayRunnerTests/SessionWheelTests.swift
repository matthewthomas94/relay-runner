import SwiftUI
import XCTest
@testable import relay_runner

final class SessionWheelTests: XCTestCase {
    private let geometry = SessionWheelGeometry.self
    private func makeController() -> SessionWheelController {
        SessionWheelController(haptics: .init(perform: { _ in }))
    }
    private func session(_ id: String) -> SessionWheelSession { .init(id: id, name: id) }
    private let agents = SessionAgent.allCases
    private var bounds: CGRect { CGRect(origin: .zero, size: CGSize(width: geometry.diameter, height: geometry.diameter)) }
    /// RR-614: the Terminal session slot, centred at the top since RR-629.
    private var sessionSlot: Int { geometry.sessionSlots[0] }
    private func itemPoint(_ index: Int) -> CGPoint {
        let arc = geometry.sessionItemArc(index)
        return geometry.position(slot: sessionSlot, radius: geometry.actionRadius, offset: arc.start + arc.width / 2)
    }
    private func labelPoint(_ index: Int) -> CGPoint {
        geometry.sessionAgentLayout(index, label: agents[index].name).label.point
    }
    /// RR-521: Puck active, Isabella and George running, Sky stopped, as in the mockup.
    private func mockupAgents(_ model: SessionWheelModel) {
        model.runningAgents = [.puck, .isabella, .george]
        model.activeAgent = .puck
    }
    private func openSessionSubmenu(_ model: SessionWheelModel) {
        model.hover(at: geometry.position(slot: sessionSlot, radius: 119))
    }

    func testTheOneSessionSlotSurvivesRefreshAndIsReusedOnceEmpty() {
        let model = SessionWheelModel()
        model.refresh(sessions: [session("a"), session("b")])
        model.hover(at: geometry.position(slot: sessionSlot, radius: 119))
        model.refresh(sessions: [session("a")])
        XCTAssertEqual(model.slots[sessionSlot]?.id, "a")
        XCTAssertEqual(model.hoveredSession?.id, "a")
        model.refresh(sessions: [])
        XCTAssertNil(model.slots[sessionSlot])
        XCTAssertNil(model.hoveredSession)
        model.refresh(sessions: [session("c")])
        XCTAssertEqual(model.slots[sessionSlot]?.id, "c")
        XCTAssertEqual(model.slots.count, 5)
        XCTAssertEqual(model.slots.compactMap { $0 }.count, 1, "Only one session slot")
    }

    /// RR-521: every agent's segment is reachable across the radial gap, with
    /// or without a session running. RR-613: the whole segment is one target,
    /// its name's action, from one edge to the other.
    func testEveryAgentSegmentIsReachableAcrossTheRadialGap() {
        for running in [false, true] {
            let model = SessionWheelModel()
            if running {
                model.refresh(sessions: [session("pm")])
                mockupAgents(model)
            }
            openSessionSubmenu(model)
            XCTAssertEqual(model.hoveredSlot, sessionSlot)
            XCTAssertEqual(model.submenuSlot, sessionSlot, "The submenu opens whether or not a session runs")
            model.hover(at: geometry.position(slot: sessionSlot, radius: (geometry.wheelRadius + geometry.actionInnerRadius) / 2))
            XCTAssertEqual(model.submenuSlot, sessionSlot)
            XCTAssertNil(model.hoveredSessionItem)
            let items = model.sessionItems
            XCTAssertEqual(items.count, 4)
            for (index, item) in items.enumerated() {
                let arc = geometry.sessionItemArc(index)
                let shape = SessionWheelSector(slot: sessionSlot, innerRadius: geometry.actionInnerRadius,
                                               outerRadius: geometry.actionOuterRadius,
                                               arcStart: arc.start, arcWidth: arc.width)
                let edge = (geometry.segmentGap / 2 + 2) / geometry.actionRadius
                for offset in [arc.start + edge, arc.start + arc.width / 2, arc.start + arc.width - edge] {
                    for radius in [geometry.actionInnerRadius + 4, geometry.actionRadius, geometry.actionOuterRadius - 4] {
                        let point = geometry.position(slot: sessionSlot, radius: radius, offset: offset)
                        model.hover(at: point)
                        XCTAssertEqual(model.hoveredSlot, sessionSlot, "item \(index)")
                        XCTAssertEqual(model.hoveredSessionItem, item, "item \(index)")
                        XCTAssertEqual(model.hoveredAgentAction, item.labelAction, "One action per segment, item \(index)")
                        XCTAssertEqual(model.hoverDescriptor(at: point), model.caption(for: item.labelAction))
                        XCTAssertTrue(geometry.contains(point, submenuSlot: sessionSlot))
                    }
                }
                let point = labelPoint(index)
                XCTAssertTrue(shape.path(in: bounds).contains(point))
            }
        }
    }

    /// The four segments share one arc, centred on the session's cell. RR-613:
    /// each segment fits its name and padding only, so the ring is narrower
    /// than when it also held a plus or X, and it never spills past the
    /// Terminal cell into Workspace or Notetaker.
    func testSessionSubmenuArcFitsTheFullNames() {
        XCTAssertEqual(geometry.sessionItemCount, 4)
        let span = geometry.sessionSubmenuArc
        XCTAssertGreaterThanOrEqual(span, geometry.sliceAngle - 0.0001, "Never narrower than the session's cell")
        let longest = agents.map { geometry.trackedLetters($0.name).width }.max() ?? 0
        let segment = longest + 2 * geometry.agentContentPadding + geometry.segmentGap
        XCTAssertEqual(span, max(geometry.sliceAngle, 4 * segment / geometry.actionRadius), accuracy: 0.0001)
        // The cells held the name, a 20-point plus or X and three paddings before RR-613.
        let previousSegment = longest + 20 + 3 * geometry.agentContentPadding + geometry.segmentGap
        XCTAssertLessThan(span / 4 * geometry.actionRadius, previousSegment, "Cells are narrower than before")
        let first = geometry.sessionItemArc(0)
        let last = geometry.sessionItemArc(3)
        XCTAssertEqual(first.start, -span / 2, accuracy: 0.0001)
        XCTAssertEqual(last.start + last.width, span / 2, accuracy: 0.0001)
        for index in 0..<4 {
            XCTAssertEqual(geometry.sessionItemArc(index).width, span / 4, accuracy: 0.0001)
            XCTAssertEqual(geometry.sessionItem(at: itemPoint(index)), index)
            // Each name fits inside its segment with its padding either side.
            let arcLength = geometry.sessionItemArc(index).width * geometry.actionRadius
            let needed = geometry.trackedLetters(agents[index].name).width
                + 2 * geometry.agentContentPadding + geometry.segmentGap
            XCTAssertGreaterThanOrEqual(arcLength, needed - 0.0001, agents[index].name)
        }
        for slot in 0..<geometry.slotCount where slot != sessionSlot {
            let point = geometry.position(slot: slot, radius: geometry.actionRadius)
            XCTAssertNil(geometry.sessionItem(at: point), "Slot \(slot)")
            XCTAssertFalse(geometry.contains(point, submenuSlot: sessionSlot))
        }
        // The whole arc belongs to the session submenu, centred on the Terminal cell.
        let edge = geometry.position(slot: sessionSlot, radius: geometry.actionRadius, offset: span / 2 - 0.02)
        XCTAssertEqual(geometry.submenuSlot(at: edge) { $0 == sessionSlot }, sessionSlot)
        XCTAssertTrue(geometry.contains(edge, submenuSlot: sessionSlot))
        XCTAssertEqual(geometry.sessionArcOffset(at: geometry.position(slot: sessionSlot, radius: geometry.actionRadius)),
                       0, accuracy: 0.0001)
    }

    func testWheelAndSubmenuGapsAreInsideTheClickArea() {
        XCTAssertTrue(geometry.contains(geometry.center))
        for slot in 0..<geometry.slotCount {
            let segmentGap = geometry.position(slot: slot, radius: 120, offset: geometry.sliceAngle / 2)
            XCTAssertTrue(geometry.contains(segmentGap))
            XCTAssertTrue(geometry.contains(geometry.position(slot: slot, radius: geometry.hubRadius + 4)))
            XCTAssertTrue(geometry.contains(geometry.position(slot: slot, radius: geometry.wheelRadius - 4)))

            for radius in [geometry.wheelRadius + 4, geometry.actionRadius, geometry.actionOuterRadius + 4] {
                let point = geometry.position(slot: slot, radius: radius)
                XCTAssertTrue(geometry.contains(point, submenuSlot: slot))
                XCTAssertFalse(geometry.contains(point), "An absent submenu is outside the wheel")
                XCTAssertFalse(geometry.contains(point, submenuSlot: (slot + 1) % geometry.slotCount))
            }
            let outside = geometry.position(slot: slot, radius: geometry.actionOuterRadius + geometry.segmentGap + 1)
            XCTAssertFalse(geometry.contains(outside, submenuSlot: slot))
        }
    }

    /// RR-629: five equal segments, clockwise: Terminal centred at the top,
    /// Settings, Notetaker, Digests beside it, then Workspace. History is gone.
    func testRootHasFiveSegmentsWithDigestsBesideNotetaker() {
        let model = SessionWheelModel()
        XCTAssertEqual(geometry.slotCount, 5)
        XCTAssertEqual(geometry.sessionSlots, [0])
        XCTAssertEqual(geometry.sliceAngle, 2 * .pi / 5, accuracy: 0.0001)
        XCTAssertEqual((0..<5).filter { model.shortcut(at: $0) == nil }, [0])
        XCTAssertEqual((1..<5).compactMap { model.shortcut(at: $0) }, [.settings, .noteTaker, .digests, .workspace])
        XCTAssertEqual(SessionWheelShortcut.allCases.count, 4)
        XCTAssertFalse(SessionWheelShortcut.allCases.map(\.title).contains("History"))
        XCTAssertEqual(abs(SessionWheelShortcut.digests.rawValue - SessionWheelShortcut.noteTaker.rawValue), 1,
                       "Digests is beside Notetaker")
        XCTAssertEqual(geometry.rotation, 0, accuracy: 0.0001)
        let positions = (0..<5).map { geometry.position(slot: $0, radius: 119) }
        // Terminal straight up; then each slice 72° further round.
        for slot in 0..<5 {
            let angle = CGFloat(slot) * 2 * .pi / 5
            XCTAssertEqual(positions[slot].x, geometry.center.x + sin(angle) * 119, accuracy: 0.0001, "slot \(slot)")
            XCTAssertEqual(positions[slot].y, geometry.center.y - cos(angle) * 119, accuracy: 0.0001, "slot \(slot)")
        }
        XCTAssertEqual(positions[0].x, geometry.center.x, accuracy: 0.0001, "Terminal at the top")
        XCTAssertTrue(positions[1].x > geometry.center.x && positions[1].y < geometry.center.y, "Settings upper right")
        XCTAssertTrue(positions[2].x > geometry.center.x && positions[2].y > geometry.center.y, "Notetaker lower right")
        XCTAssertTrue(positions[3].x < geometry.center.x && positions[3].y > geometry.center.y, "Digests lower left")
        XCTAssertTrue(positions[4].x < geometry.center.x && positions[4].y < geometry.center.y, "Workspace upper left")
        XCTAssertEqual(SessionWheelShortcut.workspace.title, "Workspace")
        XCTAssertEqual(SessionWheelShortcut.settings.title, "Settings")
        XCTAssertEqual(SessionWheelShortcut.noteTaker.title, "Notetaker")
        XCTAssertEqual(SessionWheelShortcut.digests.title, "Digests")
        XCTAssertEqual(SessionWheelShortcut.digests.symbol, .mic, "A podcast is a microphone")
        XCTAssertEqual(SessionWheelShortcut.noteTaker.symbol, .circle, "Notetaker is a record button")
        XCTAssertEqual(SessionWheelShortcut.digests.hoverAction, "Open digests tab")
        XCTAssertEqual(SessionWheelSessionSlot.title, "Terminal")
        XCTAssertEqual(SessionWheelSessionSlot.symbol, .squareTerminal)
        XCTAssertEqual(SessionWheelIntensity.slot, 1)
        model.refresh(sessions: [session("a")])
        XCTAssertEqual(model.slots[0]?.id, "a")
        XCTAssertTrue([1, 2, 3, 4].allSatisfy { model.slots[$0] == nil })
    }

    /// RR-613: every slice is hit, hovered and named where it is drawn, and
    /// nowhere else; its centre and both sides of it, at every radius.
    func testEachSliceIsHitWhereItIsDrawn() {
        let names = ["Open terminal tab", "Open settings tab", "Open notetaker tab", "Open digests tab",
                     "Open workspace tab"]
        for slot in 0..<geometry.slotCount {
            let shape = SessionWheelSector(slot: slot, innerRadius: geometry.segmentInnerRadius,
                                           outerRadius: geometry.segmentOuterRadius).path(in: bounds)
            let edge = (geometry.segmentGap / 2 + 3) / geometry.segmentInnerRadius
            for offset in [-geometry.sliceAngle / 2 + edge, 0, geometry.sliceAngle / 2 - edge] {
                for radius in [geometry.segmentInnerRadius + 4, 119, geometry.segmentOuterRadius - 4] {
                    let point = geometry.position(slot: slot, radius: radius, offset: offset)
                    XCTAssertEqual(geometry.slot(at: point), slot, "slot \(slot), offset \(offset), radius \(radius)")
                    XCTAssertTrue(shape.contains(point), "slot \(slot), offset \(offset), radius \(radius)")
                    for other in 0..<geometry.slotCount where other != slot {
                        XCTAssertFalse(SessionWheelSector(slot: other, innerRadius: geometry.segmentInnerRadius,
                                                          outerRadius: geometry.segmentOuterRadius)
                            .path(in: bounds).contains(point), "slot \(other) overlaps slot \(slot)")
                    }
                    let model = SessionWheelModel()
                    model.hover(at: point)
                    XCTAssertEqual(model.hoveredSlot, slot)
                    XCTAssertEqual(model.hoverDescriptor(at: point), names[slot])
                    XCTAssertEqual(SessionWheelHaptics.target(at: point, model: model), .slot(slot))
                }
            }
        }
    }

    /// RR-615: hit testing in plain screen terms. RR-629: each of the five
    /// slices owns its centre line and both sides of it up to the gaps either
    /// side, the first of them 36° anticlockwise of straight up.
    func testEachSliceIsHitAtItsCentreAndNearBothEdges() {
        let names = ["Open terminal tab", "Open settings tab", "Open notetaker tab", "Open digests tab",
                     "Open workspace tab"]
        // Screen angles clockwise from straight up: each slice's anticlockwise edge.
        let slice = 2 * CGFloat.pi / 5
        let edges: [CGFloat] = (0..<5).map { CGFloat($0) * slice - slice / 2 }
        let near = (geometry.segmentGap / 2 + 3) / geometry.segmentInnerRadius
        for (slot, edge) in edges.enumerated() {
            for angle in [edge + near, edge + slice / 2, edge + slice - near] {
                for radius in [geometry.segmentInnerRadius + 4, 119, geometry.segmentOuterRadius - 4] {
                    let point = CGPoint(x: geometry.center.x + sin(angle) * radius,
                                        y: geometry.center.y - cos(angle) * radius)
                    XCTAssertEqual(geometry.slot(at: point), slot, "slot \(slot), angle \(angle), radius \(radius)")
                    let model = SessionWheelModel()
                    model.hover(at: point)
                    XCTAssertEqual(model.hoveredSlot, slot)
                    XCTAssertEqual(model.hoverDescriptor(at: point), names[slot])
                    XCTAssertEqual(SessionWheelHaptics.target(at: point, model: model), .slot(slot),
                                   "slot \(slot), angle \(angle), radius \(radius)")
                }
            }
            // The gap is inside the wheel but on no tile.
            let gap = CGPoint(x: geometry.center.x + sin(edge) * 119, y: geometry.center.y - cos(edge) * 119)
            XCTAssertTrue(geometry.contains(gap))
            for other in 0..<geometry.slotCount {
                XCTAssertFalse(SessionWheelSector(slot: other, innerRadius: geometry.segmentInnerRadius,
                                                  outerRadius: geometry.segmentOuterRadius)
                    .path(in: bounds).contains(gap), "The gap at \(edge) is clear of slot \(other)")
            }
        }
    }

    /// RR-521: with no session running the submenu still lists the four
    /// agents in order, none running, and there is no Add control.
    func testWithNoSessionTheSubmenuIsTheFourAgentsNoneRunning() {
        let model = SessionWheelModel()
        XCTAssertEqual(model.sessionItems.map(\.agent), [.puck, .isabella, .george, .sky])
        XCTAssertTrue(model.sessionItems.allSatisfy { !$0.isRunning && !$0.isActive })
        XCTAssertTrue(model.sessionItems.allSatisfy { $0.labelAction == .start($0.agent) })
        model.refresh(sessions: [session("a")])
        mockupAgents(model)
        XCTAssertEqual(model.sessionItems.map(\.agent), [.puck, .isabella, .george, .sky], "The order never changes")
        model.refresh(sessions: [])
        model.runningAgents = []
        XCTAssertEqual(model.sessionItems.count, 4)
    }

    func testOnlyARunningAgentShimmersForAttention() {
        let model = SessionWheelModel()
        model.runningAgents = [.puck, .isabella]
        model.activeAgent = .puck
        model.attentionAgents = [.isabella, .sky]
        XCTAssertEqual(model.sessionItems.filter(\.needsAttention).map(\.agent), [.isabella])
    }

    /// The segments are labelled with each agent's full name, in sentence case.
    func testAgentSegmentsUseTheFullNames() {
        XCTAssertEqual(SessionWheelModel().sessionItems.map(\.label), ["Puck", "Isabella", "George", "Sky"])
        XCTAssertEqual(SessionWheelModel().sessionItems.map(\.name), ["Puck", "Isabella", "George", "Sky"])
    }

    /// RR-613: a running agent's segment switches to it and a stopped one's
    /// starts it; nothing on the wheel stops an agent. Only a running agent
    /// can be active.
    func testRunningAgentsSwitchAndStoppedOnesStart() {
        let model = SessionWheelModel()
        model.refresh(sessions: [session("a")])
        mockupAgents(model)
        let items = model.sessionItems
        XCTAssertEqual(items.map(\.isActive), [true, false, false, false])
        XCTAssertEqual(items.map(\.labelAction), [.switchTo(.puck), .switchTo(.isabella), .switchTo(.george), .start(.sky)])
        model.activeAgent = .sky
        XCTAssertFalse(model.sessionItems[3].isActive, "A stopped agent is never active")
        model.runningAgents.insert(.sky)
        XCTAssertEqual(model.sessionItems[3].labelAction, .switchTo(.sky), "The action follows the agent's state")
        XCTAssertTrue(model.sessionItems[3].isActive)
    }

    /// RR-613: an agent's cell shows only its name: no plus or X glyph, no
    /// glyph hit target and one action, its name's.
    func testAgentCellsHaveNoGlyphAndOneActionEach() throws {
        func source(_ file: String) throws -> String {
            try String(contentsOfFile: #filePath
                .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                      with: "Sources/relay-runner/Board/\(file)"), encoding: .utf8)
        }
        let model = try source("SessionWheelModel.swift")
        let view = try source("SessionWheelView.swift")
        for removed in ["glyphAction", "var glyph:", "hoveredGlyph", "hoveringGlyph", "agentGlyphDiameter", "sessionGlyphPoint"] {
            XCTAssertFalse(model.contains(removed), removed)
            XCTAssertFalse(view.contains(removed), removed)
        }
        XCTAssertFalse(view.contains("agentGlyphButton"))
        XCTAssertFalse(view.contains("item.glyph"))
        // VoiceOver offers one action per agent: its name's, unless it is the active agent.
        let voiceOver = try XCTUnwrap(view.range(of: "ForEach(model.sessionItems) { item in"))
        let end = try XCTUnwrap(view.range(of: "\n        }\n    }", range: voiceOver.upperBound..<view.endIndex))
        let actions = view[voiceOver.upperBound..<end.lowerBound]
        XCTAssertEqual(actions.components(separatedBy: "Button(").count - 1, 1)
        XCTAssertTrue(actions.contains("item.labelAction"))
        let layout = geometry.sessionAgentLayout(0, label: "Puck")
        XCTAssertEqual(layout.glyphs.count, 4, "Only the name's letters are drawn")
    }

    /// An orange label for the active agent, a primary one for another
    /// running agent and a grey one for a stopped agent.
    func testAgentLabelColoursFollowTheMockup() {
        let model = SessionWheelModel()
        mockupAgents(model)
        let items = model.sessionItems
        XCTAssertEqual(items.map(SessionWheelView.agentLabelColor),
                       [ProgramBoardStyle.activeTrayOrange, ProgramBoardStyle.primaryText,
                        ProgramBoardStyle.primaryText, ProgramBoardStyle.mutedText])
        let source = try? String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelView.swift"), encoding: .utf8)
        XCTAssertEqual(source?.contains("dimmed:"), false, "No agent label is dimmed")
        XCTAssertEqual(source?.contains(".opacity(dimmed"), false, "No agent label is dimmed")
    }

    func testNoteControlsRetainHoverAcrossGapAndSessionRefresh() {
        let model = SessionWheelModel()
        let slot = SessionWheelShortcut.noteTaker.rawValue
        model.hover(at: geometry.position(slot: slot, radius: 119))
        XCTAssertEqual(model.submenuSlot, slot)
        model.hover(at: geometry.position(slot: slot, radius: geometry.wheelRadius + 4))
        XCTAssertTrue(model.isHoveringNoteTaker)
        for action in SessionWheelNoteAction.allCases {
            model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius,
                                              offset: geometry.actionOffset(action.rawValue)))
            model.refresh(sessions: [session("a")])
            XCTAssertEqual(model.hoveredNoteAction, action)
            XCTAssertNil(model.hoveredSessionItem)
            XCTAssertEqual(model.submenuSlot, slot)
        }
    }

    func testNoteControlsFollowCaptureLifecycle() {
        for phase in [MeetingNoteCoordinatorPhase.idle, .saved] {
            XCTAssertTrue(SessionWheelNoteAction.recording.isEnabled(for: phase))
            XCTAssertEqual(SessionWheelNoteAction.recording.symbol(for: phase), .pencil)
            XCTAssertFalse(SessionWheelNoteAction.cancel.isEnabled(for: phase))
            XCTAssertFalse(SessionWheelNoteAction.pause.isEnabled(for: phase))
        }
        for phase in [MeetingNoteCoordinatorPhase.recording, .paused] {
            XCTAssertTrue(SessionWheelNoteAction.recording.isEnabled(for: phase))
            XCTAssertEqual(SessionWheelNoteAction.recording.symbol(for: phase), .check)
            XCTAssertTrue(SessionWheelNoteAction.cancel.isEnabled(for: phase))
            XCTAssertTrue(SessionWheelNoteAction.pause.isEnabled(for: phase))
        }
        for phase in [MeetingNoteCoordinatorPhase.preparing, .transcribing, .stopping, .interrupted, .error] {
            XCTAssertFalse(SessionWheelNoteAction.recording.isEnabled(for: phase))
            XCTAssertFalse(SessionWheelNoteAction.pause.isEnabled(for: phase))
            XCTAssertFalse(SessionWheelNoteAction.cancel.isEnabled(for: phase))
        }
        XCTAssertFalse(SessionWheelNoteAction.recording.isEnabled(for: .cancelling))
        XCTAssertFalse(SessionWheelNoteAction.pause.isEnabled(for: .cancelling))
        XCTAssertTrue(SessionWheelNoteAction.cancel.isEnabled(for: .cancelling), "Can retry cancellation")
        XCTAssertEqual(SessionWheelNoteAction.cancel.symbol(for: .recording), .x)
        XCTAssertEqual(SessionWheelNoteAction.recording.title(for: .recording), "Save note")
        let positions = [SessionWheelNoteAction.pause, .recording, .cancel].map {
            geometry.position(slot: SessionWheelShortcut.noteTaker.rawValue, radius: geometry.actionRadius,
                              offset: geometry.actionOffset($0.rawValue))
        }
        XCTAssertEqual(positions.map(\.x), positions.map(\.x).sorted(), "Pause/Resume, Start/Save, Cancel read left to right")
        XCTAssertTrue(positions.allSatisfy { $0.x > geometry.center.x && $0.y > geometry.center.y }, "Bottom right")
        XCTAssertEqual(SessionWheelNoteAction.pause.title(for: .paused), "Resume Notetaker")
        XCTAssertEqual(SessionWheelNoteAction.pause.symbol(for: .paused), .play)
        XCTAssertEqual(SessionWheelNoteAction.pause.symbol(for: .recording), .pause)
    }

    @MainActor
    func testShortcutsAndNoteActionsKeepTheWheelOpenAndRespectDisabledStates() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        var phase = MeetingNoteCoordinatorPhase.idle
        controller.refresh = { model in model.notePhase = phase }
        var shortcuts: [SessionWheelShortcut] = []
        controller.openShortcut = { shortcuts.append($0) }
        var actions: [SessionWheelNoteAction] = []
        controller.noteAction = { action in
            actions.append(action)
            switch action {
            case .recording: phase = phase.ownsForeground ? .transcribing : .recording
            case .pause: phase = phase == .paused ? .recording : .paused
            case .cancel: phase = .idle
            }
            return true
        }
        controller.toggle()
        for slot in [4, 3, 2, 1] {
            controller.selectSlot(slot, fromPointer: false)
            XCTAssertTrue(controller.isVisible)
        }
        XCTAssertEqual(shortcuts, [.workspace, .digests, .noteTaker, .settings])
        controller.performNoteAction(.pause)
        controller.performNoteAction(.cancel)
        XCTAssertTrue(actions.isEmpty)
        let noteTaker = SessionWheelShortcut.noteTaker.rawValue
        controller.model.hover(at: geometry.position(slot: noteTaker, radius: 119))
        for action in [SessionWheelNoteAction.recording, .pause, .pause, .cancel, .recording, .recording] {
            controller.performNoteAction(action)
            XCTAssertTrue(controller.isVisible)
            XCTAssertEqual(controller.model.notePhase, phase)
            XCTAssertEqual(controller.model.submenuSlot, noteTaker)
        }
        XCTAssertEqual(actions, [.recording, .pause, .pause, .cancel, .recording, .recording])
        controller.performNoteAction(.recording)
        controller.performNoteAction(.cancel)
        XCTAssertEqual(actions.count, 6, "Cannot stop or cancel while transcribing")
        controller.dismiss()
        controller.selectSlot(noteTaker, fromPointer: false)
        XCTAssertEqual(shortcuts.count, 4)
    }

    /// RR-614: the Workspace slice's submenu: three icon-only actions whose
    /// short captions name them in the notch and to VoiceOver, reading top to
    /// bottom down the left of the wheel (RR-615, RR-629).
    func testWorkspaceSubmenuHasThreeIconActionsReadingDownTheLeft() throws {
        XCTAssertEqual(SessionWheelWorkspaceAction.allCases, [.newTicket, .newProject, .addProject])
        XCTAssertEqual(SessionWheelWorkspaceAction.allCases.map(\.caption), ["New ticket", "New project", "Add project"])
        XCTAssertEqual(SessionWheelWorkspaceAction.allCases.map(\.title),
                       ["Create new ticket", "Create new project", "Add existing project"])
        // RR-615: New ticket is a square pen and New project a plain folder.
        XCTAssertEqual(SessionWheelWorkspaceAction.allCases.map(\.symbol), [.squarePen, .folder, .folderOpen])
        XCTAssertEqual(SessionWheelWorkspaceAction.allCases.map(\.symbol.rawValue), ["square-pen", "folder", "folder-open"])
        XCTAssertNil(LucideIcon(rawValue: "ticket-plus"), "No longer bundled")
        for action in SessionWheelWorkspaceAction.allCases {
            XCTAssertTrue(NotchHoverDescriptor.isValid(action.caption), action.caption)
            XCTAssertLessThanOrEqual(action.caption.split(separator: " ").count, 3)
        }
        let positions = SessionWheelWorkspaceAction.allCases.map {
            geometry.position(slot: SessionWheelShortcut.workspace.rawValue, radius: geometry.actionRadius,
                              offset: geometry.actionOffset($0.rawValue))
        }
        XCTAssertEqual(positions.map(\.y), positions.map(\.y).sorted(), "New ticket, New project, Add project read down")
        XCTAssertTrue(positions.allSatisfy { $0.x < geometry.center.x }, "Left")
        // Icons only: the cells pass a symbol and no label glyphs.
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelView.swift"), encoding: .utf8)
        let button = try XCTUnwrap(source.range(of: "private func workspaceActionButton"))
        let body = String(source[button.lowerBound...].prefix(700))
        XCTAssertTrue(body.contains("title: action.caption"), "The caption is the VoiceOver name")
        XCTAssertTrue(body.contains("symbol: action.symbol"))
        XCTAssertFalse(body.contains("labelGlyphs"))
    }

    /// RR-614: hovering Workspace opens its submenu; each cell is hovered,
    /// named and hit where it is drawn; New ticket is disabled without a project.
    func testWorkspaceSubmenuCellsAreHitWhereTheyAreDrawn() {
        let slot = SessionWheelShortcut.workspace.rawValue
        for canCreate in [true, false] {
            let model = SessionWheelModel()
            model.canCreateTicket = canCreate
            model.hover(at: geometry.position(slot: slot, radius: 119))
            XCTAssertTrue(model.isHoveringWorkspace)
            XCTAssertEqual(model.submenuSlot, slot)
            XCTAssertNil(model.hoveredWorkspaceAction)
            model.hover(at: geometry.position(slot: slot, radius: geometry.wheelRadius + 4))
            XCTAssertEqual(model.submenuSlot, slot, "The radial gap keeps the submenu open")
            let edge = (geometry.segmentGap / 2 + 2) / geometry.actionRadius
            for action in SessionWheelWorkspaceAction.allCases {
                let centre = geometry.actionOffset(action.rawValue)
                let half = geometry.sliceAngle / 6
                for offset in [centre - half + edge, centre, centre + half - edge] {
                    let point = geometry.position(slot: slot, radius: geometry.actionRadius, offset: offset)
                    model.hover(at: point)
                    XCTAssertEqual(model.hoveredWorkspaceAction, action, "\(action), offset \(offset)")
                    XCTAssertNil(model.hoveredNoteAction)
                    XCTAssertNil(model.hoveredSessionItem)
                    XCTAssertEqual(model.submenuSlot, slot)
                    XCTAssertTrue(geometry.contains(point, submenuSlot: slot))
                    XCTAssertEqual(geometry.submenuSlot(at: point) { $0 == slot }, slot)
                    XCTAssertEqual(model.hoverDescriptor(at: point), action.caption)
                    let enabled = action != .newTicket || canCreate
                    XCTAssertEqual(model.isEnabled(action), enabled)
                    let target = SessionWheelHaptics.target(at: point, model: model)
                    if offset == centre {
                        XCTAssertEqual(target, enabled ? .action(slot: slot, index: action.rawValue) : nil, "\(action)")
                    }
                }
            }
        }
        // Without hovering Workspace, its cells are not hovered.
        let model = SessionWheelModel()
        model.hover(at: geometry.position(slot: SessionWheelShortcut.noteTaker.rawValue, radius: 119))
        model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius))
        XCTAssertNil(model.hoveredWorkspaceAction)
    }

    /// RR-614: each Workspace action reaches its entry point once, closing the
    /// wheel first because it hands off to a modal or folder picker; New
    /// ticket does nothing while the Workspace has no project for it.
    @MainActor
    func testWorkspaceActionsCallTheirEntryPointsAndCloseTheWheel() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        var canCreate = true
        controller.refresh = { model in model.canCreateTicket = canCreate }
        var performed: [SessionWheelWorkspaceAction] = []
        controller.workspaceAction = { action in
            XCTAssertFalse(controller.isVisible, "The wheel closes before the hand-off")
            performed.append(action)
        }
        var shortcuts: [SessionWheelShortcut] = []
        controller.openShortcut = { shortcuts.append($0) }
        for action in SessionWheelWorkspaceAction.allCases {
            controller.toggle()
            controller.performWorkspaceAction(action)
            XCTAssertFalse(controller.isVisible)
            XCTAssertEqual(performed.last, action)
        }
        XCTAssertEqual(performed, [.newTicket, .newProject, .addProject])
        controller.performWorkspaceAction(.newProject)
        XCTAssertEqual(performed.count, 3, "Nothing runs while the wheel is closed")

        canCreate = false
        controller.toggle()
        // A reopen during the close reuses the panel; the refresh timer catches up.
        controller.refresh?(controller.model)
        controller.performWorkspaceAction(.newTicket)
        XCTAssertTrue(controller.isVisible, "A disabled New ticket keeps the wheel open")
        XCTAssertEqual(performed.count, 3)
        controller.performWorkspaceAction(.addProject)
        XCTAssertEqual(performed.last, .addProject)

        // Clicking the slice itself still only opens the Workspace.
        controller.toggle()
        controller.selectSlot(SessionWheelShortcut.workspace.rawValue, fromPointer: true)
        XCTAssertEqual(shortcuts, [.workspace])
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(performed.count, 4)
    }

    /// RR-629: the Digests slice's submenu: New digest, Play / Pause and Stop,
    /// icon-only, reading left to right like Notetaker's beside it. Play /
    /// Pause is hidden while no digest can play, Stop while none is loaded.
    func testDigestsSubmenuHasItsActionsReadingLeftToRight() throws {
        XCTAssertEqual(SessionWheelDigestAction.allCases, [.newDigest, .playPause, .stop])
        XCTAssertEqual(SessionWheelDigestAction.allCases.map { $0.caption(for: .paused) },
                       ["New digest", "Play digest", "Stop digest"])
        XCTAssertEqual(SessionWheelDigestAction.playPause.caption(for: .playing), "Pause digest")
        XCTAssertEqual(SessionWheelDigestAction.allCases.map { $0.symbol(for: .paused) },
                       [.plus, .play, .x])
        XCTAssertEqual(SessionWheelDigestAction.playPause.symbol(for: .playing), .pause)
        for playback in [SessionWheelDigestPlayback.none, .ready, .paused, .playing] {
            for action in SessionWheelDigestAction.allCases {
                let caption = action.caption(for: playback)
                XCTAssertTrue(NotchHoverDescriptor.isValid(caption), caption)
                XCTAssertLessThanOrEqual(caption.split(separator: " ").count, 3)
            }
        }
        XCTAssertEqual(SessionWheelDigestAction.arc(for: .paused), [.stop, .playPause, .newDigest])
        XCTAssertEqual(SessionWheelDigestAction.arc(for: .playing), [.stop, .playPause, .newDigest])
        XCTAssertEqual(SessionWheelDigestAction.arc(for: .ready), [.playPause, .newDigest], "Stop is hidden")
        XCTAssertEqual(SessionWheelDigestAction.arc(for: .none), [.newDigest], "Play / Pause and Stop are hidden")
        let slot = SessionWheelShortcut.digests.rawValue
        for playback in [SessionWheelDigestPlayback.ready, .paused] {
            let arc = SessionWheelDigestAction.arc(for: playback)
            let positions = SessionWheelDigestAction.allCases.compactMap { action in
                arc.firstIndex(of: action).map {
                    geometry.position(slot: slot, radius: geometry.actionRadius,
                                      offset: geometry.actionOffset($0, subdivisions: arc.count))
                }
            }
            XCTAssertEqual(positions.map(\.x), positions.map(\.x).sorted(), "New digest first, Stop last")
            XCTAssertTrue(positions.allSatisfy { $0.x < geometry.center.x && $0.y > geometry.center.y }, "Bottom left")
        }
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelView.swift"), encoding: .utf8)
        let button = try XCTUnwrap(source.range(of: "private func digestActionButton"))
        let body = String(source[button.lowerBound...].prefix(900))
        XCTAssertTrue(body.contains("title: action.caption(for: playback)"), "The caption is the VoiceOver name")
        XCTAssertTrue(body.contains("symbol: action.symbol(for: playback)"))
        XCTAssertFalse(body.contains("labelGlyphs"))
    }

    /// RR-629: hovering Digests opens its submenu; each cell is hovered, named
    /// and hit where it is drawn, with one, two or three cells.
    func testDigestsSubmenuCellsAreHitWhereTheyAreDrawn() {
        let slot = SessionWheelShortcut.digests.rawValue
        for playback in [SessionWheelDigestPlayback.none, .ready, .paused, .playing] {
            let model = SessionWheelModel()
            model.digestPlayback = playback
            model.hover(at: geometry.position(slot: slot, radius: 119))
            XCTAssertTrue(model.isHoveringDigests)
            XCTAssertEqual(model.submenuSlot, slot)
            XCTAssertNil(model.hoveredDigestAction)
            model.hover(at: geometry.position(slot: slot, radius: geometry.wheelRadius + 4))
            XCTAssertEqual(model.submenuSlot, slot, "The radial gap keeps the submenu open")
            let actions = model.digestActions
            XCTAssertEqual(actions.count, playback == .none ? 1 : playback == .ready ? 2 : 3)
            let edge = (geometry.segmentGap / 2 + 2) / geometry.actionRadius
            for (index, action) in actions.enumerated() {
                let centre = geometry.actionOffset(index, subdivisions: actions.count)
                let half = geometry.sliceAngle / CGFloat(actions.count * 2)
                for offset in [centre - half + edge, centre, centre + half - edge] {
                    let point = geometry.position(slot: slot, radius: geometry.actionRadius, offset: offset)
                    model.hover(at: point)
                    XCTAssertEqual(model.hoveredDigestAction, action, "\(action), offset \(offset)")
                    XCTAssertNil(model.hoveredNoteAction)
                    XCTAssertNil(model.hoveredWorkspaceAction)
                    XCTAssertTrue(geometry.contains(point, submenuSlot: slot))
                    XCTAssertEqual(model.hoverDescriptor(at: point), action.caption(for: playback))
                    XCTAssertTrue(model.isEnabled(action))
                    if offset == centre {
                        XCTAssertEqual(SessionWheelHaptics.target(at: point, model: model),
                                       .action(slot: slot, index: index), "\(action)")
                    }
                }
            }
        }
        XCTAssertFalse(SessionWheelModel().isEnabled(.playPause), "Nothing to play")
        XCTAssertFalse(SessionWheelModel().isEnabled(.stop), "Nothing to stop")
        // Without hovering Digests, its cells are not hovered.
        let model = SessionWheelModel()
        model.hover(at: geometry.position(slot: SessionWheelShortcut.noteTaker.rawValue, radius: 119))
        model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius))
        XCTAssertNil(model.hoveredDigestAction)
    }

    /// RR-629: New digest closes the wheel before the composer takes the
    /// keyboard; Play / Pause and Stop keep it open, as the slices do.
    @MainActor
    func testDigestActionsReachTheAppAndOnlyNewDigestClosesTheWheel() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        var playback = SessionWheelDigestPlayback.none
        controller.refresh = { model in model.digestPlayback = playback }
        var performed: [SessionWheelDigestAction] = []
        var succeeds = true
        controller.digestAction = { action in
            if action == .newDigest { XCTAssertFalse(controller.isVisible, "The wheel closes before the hand-off") }
            performed.append(action)
            if action == .playPause, succeeds { playback = playback == .playing ? .paused : .playing }
            if action == .stop, succeeds { playback = .ready }
            return succeeds
        }
        var shortcuts: [SessionWheelShortcut] = []
        controller.openShortcut = { shortcuts.append($0) }
        controller.toggle()
        controller.performDigestAction(.playPause)
        XCTAssertTrue(performed.isEmpty, "Play / Pause does nothing with nothing to play")
        controller.performDigestAction(.stop)
        XCTAssertTrue(performed.isEmpty, "Stop does nothing with nothing loaded")
        playback = .ready
        controller.refresh?(controller.model)
        controller.performDigestAction(.playPause)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.digestPlayback, .playing)
        controller.performDigestAction(.playPause)
        XCTAssertEqual(controller.model.digestPlayback, .paused)
        controller.performDigestAction(.stop)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.digestPlayback, .ready, "Stop empties the player")
        controller.performDigestAction(.stop)
        XCTAssertEqual(performed.filter { $0 == .stop }.count, 1, "Nothing left to stop")
        succeeds = false
        controller.performDigestAction(.playPause)
        XCTAssertEqual(controller.model.notice, "Digests unavailable")
        succeeds = true
        controller.selectSlot(SessionWheelShortcut.digests.rawValue, fromPointer: true)
        XCTAssertEqual(shortcuts, [.digests], "The slice opens the Digests tab")
        XCTAssertTrue(controller.isVisible)
        controller.performDigestAction(.newDigest)
        XCTAssertFalse(controller.isVisible)
        XCTAssertEqual(performed, [.playPause, .playPause, .stop, .playPause, .newDigest])
        controller.performDigestAction(.playPause)
        XCTAssertEqual(performed.count, 5, "Nothing runs while the wheel is closed")
    }

    /// RR-629: the app opens the Digests tab, with the composer for New
    /// digest, and Play / Pause drives the tab's own player.
    func testDigestActionsUseTheDigestsTab() throws {
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/App/AppState.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("case .digests: self.programBoardOverlay.showDigests(activating: true)"))
        XCTAssertTrue(source.contains("sessionWheel.digestAction = { [weak self] in self?.performDigestWheelAction($0) ?? false }"))
        let action = try XCTUnwrap(source.range(of: "private func performDigestWheelAction"))
        let body = String(source[action.lowerBound...].prefix(900))
        XCTAssertTrue(body.contains("digests.beginComposer()"))
        XCTAssertTrue(body.contains("digests.toggleWheelPlayback()"))
        XCTAssertTrue(body.contains("digests.stopWheelPlayback()"))
        XCTAssertTrue(source.contains("model.digestPlayback = programBoardOverlay.digests.wheelPlayback"))
    }

    /// RR-614: the app routes each action to the Workspace's own entry points,
    /// and New ticket follows the lane header plus button's rule.
    @MainActor
    func testWorkspaceActionsUseTheWorkspaceEntryPoints() throws {
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/App/AppState.swift"), encoding: .utf8)
        let wiring = try XCTUnwrap(source.range(of: "sessionWheel.workspaceAction = "))
        let body = String(source[wiring.lowerBound...].prefix(600))
        XCTAssertTrue(body.contains("case .newTicket: self.programBoardOverlay.showCreateTicket(activating: true)"))
        XCTAssertTrue(body.contains("case .newProject: self.createProject()"))
        XCTAssertTrue(body.contains("case .addProject: self.addExistingProject()"))
        XCTAssertTrue(source.contains("model.canCreateTicket = programBoardOverlay.canCreateTicket"))
        let board = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/ProgramBoardOverlayView.swift"), encoding: .utf8)
        XCTAssertTrue(board.contains("canCreate: !model.projectTargets.isEmpty"), "The lane header's rule")

        // With no project, the Workspace offers no new ticket and opens nothing.
        let model = ProgramBoardViewModel()
        let workspace = ProgramBoardOverlayController(boardRouteResolver: { .unavailable }, model: model)
        XCTAssertFalse(workspace.canCreateTicket)
        XCTAssertFalse(workspace.showCreateTicket(activating: true))
        XCTAssertFalse(workspace.isVisible)
        XCTAssertNil(model.creating)
    }

    @MainActor
    func testWheelStaysAboveWorkspaceWhenShortcutTabsRetakeKeyboardFocus() async throws {
        _ = NSApplication.shared
        let workspace = BoardOverlayPanel()
        workspace.keyEligible = true
        let controller = makeController()
        controller.openShortcut = { _ in workspace.makeKeyAndOrderFront(nil) }
        defer {
            controller.dismiss()
            workspace.orderOut(nil)
        }
        controller.toggle()
        let wheel = try XCTUnwrap(NSApp.windows.first {
            String(describing: type(of: $0)) == "SessionWheelPanel" && $0.isVisible
        })

        for shortcut in [SessionWheelShortcut.noteTaker, .settings] {
            controller.selectSlot(shortcut.rawValue, fromPointer: false)
            // SwiftUI's tab change re-applies keyboard focus after the shortcut
            // has already brought the wheel forward.
            await Task.yield()
            workspace.makeKeyAndOrderFront(nil)
            workspace.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(25))
            let orderedWindows = try XCTUnwrap(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]]).compactMap { $0[kCGWindowNumber as String] as? Int }
            XCTAssertLessThan(
                try XCTUnwrap(orderedWindows.firstIndex(of: wheel.windowNumber)),
                try XCTUnwrap(orderedWindows.firstIndex(of: workspace.windowNumber)),
                "\(shortcut.title) must not cover the wheel when it takes keyboard focus"
            )
            XCTAssertTrue(controller.isVisible)
            XCTAssertTrue(workspace.keyEligible)
        }
    }

    /// RR-615: submenu icons are drawn upright wherever their cell sits, and
    /// each icon, with padding, fits inside its thin cell.
    func testSubmenuIconsStayUprightAndFitInsideEveryThinActionSegment() throws {
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelView.swift"), encoding: .utf8)
        let button = try XCTUnwrap(source.range(of: "private func submenuButton"))
        let end = try XCTUnwrap(source.range(of: "private var hub", range: button.upperBound..<source.endIndex))
        XCTAssertFalse(source[button.lowerBound..<end.lowerBound].contains("rotationEffect"), "Submenu icons are upright")
        let half = SessionWheelView.submenuIconSize / 2 + 2
        for slot in 0..<geometry.slotCount {
            for (subdivisions, indices) in [(2, Array(0..<2)), (3, Array(0..<3)),
                                            (SessionWheelSettingsControl.subdivisionCount, [4, 5])] {
                for index in indices {
                    let center = geometry.position(slot: slot, radius: geometry.actionRadius,
                                                   offset: geometry.actionOffset(index, subdivisions: subdivisions))
                    let shape = SessionWheelSector(slot: slot, innerRadius: geometry.actionInnerRadius,
                                                   outerRadius: geometry.actionOuterRadius, subdivision: index,
                                                   subdivisions: subdivisions).path(in: bounds)
                    for x in [-half, half] {
                        for y in [-half, half] {
                            XCTAssertTrue(shape.contains(CGPoint(x: center.x + x, y: center.y + y)),
                                          "Icon clips at slot \(slot), cell \(index) of \(subdivisions)")
                        }
                    }
                }
            }
        }
    }

    func testCenterAndLeavingTheWheelClearHover() {
        let model = SessionWheelModel()
        model.refresh(sessions: [session("a")])
        model.hover(at: geometry.position(slot: 0, radius: 119))
        model.hover(at: geometry.center)
        XCTAssertNil(model.hoveredSlot)
        model.hover(at: geometry.position(slot: 0, radius: 119))
        model.hover(at: CGPoint(x: -30, y: -30))
        XCTAssertNil(model.hoveredSlot)
        XCTAssertNil(model.hoveredSessionItem)
    }

    /// RR-521: starting the first agent, or the last stopping elsewhere, keeps the submenu open.
    func testStartingAndStoppingSessionsKeepsTheSubmenuHovered() {
        let model = SessionWheelModel()
        openSessionSubmenu(model)
        model.hover(at: labelPoint(0))
        XCTAssertEqual(model.hoveredAgentAction, .start(.puck))
        model.refresh(sessions: [session("a")])
        model.runningAgents = [.puck]
        model.activeAgent = .puck
        XCTAssertEqual(model.submenuSlot, sessionSlot)
        XCTAssertEqual(model.hoveredAgentAction, .switchTo(.puck), "The action follows the agent under the pointer")
        model.refresh(sessions: [])
        model.runningAgents = []
        XCTAssertEqual(model.submenuSlot, sessionSlot)
        XCTAssertEqual(model.hoveredAgentAction, .start(.puck))
    }

    @MainActor
    func testCenterClosesTheWheel() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        controller.agentAction = { _ in XCTFail("The centre never starts a session"); return false }
        controller.openTerminal = { XCTFail("The centre never opens the terminal") }

        controller.toggle()
        controller.selectCenter()
        XCTAssertFalse(controller.isVisible)
    }

    /// RR-521: the session slot always opens Workspace on the Terminal tab,
    /// with or without a session, and never starts one.
    @MainActor
    func testSessionSlotOnlyOpensTheTerminalAndKeepsTheWheelOpen() {
        _ = NSApplication.shared
        for running in [false, true] {
            for fromPointer in [false, true] {
                let controller = makeController()
                defer { controller.dismiss() }
                controller.refresh = { model in
                    model.refresh(sessions: running ? [.init(id: "a", name: "Puck", isFocused: true)] : [])
                }
                var opens = 0
                controller.openTerminal = {
                    XCTAssertTrue(controller.isVisible)
                    opens += 1
                }
                controller.agentAction = { _ in XCTFail("The session slot never starts an agent"); return false }
                controller.toggle()
                for shortcut in [1, 2, 3] { controller.selectSlot(shortcut, fromPointer: fromPointer) }
                XCTAssertEqual(opens, 0, "Only the session slot opens the terminal")
                controller.selectSlot(sessionSlot, fromPointer: fromPointer)
                XCTAssertTrue(controller.isVisible)
                XCTAssertEqual(opens, 1)
                XCTAssertEqual(controller.model.slots[sessionSlot] != nil, running)
                controller.selectSlot(sessionSlot, fromPointer: fromPointer)
                XCTAssertEqual(opens, 2)
                controller.dismiss()
                controller.selectSlot(sessionSlot, fromPointer: fromPointer)
                XCTAssertEqual(opens, 2)
            }
        }
        let model = SessionWheelModel()
        openSessionSubmenu(model)
        XCTAssertEqual(model.hoverDescriptor(at: geometry.position(slot: sessionSlot, radius: 119)), "Open terminal tab")
        XCTAssertEqual(SessionWheelSessionSlot.title, "Terminal")
        let source = try? String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelModel.swift"), encoding: .utf8)
        XCTAssertEqual(source?.contains("isStartSlot"), false)
    }

    func testWheelStartsAtCursorAndKeepsOuterControlsInsideEveryDisplayEdge() {
        let display = CGRect(x: -1600, y: -200, width: 1440, height: 900)
        let cursor = CGPoint(x: -900, y: 250)
        let centered = geometry.frame(at: cursor, visibleFrame: display)
        XCTAssertEqual(centered.midX, cursor.x)
        XCTAssertEqual(centered.midY, cursor.y)
        for x in [display.minX, display.maxX] {
            for y in [display.minY, display.maxY] {
                XCTAssertTrue(display.contains(geometry.frame(at: CGPoint(x: x, y: y), visibleFrame: display)))
            }
        }
        let small = CGRect(x: 0, y: 0, width: 400, height: 300)
        let frame = geometry.frame(at: .zero, visibleFrame: small)
        XCTAssertEqual(frame.size, CGSize(width: 300, height: 300))
        XCTAssertTrue(small.contains(frame))
    }

    /// RR-613: a stopped agent's name starts it and a running agent's name
    /// switches to it; the wheel offers no stop. The wheel stays open
    /// throughout, including when the first agent starts the session.
    @MainActor
    func testAgentSegmentsRequestStartAndSwitchOnly() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        var running: [SessionAgent] = []
        var active: SessionAgent?
        var performed: [SessionWheelAgentAction] = []
        controller.refresh = { model in
            model.refresh(sessions: running.isEmpty ? [] : [.init(id: "pm", name: "Puck", isFocused: true)])
            model.runningAgents = Set(running)
            model.activeAgent = active
        }
        controller.agentAction = { action in
            performed.append(action)
            switch action {
            case .start(let agent): running.append(agent); active = agent
            case .switchTo(let agent): active = agent
            case .stop: XCTFail("The wheel never stops an agent")
            }
            return true
        }
        controller.toggle()
        let model = controller.model
        func click(_ agent: SessionAgent) {
            let item = model.sessionItems[agent.order - 1]
            controller.performAgentAction(item.labelAction)
            XCTAssertTrue(controller.isVisible)
        }
        click(.puck)
        XCTAssertEqual(performed.last, .start(.puck), "A stopped agent's name starts it, and the session with it")
        click(.isabella)
        XCTAssertEqual(performed.last, .start(.isabella))
        XCTAssertEqual(model.activeAgent, .isabella, "A start makes the agent active")
        click(.puck)
        XCTAssertEqual(performed.last, .switchTo(.puck), "A running agent's name switches to it")
        XCTAssertEqual(model.sessionItems.first(where: \.isActive)?.agent, .puck)
        click(.isabella)
        XCTAssertEqual(performed.last, .switchTo(.isabella))
        XCTAssertEqual(performed, [.start(.puck), .start(.isabella), .switchTo(.puck), .switchTo(.isabella)])
        XCTAssertEqual(model.runningAgents, [.puck, .isabella], "Nothing on the wheel stopped an agent")

        // A start waits while another is starting; switching never does.
        model.startUnavailableReason = "Agent starting"
        controller.performAgentAction(.start(.sky))
        XCTAssertEqual(performed.count, 4)
        XCTAssertFalse(model.isEnabled(.start(.sky)))
        XCTAssertTrue(model.isEnabled(.switchTo(.sky)))
    }

    @MainActor
    func testRefusedAgentActionShowsANotice() {
        _ = NSApplication.shared
        let controller = makeController()
        defer { controller.dismiss() }
        controller.agentAction = { _ in false }
        controller.toggle()
        controller.performAgentAction(.start(.george))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.notice, "Couldn't start George")
        controller.performAgentAction(.stop(.george))
        XCTAssertEqual(controller.model.notice, "Couldn't stop George")
        controller.performAgentAction(.switchTo(.george))
        XCTAssertEqual(controller.model.notice, "Couldn't switch agents")
        for action in [SessionWheelAgentAction.start(.isabella), .stop(.isabella), .switchTo(.isabella)] {
            XCTAssertTrue(NotchHoverDescriptor.isValid(action.failureNotice), action.failureNotice)
        }
    }

    /// The attention dot sits just after the name, inside the segment, even in
    /// the longest name's segment.
    func testAttentionDotSitsAfterTheNameInsideTheSegment() {
        for index in 0..<geometry.sessionItemCount {
            let text = agents[index].name
            let layout = geometry.sessionAgentLayout(index, label: text)
            let width = geometry.trackedLetters(text).width
            let axis = CGPoint(x: cos(layout.label.rotation), y: sin(layout.label.rotation))
            func along(_ point: CGPoint) -> CGFloat {
                (point.x - layout.label.point.x) * axis.x + (point.y - layout.label.point.y) * axis.y
            }
            let dot = along(layout.attentionDot), radius = geometry.agentAttentionDotDiameter / 2
            XCTAssertGreaterThanOrEqual(dot - radius, width / 2 + 1, "after the name, item \(index)")
            let arc = geometry.sessionItemArc(index)
            let end = (arc.width / 2) * geometry.actionRadius - geometry.segmentGap / 2
            XCTAssertLessThanOrEqual(dot + radius, end - 1, "inside the segment, item \(index)")
        }
    }

    /// RR-613: each name is centred in its segment with the same padding
    /// either side, curves with the arc, and all four read one way round the
    /// ring: clockwise, so left to right above Terminal from Puck to Sky,
    /// never turning over between two agents.
    func testAgentSegmentCentresItsNameAndTheRingReadsOneWay() {
        let radius = geometry.actionRadius
        var rotations: [CGFloat] = []
        for index in 0..<geometry.sessionItemCount {
            let arc = geometry.sessionItemArc(index)
            let text = agents[index].name
            let layout = geometry.sessionAgentLayout(index, label: text)
            let width = geometry.trackedLetters(text).width
            let label = geometry.sessionArcOffset(at: layout.label.point)
            XCTAssertEqual(label, arc.start + arc.width / 2, accuracy: 0.0001, "Centred, item \(index)")
            let padding = (arc.width / 2) * radius - width / 2 - geometry.segmentGap / 2
            XCTAssertGreaterThanOrEqual(padding, geometry.agentContentPadding - 0.01, "item \(index)")
            rotations.append(layout.label.rotation)
            // The label curves with the cell: every letter sits on the arc, in
            // reading order, and its outline stays inside the band.
            XCTAssertEqual(layout.glyphs.count, text.count)
            for letter in layout.glyphs {
                XCTAssertEqual(SessionWheelIntensity.shortestTurn(from: layout.label.rotation, to: letter.rotation),
                               geometry.sessionArcOffset(at: letter.point) - label,
                               accuracy: 0.01, "Each letter follows the arc")
                XCTAssertEqual(hypot(letter.point.x - geometry.center.x, letter.point.y - geometry.center.y),
                               radius, accuracy: 1.5)
                var distances: [CGFloat] = []
                letter.outline.applyWithBlock { element in
                    let count = switch element.pointee.type {
                    case .moveToPoint, .addLineToPoint: 1
                    case .addQuadCurveToPoint: 2
                    case .addCurveToPoint: 3
                    default: 0
                    }
                    for point in UnsafeBufferPointer(start: element.pointee.points, count: count) {
                        distances.append(hypot(point.x - geometry.center.x, point.y - geometry.center.y))
                    }
                }
                guard !distances.isEmpty else { continue }
                XCTAssertGreaterThan(distances.min() ?? 0, radius - 8, "item \(index)")
                XCTAssertLessThan(distances.max() ?? .infinity, radius + 8, "item \(index)")
            }
            let offsets = layout.glyphs.map { geometry.sessionArcOffset(at: $0.point) }
            XCTAssertEqual(offsets, offsets.sorted(), "Letters run clockwise, item \(index)")
        }
        // One orientation round the ring: neighbours differ only by the arc between them.
        for index in 1..<rotations.count {
            XCTAssertEqual(SessionWheelIntensity.shortestTurn(from: rotations[index - 1], to: rotations[index]),
                           geometry.sessionItemArc(index).width, accuracy: 0.0001, "No turn-over before item \(index)")
        }
        // RR-629: the ring is centred on the top, under Terminal, its names
        // reading clockwise from Puck at the upper left to Sky at the upper
        // right, tops facing out of the wheel.
        let points = (0..<4).map { geometry.sessionAgentLayout($0, label: agents[$0].name).label.point }
        XCTAssertEqual(points.map(\.x), points.map(\.x).sorted(), "Puck first, Sky last")
        XCTAssertTrue(points.allSatisfy { $0.y < geometry.center.y }, "Across the top")
        XCTAssertTrue(points[0].x < geometry.center.x && points[3].x > geometry.center.x)
        let first = geometry.sessionItemArc(0), last = geometry.sessionItemArc(3)
        XCTAssertEqual(first.start + last.start + last.width, 0, accuracy: 0.0001, "Centred on its slice")
        let middle = geometry.position(slot: sessionSlot, radius: geometry.actionRadius)
        XCTAssertEqual(middle.x, geometry.center.x, accuracy: 0.0001, "Straight up")
        XCTAssertEqual(geometry.sessionLabelRotation(offset: 0), 0, accuracy: 0.0001)
    }

    func testWorkspaceGlyphUsesNotchColoursAndMotionForEveryStatus() {
        let motion = NotchContentMotion()
        for status in [NotchSessionStatus.notWorking, .working, .listening, .paused, .playing] {
            let still = motion.renderedGlyphDots(status: status, now: 0.2, reduceMotion: true)
            XCTAssertEqual(still.map(\.center), status.glyph.dots.map { CGPoint(x: $0.x, y: $0.y) })
            XCTAssertEqual(still.map(\.color), status.glyph.dots.map { $0.color.rgb })
            let animated = motion.renderedGlyphDots(status: status, now: 0.2, reduceMotion: false)
            XCTAssertEqual(animated.count, still.count)
            if status.animatesGlyphMotion {
                XCTAssertNotEqual(animated.map(\.center), still.map(\.center))
            } else {
                XCTAssertEqual(animated, still)
            }
        }
        let waiting = motion.renderedGlyphDots(status: .playing, now: 0, reduceMotion: true)
        XCTAssertEqual(waiting.filter { $0.color == NotchStatusDotColor.blue.rgb }.count, 8)
        let recording = motion.renderedGlyphDots(status: .listening, now: 0, reduceMotion: true)
        XCTAssertEqual(recording.filter { $0.color == NotchStatusDotColor.orange.rgb }.count, 8)
    }

    @MainActor
    func testCloseGlyphIsACross() throws {
        let renderer = ImageRenderer(content: SessionWheelCloseGlyph().background(.black))
        renderer.scale = 8
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        func brightness(_ x: Int, _ y: Int) -> CGFloat {
            bitmap.colorAt(x: x * 8, y: y * 8)!.usingColorSpace(.deviceRGB)!.redComponent
        }
        XCTAssertGreaterThan(brightness(12, 12), 0.9)
        XCTAssertGreaterThan(brightness(8, 8), 0.9)
        XCTAssertGreaterThan(brightness(16, 16), 0.9)
        XCTAssertLessThan(brightness(16, 12), 0.1, "Diagonal arms only")
    }

    private func arcPoint(_ angle: CGFloat, radius: CGFloat? = nil) -> CGPoint {
        // `SessionWheelGeometry.angle(at:)` is measured from slot 0's leading edge.
        geometry.position(slot: 0, radius: radius ?? geometry.actionRadius, offset: angle - geometry.sliceAngle / 2)
    }

    func testSettingsArcMapsTwoThirdsToIntensityAndClampsWithoutWraparound() {
        let intensity = SessionWheelIntensity.self
        let slot = SessionWheelShortcut.settings.rawValue
        XCTAssertEqual(intensity.slot, slot)
        XCTAssertEqual(geometry.angle(at: arcPoint(1)), 1, accuracy: 0.0001)
        // The slider keeps two thirds; the toggles share the remaining third.
        XCTAssertGreaterThan(intensity.maxAngle, CGFloat(slot) * geometry.sliceAngle)
        XCTAssertLessThan(intensity.minAngle, CGFloat(slot) * geometry.sliceAngle + geometry.sliceAngle * 2 / 3)
        XCTAssertLessThan(geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(0)).y,
                          geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(2)).y,
                          "The high end sits at the top, towards Terminal; the toggles below it")
        XCTAssertGreaterThan(geometry.position(slot: slot, radius: geometry.actionRadius).x, geometry.center.x, "On the right")

        for (angle, expected) in [(intensity.maxAngle, 1.0), (intensity.minAngle, 0.1),
                                  (intensity.maxAngle - 0.3, 1.0), (intensity.minAngle + 0.3, 0.1),
                                  ((intensity.maxAngle + intensity.minAngle) / 2, 0.55)] {
            let model = SessionWheelModel()
            XCTAssertEqual(model.adjustIntensity(to: arcPoint(angle)), expected, accuracy: 0.0001, "\(angle)")
        }
        var previous = 1.0
        for step in 0...200 {
            let angle = intensity.maxAngle + (intensity.minAngle - intensity.maxAngle) * CGFloat(step) / 200
            let value = intensity.value(forAngle: angle)
            XCTAssertLessThanOrEqual(value, previous)
            XCTAssertEqual(value, intensity.quantized(value))
            XCTAssertEqual((value * 20).rounded(), value * 20, accuracy: 0.0001, "Stays on 0.05 steps")
            XCTAssertEqual(intensity.angle(for: value), intensity.angle(for: intensity.quantized(value)))
            previous = value
        }
        for value in stride(from: 0.1, through: 1.0, by: 0.05) {
            XCTAssertEqual(intensity.value(forAngle: intensity.angle(for: value)), intensity.quantized(value), accuracy: 0.0001)
        }
        XCTAssertEqual(intensity.quantized(0), 0.1)
        XCTAssertEqual(intensity.quantized(1.4), 1.0)
        XCTAssertEqual(intensity.quantized(0.62), 0.6)
        XCTAssertEqual(intensity.percent(0.65), "65%")
    }

    func testIntensityDragIsContinuousAndNeverJumpsAcrossTheEnds() {
        let intensity = SessionWheelIntensity.self
        let middle = (intensity.maxAngle + intensity.minAngle) / 2
        for direction in [-1.0, 1.0] as [CGFloat] {
            let model = SessionWheelModel()
            var previous = model.adjustIntensity(to: arcPoint(middle))
            XCTAssertTrue(model.isAdjustingIntensity)
            // Circle the whole wheel past an end, including far from the arc and near the centre.
            for step in 1...144 {
                let radius: CGFloat = step % 3 == 0 ? 40 : step % 3 == 1 ? 330 : geometry.actionRadius
                let value = model.adjustIntensity(to: arcPoint(middle + direction * CGFloat(step) * .pi / 72, radius: radius))
                XCTAssertTrue(direction < 0 ? value >= previous : value <= previous, "step \(step)")
                previous = value
            }
            XCTAssertEqual(previous, direction < 0 ? 1.0 : 0.1)
            // Reversing leaves the clamped end immediately.
            let end = direction < 0 ? intensity.maxAngle : intensity.minAngle
            model.adjustIntensity(to: arcPoint(end))
            let back = model.adjustIntensity(to: arcPoint(end - direction * 0.1))
            XCTAssertNotEqual(back, previous)
            model.endAdjustingIntensity()
            XCTAssertFalse(model.isAdjustingIntensity)
        }
    }

    func testSettingsSubmenuRevealsSliderAndBothTogglesAndPinsHoverWhileDragging() {
        let model = SessionWheelModel()
        let slot = SessionWheelShortcut.settings.rawValue
        model.hover(at: geometry.position(slot: slot, radius: 119))
        XCTAssertTrue(model.isHoveringSettings)
        XCTAssertEqual(model.submenuSlot, slot)
        model.hover(at: geometry.position(slot: slot, radius: geometry.wheelRadius + 4))
        XCTAssertEqual(model.submenuSlot, slot, "Hover continues across the gap")
        XCTAssertNil(model.hoveredSettingsControl)
        for (index, control) in [(0, SessionWheelSettingsControl.intensity), (1, .intensity), (2, .intensity),
                                 (3, .intensity), (4, .keepAwake), (5, .autoPlay)] {
            model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius,
                                              offset: geometry.actionOffset(index, subdivisions: 6)))
            XCTAssertEqual(model.hoveredSettingsControl, control)
            XCTAssertNil(model.hoveredNoteAction)
            XCTAssertNil(model.hoveredSessionItem)
        }
        let shape = SessionWheelSector(slot: slot, innerRadius: geometry.actionInnerRadius,
                                       outerRadius: geometry.actionOuterRadius, subdivision: 0, span: 2)
        let bounds = CGRect(origin: .zero, size: CGSize(width: 528, height: 528))
        for index in [0, 1] {
            XCTAssertTrue(shape.path(in: bounds).contains(
                geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(index))))
        }
        XCTAssertTrue(shape.path(in: bounds).contains(
            geometry.position(slot: slot, radius: geometry.actionRadius, offset: -geometry.sliceAngle / 6)),
            "One continuous slider across the subdivision boundary")
        XCTAssertFalse(shape.path(in: bounds).contains(
            geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(2))))

        model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(0)))
        model.adjustIntensity(to: geometry.position(slot: slot, radius: geometry.actionRadius))
        model.hover(at: geometry.position(slot: sessionSlot, radius: 119))
        model.refresh(sessions: [session("a")])
        XCTAssertEqual(model.submenuSlot, slot, "A drag keeps the submenu open wherever the pointer goes")
        model.endAdjustingIntensity()
        model.hover(at: geometry.position(slot: sessionSlot, radius: 119))
        XCTAssertEqual(model.hoveredSession?.id, "a")
        XCTAssertNil(model.hoveredSettingsControl)
    }

    /// Submenu controls name themselves in the notch, so every caption is a
    /// valid one-to-three-word hover descriptor and no caption is drawn on the wheel.
    func testSubmenuControlCaptionsAreShortNotchDescriptors() throws {
        var captions = SessionWheelSettingsControl.allCases.map(\.caption)
        for phase in [MeetingNoteCoordinatorPhase.idle, .recording, .paused] {
            captions += SessionWheelNoteAction.allCases.map { $0.caption(for: phase) }
        }
        for playback in [SessionWheelDigestPlayback.none, .paused, .playing] {
            captions += SessionWheelDigestAction.allCases.map { $0.caption(for: playback) }
        }
        let model = SessionWheelModel()
        mockupAgents(model)
        for item in model.sessionItems {
            captions += [model.caption(for: item.labelAction)]
        }
        captions += ["Agent starting", "Finish notes first"]
        for caption in captions {
            XCTAssertTrue(NotchHoverDescriptor.isValid(caption), caption)
        }
        // RR-521: the notch and VoiceOver name the action and the agent in full.
        for agent in SessionAgent.allCases {
            XCTAssertEqual(SessionWheelAgentAction.start(agent).title, "Start \(agent.name)")
            XCTAssertEqual(SessionWheelAgentAction.switchTo(agent).title, "Switch to \(agent.name)")
            XCTAssertEqual(SessionWheelAgentAction.stop(agent).title, "Stop \(agent.name)")
        }
        XCTAssertEqual(model.caption(for: .start(.sky)), "Start Sky")
        XCTAssertEqual(model.caption(for: .switchTo(.isabella)), "Switch to Isabella")
        XCTAssertEqual(model.caption(for: .stop(.george)), "Stop George")
        XCTAssertEqual(model.caption(for: .switchTo(.puck)), "Puck active", "The active agent has nothing to switch to")
        model.startUnavailableReason = "Agent starting"
        XCTAssertEqual(model.caption(for: .start(.sky)), "Agent starting")
        XCTAssertEqual(model.caption(for: .stop(.george)), "Stop George")
        for text in captions {
            XCTAssertNil(text.range(of: #"\bS(ession )?[0-9]"#, options: .regularExpression), text)
        }
        XCTAssertEqual(SessionWheelNoteAction.pause.caption(for: .recording), "Pause note")
        XCTAssertEqual(SessionWheelSettingsControl.keepAwake.caption, "Keep awake")

        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/Board/SessionWheelView.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("hoveredControlCaption"), "No caption is drawn under a segment title")
        XCTAssertFalse(source.contains("graphicalTooltip"), "The wheel describes controls through the notch")
        XCTAssertFalse(source.contains(".notchHint("),
                       "Controls overlap across the whole wheel, so the model names the hovered target")
    }

    /// A Workspace raised from behind another app by a wheel shortcut makes
    /// Relay Runner active, so the window stays in front when the wheel closes.
    func testWheelShortcutsActivateTheRaisedWorkspace() throws {
        let source = try String(contentsOfFile: #filePath
            .replacingOccurrences(of: "tests/RelayRunnerTests/SessionWheelTests.swift",
                                  with: "Sources/relay-runner/App/AppState.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("showHistory"))
        for call in ["showWork", "showNotes", "showSettings", "showTerminal"] {
            XCTAssertTrue(source.contains("self.programBoardOverlay.\(call)(activating: true)"),
                          "The wheel's \(call) activates Relay Runner")
        }
    }

    /// The notch names exactly the segment or outer control under the pointer,
    /// never whichever overlapping control view happens to be on top.
    func testHoverDescriptorFollowsTheModelsHoverTarget() {
        let model = SessionWheelModel()
        func hint(slot: Int, radius: CGFloat = 119, offset: CGFloat = 0) -> String? {
            let point = geometry.position(slot: slot, radius: radius, offset: offset)
            model.hover(at: point)
            return model.hoverDescriptor(at: point)
        }
        XCTAssertEqual(hint(slot: sessionSlot), "Open terminal tab", "RR-521: also with no session running")
        XCTAssertEqual(hint(slot: SessionWheelShortcut.workspace.rawValue), "Open workspace tab")
        XCTAssertEqual(hint(slot: SessionWheelShortcut.noteTaker.rawValue), "Open notetaker tab")
        XCTAssertEqual(hint(slot: SessionWheelShortcut.digests.rawValue), "Open digests tab")
        let settings = SessionWheelShortcut.settings.rawValue
        XCTAssertEqual(hint(slot: settings), "Open settings tab", "The parent alone, not its Autoplay control")
        XCTAssertEqual(hint(slot: settings, radius: geometry.wheelRadius + 4), "Open settings tab", "The gap keeps the parent")
        XCTAssertEqual(hint(slot: settings, radius: geometry.actionRadius,
                            offset: geometry.actionOffset(5, subdivisions: 6)), "Turn on autoplay")
        model.autoPlay = true
        XCTAssertEqual(model.hoverDescriptor(at: geometry.position(slot: settings, radius: geometry.actionRadius,
                                                                   offset: geometry.actionOffset(5, subdivisions: 6))),
                       "Turn off autoplay")
        XCTAssertEqual(hint(slot: settings, radius: geometry.actionRadius,
                            offset: geometry.actionOffset(4, subdivisions: 6)), "Keep Mac awake")
        XCTAssertEqual(hint(slot: settings, radius: geometry.actionRadius,
                            offset: geometry.actionOffset(0, subdivisions: 6)), "Adjust particle intensity")
        model.particleFieldEnabled = false
        XCTAssertEqual(model.hoverDescriptor(at: geometry.position(slot: settings, radius: geometry.actionRadius)),
                       "Particles turned off")

        let noteTaker = SessionWheelShortcut.noteTaker.rawValue
        _ = hint(slot: noteTaker)
        XCTAssertEqual(hint(slot: noteTaker, radius: geometry.actionRadius,
                            offset: geometry.actionOffset(SessionWheelNoteAction.cancel.rawValue)), "Discard note")
        XCTAssertEqual(hint(slot: noteTaker, radius: geometry.actionRadius,
                            offset: geometry.actionOffset(SessionWheelNoteAction.recording.rawValue)), "Start new note")

        // RR-521: the session slot never starts a session, so its hint never changes.
        XCTAssertEqual(hint(slot: sessionSlot), "Open terminal tab")
        model.hover(at: labelPoint(0))
        XCTAssertEqual(model.hoverDescriptor(at: labelPoint(0)), "Start Puck")
        model.startUnavailableReason = "Finish notes first"
        XCTAssertEqual(model.hoverDescriptor(at: labelPoint(0)), "Finish notes first")
        model.startUnavailableReason = nil
        model.refresh(sessions: [.init(id: "a", name: "general")])
        mockupAgents(model)
        XCTAssertEqual(hint(slot: sessionSlot), "Open terminal tab")
        model.hover(at: labelPoint(0))
        XCTAssertEqual(model.hoverDescriptor(at: labelPoint(0)), "Puck active")
        model.hover(at: labelPoint(1))
        XCTAssertEqual(model.hoverDescriptor(at: labelPoint(1)), "Switch to Isabella")
        model.hover(at: itemPoint(1))
        XCTAssertEqual(model.hoverDescriptor(at: itemPoint(1)), "Switch to Isabella", "No stop on the wheel")
        model.hover(at: labelPoint(3))
        XCTAssertEqual(model.hoverDescriptor(at: labelPoint(3)), "Start Sky")

        model.hover(at: geometry.center)
        XCTAssertEqual(model.hoverDescriptor(at: geometry.center), "Hide Workspace")
        model.notice = "Couldn't start session"
        XCTAssertEqual(model.hoverDescriptor(at: geometry.center), "Couldn't start session")
        let outside = CGPoint(x: -30, y: -30)
        model.hover(at: outside)
        XCTAssertNil(model.hoverDescriptor(at: outside))
        for hint in ["Open terminal tab", "Finish notes first", "Turn on autoplay", "Keep Mac awake", "Adjust particle intensity"] {
            XCTAssertTrue(NotchHoverDescriptor.isValid(hint), hint)
        }
    }

    func testSettingsControlsHaveSeparateHitTargetsWithinTheSameArc() {
        let bounds = CGRect(origin: .zero, size: CGSize(width: 528, height: 528))
        let controls = SessionWheelSettingsControl.allCases
        let settings = SessionWheelShortcut.settings.rawValue
        let paths = controls.map {
            SessionWheelSector(slot: settings, innerRadius: geometry.actionInnerRadius,
                               outerRadius: geometry.actionOuterRadius, subdivision: $0.rawValue,
                               span: $0.span, subdivisions: 6).path(in: bounds)
        }
        // Every point belongs to at most one control, and no hit target escapes Settings.
        for degrees in 0..<360 {
            let angle = CGFloat(degrees) * .pi / 180
            for radius in [geometry.actionInnerRadius + 7, geometry.actionRadius, geometry.actionOuterRadius - 7] {
                let point = arcPoint(angle, radius: radius)
                let hits = paths.filter { $0.contains(point) }.count
                XCTAssertLessThanOrEqual(hits, 1)
                if hits > 0 { XCTAssertEqual(geometry.slot(at: point), settings) }
            }
        }
        for (index, control) in controls.enumerated() {
            let offset = control == .intensity ? -geometry.sliceAngle / 6
                : geometry.actionOffset(control.rawValue, subdivisions: 6)
            let point = geometry.position(slot: settings, radius: geometry.actionRadius, offset: offset)
            XCTAssertTrue(paths[index].contains(point), "\(control) has a reachable centre")
        }
        // The split between the two toggles remains a gap, not an accidental click.
        XCTAssertTrue(paths.allSatisfy { !$0.contains(arcPoint(geometry.sliceAngle * (CGFloat(settings) + 5.0 / 6))) })
    }

    @MainActor
    func testIntensityDragPreviewsLiveCommitsOnceAndKeepsTheWheelOpen() {
        _ = NSApplication.shared
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let controller = SessionWheelController(haptics: .init(perform: { pulses.append($0) }))
        defer { controller.dismiss() }
        var saved = 0.6
        var previews: [Double] = []
        var commits: [Double] = []
        var shortcuts: [SessionWheelShortcut] = []
        controller.refresh = { model in
            if !model.isAdjustingIntensity { model.particleIntensity = saved }
        }
        controller.previewIntensity = { previews.append($0) }
        controller.commitIntensity = { commits.append($0); saved = $0 }
        controller.openShortcut = { shortcuts.append($0) }
        controller.toggle()
        let intensity = SessionWheelIntensity.self
        let settings = SessionWheelShortcut.settings.rawValue
        controller.model.hover(at: geometry.position(slot: settings, radius: 119))
        for step in 0...60 {
            controller.adjustIntensity(to: arcPoint(intensity.minAngle + 0.2 - CGFloat(step) * 0.02))
            controller.refresh?(controller.model)
        }
        XCTAssertEqual(previews.last, 1.0)
        XCTAssertEqual(previews, previews.sorted(), "Preview follows the drag")
        XCTAssertEqual(Set(previews).count, previews.count, "Only changed values are previewed")
        XCTAssertTrue(commits.isEmpty, "Nothing persists mid-drag")
        XCTAssertTrue(pulses.isEmpty, "No haptic spam while dragging")
        controller.finishIntensity()
        XCTAssertEqual(commits, [1.0])
        XCTAssertEqual(pulses, [.generic])
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.submenuSlot, settings)

        controller.stepIntensity(1)
        XCTAssertEqual(commits, [1.0], "Clamped at the top")
        controller.stepIntensity(-1)
        XCTAssertEqual(commits, [1.0, 0.95])
        controller.model.particleFieldEnabled = false
        controller.adjustIntensity(to: arcPoint(intensity.minAngle))
        controller.stepIntensity(-1)
        XCTAssertEqual(commits, [1.0, 0.95], "Disabled with the particle field off")

        controller.selectSlot(SessionWheelShortcut.settings.rawValue, fromPointer: false)
        XCTAssertEqual(shortcuts, [.settings], "The main Settings wedge still opens Settings")

        controller.model.particleFieldEnabled = true
        controller.adjustIntensity(to: arcPoint(intensity.minAngle))
        controller.dismiss()
        XCTAssertEqual(commits.last, 0.1, "Dismissal mid-drag still saves")
        XCTAssertFalse(controller.model.isAdjustingIntensity)
        XCTAssertEqual(pulses.count, 3, "Dismissal does not pulse")
    }

    @MainActor
    func testSliderHoverAndDragPreviewParticlesUntilReleasedOrDismissed() {
        _ = NSApplication.shared
        let controller = SessionWheelController(haptics: .init(perform: { _ in }))
        defer { controller.dismiss() }
        var previews: [Bool] = []
        var values: [Double] = []
        controller.previewParticles = { previews.append($0) }
        controller.previewIntensity = { values.append($0) }
        controller.toggle()
        let slot = SessionWheelShortcut.settings.rawValue
        let slider = geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(0))
        let keepAwake = geometry.position(slot: slot, radius: geometry.actionRadius,
                                         offset: geometry.actionOffset(4, subdivisions: 6))
        let session = geometry.position(slot: sessionSlot, radius: 119)
        func hover(_ point: CGPoint?) {
            if let point { controller.model.hover(at: point) } else { controller.model.clearHover() }
            controller.hoverFeedback(at: point, target: nil)
        }
        // The pointer reaches the outer arc through the Settings wedge.
        func enterSlider() {
            hover(geometry.position(slot: slot, radius: 119))
            hover(slider)
        }

        hover(geometry.position(slot: slot, radius: 119))
        XCTAssertEqual(previews, [], "Opening Settings alone does not preview")
        hover(slider)
        hover(slider)
        hover(geometry.position(slot: slot, radius: geometry.actionRadius, offset: geometry.actionOffset(1)))
        XCTAssertEqual(previews, [true], "Repeated hover ticks never restart the entrance")
        XCTAssertTrue(values.isEmpty, "Hover previews the current intensity")
        hover(keepAwake)
        XCTAssertEqual(previews, [true, false])

        enterSlider()
        controller.adjustIntensity(to: slider)
        controller.adjustIntensity(to: session)
        XCTAssertEqual(previews, [true, false, true], "Dragging off the arc keeps the preview")
        XCTAssertFalse(values.isEmpty, "Dragging updates the previewed intensity live")
        controller.finishIntensity(at: session)
        XCTAssertEqual(previews, [true, false, true, false], "Releasing off the slider ends it")
        XCTAssertFalse(controller.model.isHoveringSettings)

        enterSlider()
        controller.adjustIntensity(to: slider)
        controller.finishIntensity(at: slider)
        XCTAssertEqual(previews.last, true, "Releasing on the slider keeps hovering it")
        hover(nil)
        XCTAssertEqual(previews.last, false)

        controller.model.particleFieldEnabled = false
        enterSlider()
        XCTAssertEqual(previews.last, false, "No preview while the particle field is off")
        controller.model.particleFieldEnabled = true
        hover(slider)
        XCTAssertEqual(previews.last, true)
        let count = previews.count
        controller.dismiss()
        XCTAssertEqual(previews.count, count + 1)
        XCTAssertEqual(previews.last, false, "Dismissal ends the preview")
        XCTAssertFalse(controller.isPreviewingParticles)
    }

    @MainActor
    func testKeepAwakeControlKeepsTheWheelOpenAndIgnoresPendingChanges() {
        _ = NSApplication.shared
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let controller = SessionWheelController(haptics: .init(perform: { pulses.append($0) }))
        defer { controller.dismiss() }
        var state = KeepAwakeState.off
        var calls = 0
        controller.refresh = { model in model.keepAwake = state }
        controller.keepAwakeAction = {
            calls += 1
            state = state.isOn ? .off : .enabling
            return true
        }
        controller.toggle()
        let settings = SessionWheelShortcut.settings.rawValue
        controller.model.hover(at: geometry.position(slot: settings, radius: 119))
        controller.performKeepAwake()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(controller.model.keepAwake, .enabling)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.submenuSlot, settings)
        controller.performKeepAwake()
        XCTAssertEqual(calls, 1, "Pending approval ignores repeat clicks")
        state = .on(ownsSleepSetting: true)
        controller.refresh?(controller.model)
        controller.performKeepAwake()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(controller.model.keepAwake, .off)
        XCTAssertEqual(pulses, [.generic, .generic])
        controller.keepAwakeAction = { false }
        controller.performKeepAwake()
        XCTAssertEqual(controller.model.notice, "Keep Awake unavailable")
        XCTAssertEqual(pulses.count, 2)
    }

    @MainActor
    func testAutoPlayToggleRefreshesWithoutClosingAndIsIndependentOfKeepAwake() {
        _ = NSApplication.shared
        var pulses: [NSHapticFeedbackManager.FeedbackPattern] = []
        let controller = SessionWheelController(haptics: .init(perform: { pulses.append($0) }))
        defer { controller.dismiss() }
        var autoPlay = false
        var calls = 0
        controller.refresh = { model in model.autoPlay = autoPlay }
        controller.autoPlayAction = {
            calls += 1
            autoPlay.toggle()
            return true
        }
        controller.performAutoPlay()
        XCTAssertEqual(calls, 0, "A closed wheel cannot change the setting")
        controller.toggle()
        let settings = SessionWheelShortcut.settings.rawValue
        controller.model.hover(at: geometry.position(slot: settings, radius: 119))
        controller.model.keepAwake = .enabling
        controller.performAutoPlay()
        XCTAssertTrue(controller.model.autoPlay)
        XCTAssertEqual(controller.model.keepAwake, .enabling)
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.model.submenuSlot, settings)
        controller.performAutoPlay()
        XCTAssertFalse(controller.model.autoPlay)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(pulses, [.generic, .generic])
        autoPlay = true // The main Settings page can change the same value.
        controller.refresh?(controller.model)
        XCTAssertTrue(controller.model.autoPlay)
        controller.autoPlayAction = { false }
        controller.performAutoPlay()
        XCTAssertEqual(controller.model.notice, "Voice autoplay unavailable")
        XCTAssertEqual(pulses.count, 2, "Rejected actions do not confirm with a haptic")
    }

    func testKeepAwakeGlyphUsesABoltAndSwapsOnlyForPendingApprovalAndFailures() {
        typealias Look = SessionWheelKeepAwakeGlyph.Look
        let off = Look(.off)
        let on = Look(.on(ownsSleepSetting: true))
        XCTAssertEqual(off.symbol, .zap)
        XCTAssertEqual(on.symbol, .zap)
        XCTAssertEqual(Look(.on(ownsSleepSetting: false)), on)
        XCTAssertEqual(off.tint, .off)
        XCTAssertEqual(on.tint, .on)
        XCTAssertEqual(on.color, ProgramBoardStyle.activeTrayOrange)
        XCTAssertEqual(off.color, .white)
        XCTAssertFalse(off.swapsSymbol(to: on), "Off and on only retint the same bolt")
        XCTAssertFalse(on.swapsSymbol(to: off))
        for state in [KeepAwakeState.enabling, .disabling, .awaitingApproval, .failed("x"), .restoreNeeded("x")] {
            XCTAssertTrue(off.swapsSymbol(to: Look(state)), "\(state)")
            XCTAssertTrue(Look(state).swapsSymbol(to: on), "\(state)")
            XCTAssertNotEqual(Look(state).tint, .on, "Only a confirmed on state is orange")
        }
        XCTAssertEqual(Look(.enabling), Look(.disabling))
        XCTAssertNotEqual(Look(.awaitingApproval).symbol, Look(.enabling).symbol, "Approval is distinct from a pending change")
        XCTAssertEqual(Look(.restoreNeeded("x")).tint, .alert)
        XCTAssertNotEqual(Look(.failed("x")).symbol, Look(.restoreNeeded("x")).symbol)
        for state in [KeepAwakeState.off, .enabling, .awaitingApproval, .on(ownsSleepSetting: true), .failed("x"), .restoreNeeded("x")] {
            XCTAssertFalse(Look(state).symbol.geometry.stroke.isEmpty, "\(state)")
        }

        // A swap runs its exit, then its entrance, within one change duration (≈225 ms).
        let swap = SessionWheelKeepAwakeGlyph.exitDuration + SessionWheelKeepAwakeGlyph.enterDuration
        XCTAssertEqual(swap, RelayMotion.changeDuration, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(swap, 0.15)
        XCTAssertLessThanOrEqual(swap, 0.23)
        XCTAssertLessThan(SessionWheelKeepAwakeGlyph.exitDuration, SessionWheelKeepAwakeGlyph.enterDuration,
                          "Exits are quicker than entrances")
        let style = SessionWheelKeepAwakeGlyph.hiddenStyle
        XCTAssertGreaterThan(style.hiddenScale, 0.5, "Never animates from nothing")
        XCTAssertEqual(style.scale(hidden: true, reduceMotion: true), 1, "Reduce Motion fades without scaling")
        XCTAssertEqual(style.blur(hidden: true, reduceMotion: true), 0, "Reduce Motion fades without blur")
        XCTAssertEqual(style.scale(hidden: false, reduceMotion: false), 1)
        XCTAssertEqual(style.blur(hidden: false, reduceMotion: false), 0)
    }

    /// Set RELAY_WHEEL_RENDER_DIR to export the actual SwiftUI view for visual QA.
    @MainActor
    func testWheelRendering() throws {
        let model = SessionWheelModel()
        model.refresh(sessions: [.init(id: "pm", name: "Puck", isFocused: true)])
        mockupAgents(model)
        let view = SessionWheelView(model: model, selectSlot: { _, _ in }, performAgentAction: { _ in },
                                    selectCenter: {}, dismiss: {})
        for state in ["sessions", "session-notice", "controls", "agents-mockup", "agents-switch-hover", "agents-start-hover",
                      "agents-none", "agents-all", "agents-two-running",
                      "shortcuts-empty", "start-unavailable", "notes-idle", "notes-recording", "notes-paused", "notes-saving",
                      "overflow-sessions",
                      "settings-min", "settings-max", "settings-keep-awake-off", "settings-keep-awake-on",
                      "settings-keep-awake-off-idle", "settings-keep-awake-on-idle",
                      "settings-auto-play-off", "settings-auto-play-on", "settings-auto-play-on-idle",
                      "settings-keep-awake-pending", "settings-keep-awake-approval", "settings-keep-awake-failed",
                      "settings-restore", "settings-particles-off", "settings-dragging",
                      "wheel-closed", "workspace-submenu", "workspace-ticket-hover", "workspace-no-project",
                      "digests-submenu", "digests-playing", "digests-none", "digests-new-hover"]
            + geometry.sessionSlots.map({ "contour-\($0)" }) {
            switch state {
            case "session-notice": model.notice = "Session could not start"
            case "controls":
                model.notice = nil
                model.hover(at: geometry.position(slot: sessionSlot, radius: 119))
            case "agents-mockup", "agents-switch-hover", "agents-start-hover", "agents-none", "agents-all",
                 "agents-two-running":
                // RR-521: the four agents' segments; agents-mockup matches the ticket's mockup.
                model.reset(at: geometry.center)
                let none = state == "agents-none"
                model.refresh(sessions: none ? [] : [.init(id: "pm", name: "Puck", isFocused: true)])
                mockupAgents(model)
                if none { model.runningAgents = [] }
                if state == "agents-all" { model.runningAgents = Set(SessionAgent.allCases) }
                if state == "agents-two-running" {
                    // RR-613's visual evidence: two agents running, Isabella active.
                    model.runningAgents = [.puck, .isabella]
                    model.activeAgent = .isabella
                }
                openSessionSubmenu(model)
                model.hover(at: state == "agents-switch-hover" ? labelPoint(1)
                            : state == "agents-start-hover" ? labelPoint(3) : geometry.position(slot: sessionSlot, radius: 119))
            case "shortcuts-empty":
                model.reset(at: geometry.center)
                model.refresh(sessions: [])
                model.startUnavailableReason = nil
            case "start-unavailable": model.startUnavailableReason = "Finish taking notes first"
            case "notes-idle", "notes-recording", "notes-paused", "notes-saving":
                model.notePhase = state == "notes-recording" ? .recording
                    : state == "notes-paused" ? .paused
                    : state == "notes-saving" ? .transcribing : .idle
                model.hover(at: geometry.position(slot: SessionWheelShortcut.noteTaker.rawValue, radius: 119))
            case "settings-min", "settings-max", "settings-keep-awake-off", "settings-keep-awake-on",
                 "settings-keep-awake-off-idle", "settings-keep-awake-on-idle",
                 "settings-auto-play-off", "settings-auto-play-on", "settings-auto-play-on-idle",
                 "settings-keep-awake-pending", "settings-keep-awake-approval", "settings-keep-awake-failed",
                 "settings-restore", "settings-particles-off", "settings-dragging":
                model.reset(at: geometry.center)
                model.notePhase = .idle
                model.particleFieldEnabled = state != "settings-particles-off"
                model.particleIntensity = state == "settings-min" ? 0.1 : state == "settings-max" ? 1.0 : 0.6
                model.autoPlay = state.hasPrefix("settings-auto-play-on")
                model.keepAwake = state.hasPrefix("settings-keep-awake-on") ? .on(ownsSleepSetting: true)
                    : state == "settings-keep-awake-pending" ? .enabling
                    : state == "settings-keep-awake-approval" ? .awaitingApproval
                    : state == "settings-keep-awake-failed" ? .failed(KeepAwakePowerHelper.missingMessage)
                    : state == "settings-restore" ? .restoreNeeded("Restore") : .off
                let slot = SessionWheelShortcut.settings.rawValue
                model.hover(at: geometry.position(slot: slot, radius: 119))
                let hoversKeepAwake = ["settings-keep-awake-off", "settings-keep-awake-on"].contains(state)
                let hoversAutoPlay = ["settings-auto-play-off", "settings-auto-play-on"].contains(state)
                model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius,
                                                  offset: geometry.actionOffset(hoversKeepAwake ? 4 : hoversAutoPlay ? 5 : 0,
                                                                                subdivisions: 6)))
                if state == "settings-dragging" {
                    model.adjustIntensity(to: geometry.position(slot: slot, radius: geometry.actionRadius,
                                                                offset: -geometry.sliceAngle / 6))
                    model.endAdjustingIntensity()
                }
            case "wheel-closed", "workspace-submenu", "workspace-ticket-hover", "workspace-no-project":
                // RR-614's visual evidence: no submenu, then the Workspace submenu.
                model.reset(at: geometry.center)
                model.notePhase = .idle
                model.refresh(sessions: [.init(id: "pm", name: "Puck", isFocused: true)])
                model.runningAgents = [.puck, .isabella]
                model.activeAgent = .isabella
                model.canCreateTicket = state != "workspace-no-project"
                if state != "wheel-closed" {
                    let slot = SessionWheelShortcut.workspace.rawValue
                    model.hover(at: geometry.position(slot: slot, radius: 119))
                    if state == "workspace-ticket-hover" {
                        model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius,
                                                          offset: geometry.actionOffset(SessionWheelWorkspaceAction.newTicket.rawValue)))
                    }
                }
            case "digests-submenu", "digests-playing", "digests-none", "digests-new-hover":
                // RR-629's visual evidence: the Digests submenu beside Notetaker's.
                model.reset(at: geometry.center)
                model.notePhase = .idle
                model.digestPlayback = state == "digests-none" ? .none : state == "digests-playing" ? .playing : .paused
                let slot = SessionWheelShortcut.digests.rawValue
                model.hover(at: geometry.position(slot: slot, radius: 119))
                if state == "digests-new-hover" {
                    let index = try XCTUnwrap(model.digestActions.firstIndex(of: .newDigest))
                    model.hover(at: geometry.position(slot: slot, radius: geometry.actionRadius,
                                                      offset: geometry.actionOffset(index, subdivisions: model.digestActions.count)))
                }
            case "overflow-sessions":
                model.reset(at: geometry.center)
                model.notePhase = .idle
                model.startUnavailableReason = nil
                model.refresh(sessions: (0..<4).map { .init(id: "\($0)", name: "Project \($0 + 1)") })
            default:
                if state.hasPrefix("contour-"), let slot = Int(state.suffix(1)) {
                    model.reset(at: geometry.center)
                    model.startUnavailableReason = nil
                    model.refresh(sessions: (0..<geometry.sessionSlots.count).map {
                        .init(id: "\($0)", name: "Project \($0 + 1)")
                    })
                    mockupAgents(model)
                    model.hover(at: geometry.position(slot: slot, radius: 119))
                }
            }
            let renderer = ImageRenderer(content: view
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
                .background(Color(red: 0.06, green: 0.07, blue: 0.09)))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 1056)
            XCTAssertEqual(image.height, 1056)
            if let directory = ProcessInfo.processInfo.environment["RELAY_WHEEL_RENDER_DIR"] {
                let url = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try png.write(to: url.appendingPathComponent("\(state).png"))
            }
        }
    }
}
