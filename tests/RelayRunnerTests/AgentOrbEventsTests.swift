import AppKit
import RelayAgentOrb
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-648: chat and voice events drive the agent orb's states and moments.
final class AgentOrbEventsTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_000)

    private func step(_ verb: String, id: String = "t1", state: AgentChatToolStep.State = .running) -> AgentChatToolStep {
        AgentChatToolStep(id: id, tool: "Tool", verb: verb, target: "x", state: state)
    }

    func testChatEventsPlayTheTablesMoments() {
        XCTAssertEqual(AgentOrbEvents.moment(for: .userTurn(text: "hi", source: .voice, commandSeq: 1, date: date)), .heard)
        XCTAssertEqual(AgentOrbEvents.moment(for: .acknowledgement(text: "On it", commandSeq: 1, date: date)), .heard)
        XCTAssertEqual(AgentOrbEvents.moment(for: .question(text: "Which one?", date: date)), .question)
        XCTAssertEqual(AgentOrbEvents.moment(for: .finalMessage(text: "Done.", date: date)), .done)
        XCTAssertNil(AgentOrbEvents.moment(for: .finalMessage(text: "  ", date: date)), "an empty final only ends the turn")
        XCTAssertEqual(AgentOrbEvents.moment(for: .toolFinished(id: "t1", failed: true, date: date)), .failed)
        XCTAssertNil(AgentOrbEvents.moment(for: .toolFinished(id: "t1", failed: false, date: date)))
        XCTAssertEqual(AgentOrbEvents.moment(for: .status(text: AgentChatEvent.compacting, kind: .compaction, date: date)),
                       .compact)
        XCTAssertNil(AgentOrbEvents.moment(for: .status(text: AgentChatEvent.compacted, kind: .compaction, date: date)))
        XCTAssertEqual(AgentOrbEvents.moment(for: .status(text: "RR-1 updated", kind: .ticket, date: date)), .ticket)
        XCTAssertEqual(AgentOrbEvents.moment(for: .status(text: "Dispatched", kind: .worker, date: date)), .dispatch)
        XCTAssertNil(AgentOrbEvents.moment(for: .status(text: "Thinking it through", kind: .progress, date: date)))
        XCTAssertNil(AgentOrbEvents.moment(for: .spoken(text: "Hello", commandSeq: 1, date: date)))
        XCTAssertNil(AgentOrbEvents.moment(for: .commandOutput(text: "ok", date: date)))
    }

    func testToolsPlayTheirVerbsMoment() {
        let table: [(String, AgentOrbMoment?)] = [
            ("Ran", .command), ("Read", .read), ("Edited", .edit), ("Wrote", .edit), ("Searched", .search),
            ("Searched the web", .web), ("Fetched", .fetch), ("Asked", .agent), ("Used", nil),
        ]
        for (verb, moment) in table {
            XCTAssertEqual(AgentOrbEvents.moment(for: .toolStarted(step(verb), date: date)), moment, verb)
        }
    }

    func testHeldStatesFollowVoiceThenTheTurn() {
        XCTAssertEqual(AgentOrbEvents.state(running: false, listening: true, speaking: false, working: true,
                                            toolsThisTurn: true), .stopped)
        XCTAssertEqual(AgentOrbEvents.state(running: true, listening: false, speaking: false, working: false,
                                            toolsThisTurn: false), .idle)
        XCTAssertEqual(AgentOrbEvents.state(running: true, listening: true, speaking: false, working: true,
                                            toolsThisTurn: true), .listening, "mic open wins")
        XCTAssertEqual(AgentOrbEvents.state(running: true, listening: false, speaking: true, working: true,
                                            toolsThisTurn: false), .responding)
        XCTAssertEqual(AgentOrbEvents.state(running: true, listening: false, speaking: false, working: true,
                                            toolsThisTurn: false), .thinking, "sent, nothing running yet")
        XCTAssertEqual(AgentOrbEvents.state(running: true, listening: false, speaking: false, working: true,
                                            toolsThisTurn: true), .working, "between tool calls")
    }

    func testARunningToolOrAWaitingCardIsHeld() {
        let user = AgentChatMessage(role: .user, text: "go", date: date, source: .chat)
        var tools = AgentChatMessage(role: .status, text: "", date: date)
        tools.tools = [step("Read", id: "a", state: .done), step("Ran", id: "b")]
        XCTAssertEqual(AgentOrbEvents.hold(card: nil, messages: [user, tools]), .command)
        XCTAssertTrue(AgentOrbEvents.toolsThisTurn([user, tools]))
        XCTAssertFalse(AgentOrbEvents.toolsThisTurn([tools, user]), "tools before the turn do not count")
        tools.tools = [step("Ran", id: "b", state: .done)]
        XCTAssertNil(AgentOrbEvents.hold(card: nil, messages: [user, tools]), "a finished tool releases it")
        tools.tools = [step("Used", id: "c")]
        XCTAssertNil(AgentOrbEvents.hold(card: nil, messages: [user, tools]), "another tool gets the working look")
    }

    func testTheCardKeepsItsVoiceAndTakesTheChatsTurn() {
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .stopped, cue: .working), .stopped)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .listening, cue: .working), .listening)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .responding, cue: .idle), .responding)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .thinking, cue: .working), .working)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .thinking, cue: .idle), .thinking)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .standingBy, cue: .working), .working,
                       "a background agent's turn shows on its card")
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .standingBy, cue: nil), .idle)
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .starting, cue: .stopped), .starting,
                       "it powers up before the chat has caught up")
        XCTAssertEqual(AgentOrbEvents.cardState(activity: .standingBy, cue: .starting), .starting,
                       "a background agent's start shows on its card")
    }

    /// The chat model posts each new event's moment once, and holds the
    /// state and running tool for each agent.
    func testTheChatModelPostsMomentsAndStates() throws {
        let cues = AgentOrbCues()
        let model = AgentChatModel(store: AgentChatStore(directory: nil), link: SilentChatLink())
        model.orbCues = cues
        model.apply(.userTurn(text: "hi", source: .chat, commandSeq: 1, date: date), to: .sky)
        XCTAssertEqual(cues.cue(.sky).pulses.map(\.moment), [.heard])
        model.apply(.userTurn(text: "hi", source: .chat, commandSeq: 1, date: date), to: .sky)
        XCTAssertEqual(cues.cue(.sky).pulses.count, 1, "a repeat files nothing and plays nothing")
        model.apply(.toolStarted(step("Read"), date: date), to: .sky)
        model.apply(.toolFinished(id: "t1", failed: true, date: date), to: .sky)
        XCTAssertEqual(cues.cue(.sky).pulses.map(\.moment), [.heard, .read, .failed])
        XCTAssertTrue(cues.cue(.puck).pulses.isEmpty, "only that agent's orb")
    }

    /// A starting session holds the powering-up state until it takes messages.
    func testTheChatModelShowsAStartingSession() {
        let cues = AgentOrbCues()
        let model = AgentChatModel(store: AgentChatStore(directory: nil), link: SilentChatLink())
        model.orbCues = cues
        func refresh(_ phase: AgentTerminalNeed.Phase) {
            model.refresh([AgentChatSessionSnapshot(agent: .sky, turnActive: false, signals: .init(phase: phase, promptOnScreen: true))])
        }
        refresh(.starting)
        XCTAssertEqual(cues.cue(.sky).state, .starting)
        XCTAssertEqual(cues.cue(.puck).state, .stopped)
        refresh(.running)
        XCTAssertEqual(cues.cue(.sky).state, .idle)
    }

    /// The Settings card's orb tracks the cursor in orb half-widths, ×1.3.
    func testCursorOffsetIsInOrbHalfWidths() {
        let size = CGSize(width: 200, height: 350)
        let fit = ParticleFieldRenderer.OrbFit.card
        let side = min(size.width - fit.horizontalReserve, size.height - fit.verticalReserve)
        let centre = SettingsAgentParticleHostView.cursorOffset(CGPoint(x: 100, y: 175), in: size, fit: fit)
        XCTAssertEqual(centre.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(centre.dy, 0, accuracy: 1e-9)
        let corner = SettingsAgentParticleHostView.cursorOffset(CGPoint(x: 100 + side / 2, y: 175 + side / 2),
                                                                in: size, fit: fit)
        XCTAssertEqual(corner.dx, 1.3, accuracy: 1e-9)
        XCTAssertEqual(corner.dy, -1.3, accuracy: 1e-9, "up the view is up the screen, a negative dy")
    }

    /// Hovering one card turns only that orb; leaving settles it.
    @MainActor
    func testOnlyTheHoveredCardTracksTheCursor() throws {
        let cues = AgentOrbCues()
        let hovered = SettingsAgentParticleHostView(phase: 1, agent: .puck, tracksCursor: true, cues: cues)
        let other = SettingsAgentParticleHostView(phase: 2, agent: .sky, tracksCursor: true, cues: cues)
        for host in [hovered, other] {
            host.frame = CGRect(x: 0, y: 0, width: 200, height: 350)
            host.orbRenderer.layoutInBounds(host.bounds, backingScale: 1)
            host.orbRenderer.setOrbActivity(.stopped)
            host.orbRenderer.transition(to: .idle, now: 0)
        }
        defer { hovered.stop(); other.stop() }
        hovered.orbRenderer.setOrbCursor(dx: 1.3, dy: 0)
        for frame in 0...90 {
            hovered.orbRenderer.renderFrame(at: Double(frame) / 30)
            other.orbRenderer.renderFrame(at: Double(frame) / 30)
        }
        XCTAssertGreaterThan(hovered.orbRenderer.orbPose.yaw, 0.6)
        XCTAssertGreaterThan(hovered.orbRenderer.orbPose.scale, 1.03)
        XCTAssertEqual(other.orbRenderer.orbPose.yaw, 0, accuracy: 0.01)
        hovered.orbRenderer.clearOrbCursor()
        for frame in 91...180 { hovered.orbRenderer.renderFrame(at: Double(frame) / 30) }
        XCTAssertEqual(hovered.orbRenderer.orbPose.yaw, 0, accuracy: 0.02)
    }

    /// The renderer reads its agent's cue each frame: the chat's state,
    /// a held tool and each pulse once.
    func testTheRendererPlaysItsAgentsCue() {
        let cues = AgentOrbCues()
        let host = SettingsAgentParticleHostView(phase: 1, agent: .george, cues: cues)
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 350)
        let renderer = host.orbRenderer
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, now: 0)
        defer { host.stop() }
        renderer.renderFrame(at: 0)
        cues.set(state: .working, hold: .edit, for: .george)
        renderer.renderFrame(at: 0.1)
        XCTAssertEqual(renderer.orbCurrentState, .working)
        XCTAssertEqual(renderer.orbActiveMoment, .edit)
        cues.post(.ticket, to: .george)
        renderer.renderFrame(at: 0.2)
        XCTAssertEqual(renderer.orbActiveMoment, .ticket)
        cues.set(state: .idle, hold: nil, for: .george)
        for frame in 3...60 { renderer.renderFrame(at: Double(frame) / 10) }
        XCTAssertNil(renderer.orbActiveMoment)
        XCTAssertEqual(renderer.orbCurrentState, .idle)
    }

    /// Reduce Motion: a still, front-facing orb that ignores gestures.
    func testReduceMotionIsStillAndFrontFacing() throws {
        let cues = AgentOrbCues()
        let host = SettingsAgentParticleHostView(phase: 1, agent: .isabella, cues: cues)
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 350)
        let renderer = host.orbRenderer
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, reduceMotion: true, now: 0)
        defer { host.stop() }
        let still = try XCTUnwrap(renderer.renderedParticleImage?.dataProvider?.data) as Data
        cues.post(.dispatch, to: .isabella)
        renderer.setOrbCursor(dx: 1.3, dy: 1.3)
        renderer.renderFrame(at: 0.5)
        renderer.renderFrame(at: 1)
        XCTAssertEqual(try XCTUnwrap(renderer.renderedParticleImage?.dataProvider?.data) as Data, still)
        XCTAssertNil(renderer.orbActiveMoment)
    }

    /// Writes a contact sheet of the Mac orb's states and moments, drawn by
    /// the app's renderer, when `RELAY_ORB_STILLS_PNG` names a file.
    @MainActor
    func testWriteStillsWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["RELAY_ORB_STILLS_PNG"] else {
            throw XCTSkip("set RELAY_ORB_STILLS_PNG to write the stills")
        }
        typealias Still = (label: String, state: AgentOrbState, moment: AgentOrbMoment?, hold: Bool, at: Double,
                           cursor: (Double, Double)?, reduceMotion: Bool)
        let stills: [Still] = [
            ("stopped", .stopped, nil, false, 2, nil, false),
            ("starting, first ring", .starting, nil, false, 1.0, nil, false),
            ("starting, ring at the face", .starting, nil, false, 1.85, nil, false), ("idle", .idle, nil, false, 2.2, nil, false),
            ("listening", .listening, nil, false, 2, nil, false), ("thinking", .thinking, nil, false, 2, nil, false),
            ("working", .working, nil, false, 2, nil, false), ("responding", .responding, nil, false, 2.4, nil, false),
            ("heard", .listening, .heard, false, 0.3, nil, false), ("question", .idle, .question, false, 1.2, nil, false),
            ("permission", .working, .permission, true, 1.5, nil, false), ("done", .idle, .done, false, 0.5, nil, false),
            ("command", .working, .command, true, 1.2, nil, false), ("read", .working, .read, true, 1.0, nil, false),
            ("edit", .working, .edit, true, 1.0, nil, false), ("search", .working, .search, true, 1.0, nil, false),
            ("web", .working, .web, true, 1.6, nil, false), ("fetch", .working, .fetch, true, 1.2, nil, false),
            ("agent", .working, .agent, true, 1.4, nil, false), ("compact", .working, .compact, false, 1.3, nil, false),
            ("ticket", .working, .ticket, false, 0.6, nil, false), ("dispatch", .working, .dispatch, false, 1.1, nil, false),
            ("failed", .working, .failed, false, 0.35, nil, false),
            ("hover, cursor up right", .idle, nil, false, 1.5, (1.3, -0.9), false),
            ("hover, cursor down left", .idle, nil, false, 1.5, (-1.3, 0.9), false),
            ("reduce motion", .responding, .dispatch, false, 1.1, nil, true),
        ]
        let tile = CGSize(width: 180, height: 180), label: CGFloat = 22, columns = 6, scale: CGFloat = 2
        let rows = (stills.count + columns - 1) / columns
        let sheet = CGSize(width: tile.width * CGFloat(columns), height: (tile.height + label) * CGFloat(rows))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(sheet.width * scale), pixelsHigh: Int(sheet.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = sheet
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.black.setFill()
        CGRect(origin: .zero, size: sheet).fill()
        for (index, still) in stills.enumerated() {
            var cue = AgentOrbCue(state: still.state)
            let renderer = ParticleFieldRenderer(
                coverage: .agentOrb, orbFit: .init(dotScale: 1, horizontalReserve: 0, verticalReserve: 0))
            let host = NSView(frame: CGRect(origin: .zero, size: tile))
            host.wantsLayer = true
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: scale)
            renderer.orbCueSource = { cue }
            renderer.orbLevelSource = { _ in 0.55 }
            renderer.setOrbPhase(2.3)
            renderer.setOrbActivity(.standingBy, now: 0)
            renderer.transition(to: .idle, reduceMotion: still.reduceMotion, now: 0)
            if let cursor = still.cursor { renderer.setOrbCursor(dx: cursor.0, dy: cursor.1) }
            renderer.renderFrame(at: 0)
            if let moment = still.moment {
                if still.hold { cue.hold = moment } else { cue.post(moment) }
            }
            var time = 0.0
            while time < still.at {
                time += 1.0 / 30
                renderer.renderFrame(at: time)
            }
            let image = try XCTUnwrap(renderer.renderedParticleImage)
            renderer.transition(to: nil)
            let x = CGFloat(index % columns) * tile.width
            let y = sheet.height - CGFloat(index / columns + 1) * (tile.height + label)
            NSGraphicsContext.current?.cgContext.draw(image, in: CGRect(x: x, y: y + label, width: tile.width,
                                                                       height: tile.height))
            (still.label as NSString).draw(at: CGPoint(x: x + 8, y: y + 4), withAttributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 0.6, alpha: 1),
            ])
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}

/// A chat link that sends nothing.
private final class SilentChatLink: AgentChatLinking {
    var onFrame: ((Frame) -> Void)?
    func connectIfNeeded() {}
    func send(_ frame: Frame) -> Bool { true }
    func close() {}
}

/// RR-649
extension AgentOrbEventsTests {
    /// RR-649: the cue the phone is sent: its state, held moment and newest
    /// pulse; a change reaches the phone at once.
    func testCuesReachThePhoneAsTheyChange() {
        let cues = AgentOrbCues()
        var changes = 0
        cues.onChange = { changes += 1 }
        XCTAssertNil(cues.cue(.george).remoteStatus, "no state yet")
        cues.set(state: .working, hold: .read, for: .george)
        cues.set(state: .working, hold: .read, for: .george)
        XCTAssertEqual(changes, 1, "an unchanged cue is not pushed")
        XCTAssertEqual(cues.remoteStatuses()[.george], AgentOrbStatus(state: "working", hold: "read"))
        cues.post(.done, to: .george)
        cues.post(.failed, to: .george)
        XCTAssertEqual(changes, 3)
        XCTAssertEqual(cues.remoteStatuses()[.george],
                       AgentOrbStatus(state: "working", hold: "read", moment: "failed", pulse: 2))
        XCTAssertNil(cues.remoteStatuses()[.puck])
    }
}
