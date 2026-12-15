import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-634: renders the Agents chat's playback and agent states off screen
/// (Figma 02, 03, 04, 07, 08, 09 and B). Set RELAY_CHAT_RENDER_DIR to export
/// them as PNGs for visual QA.
final class AgentChatStateRenderTests: XCTestCase {
    private final class SilentLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    private let running: [SessionAgent: AgentActivity] = [.puck: .ready, .isabella: .ready, .george: .ready, .sky: .ready]

    private func sample(_ clock: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: nil),
                                   modeStore: WorkspaceTerminalModeStore(defaults: UserDefaults(suiteName: "rr634-render")!),
                                   link: SilentLink())
        model.now = { clock }
        let start = clock.addingTimeInterval(-600)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        let events: [AgentChatEvent] = [
            .userTurn(text: "Can you make switching tabs on the Terminal page faster? It feels really slow.",
                      source: .chat, commandSeq: 1, date: at(0)),
            .status(text: "Read 6 files, ran 4 commands", kind: .progress, date: at(1)),
            .finalMessage(text: "Found it. Every click re-checked the project with git, even for an agent that was already running. Switching now skips that check, and the build is installed for your next restart.",
                          date: at(4)),
            .userTurn(text: "Nice. Start all four agents when the app opens, too.", source: .phone, commandSeq: 2,
                      date: at(7)),
        ]
        for event in events { model.apply(event, to: .george) }
        return model
    }

    /// Adds the reply to turn 2 as the Mac's speech mirrors it, so it is unheard.
    private func addReply(_ model: AgentChatModel) {
        model.receive(.speech(Speech(seq: 1, kind: .final, source: .orchestrator,
                                     text: "Done. All four agents now start when the app opens, and the one you used last keeps the focus.",
                                     relayCommandSeq: 2, agent: "george")))
    }

    func testRenderPlaybackAndAgentStates() throws {
        guard ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] != nil else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to export the playback and agent states")
        }
        // 07: a reply waiting for Play, with the beam.
        let waiting = sample()
        addReply(waiting)
        waiting.updateAgentStates(.init(activities: running, voice: .init(playback: [.george: .play])))
        XCTAssertEqual(waiting.screen(.george).face, .play)
        XCTAssertNotNil(waiting.screen(.george).waiting)
        try export(panel(waiting), as: "07-reply-waiting-to-play")

        // 08: preparing.
        let preparing = sample()
        addReply(preparing)
        preparing.updateAgentStates(.init(activities: running,
                                          voice: .init(preparing: .george, preparingCommandSeq: 2,
                                                       playback: [.george: .play])))
        XCTAssertEqual(preparing.screen(.george).face, .preparing)
        try export(panel(preparing), as: "08-preparing")

        // 09: speaking.
        let speaking = sample()
        addReply(speaking)
        var playing = running
        playing[.george] = .playing
        speaking.updateAgentStates(.init(activities: playing,
                                         voice: .init(playing: .george, playingCommandSeq: 2, playback: [.george: .stop])))
        XCTAssertEqual(speaking.screen(.george).face, .stop)
        XCTAssertNotNil(speaking.screen(.george).speakingID)
        try export(panel(speaking), as: "09-reply-playing")

        // 03: stopped, with Start.
        let stopped = sample()
        var off = running
        off[.george] = .off
        stopped.updateAgentStates(.init(activities: off))
        XCTAssertTrue(stopped.screen(.george).notRunning)
        try export(panel(stopped, canMessage: false, reason: "George is not running"), as: "03-not-running")

        // 02: starting up.
        let starting = sample()
        var startingUp = running
        startingUp[.george] = .starting
        starting.updateAgentStates(.init(activities: startingUp))
        XCTAssertEqual(starting.screen(.george).status, "Starting up")
        try export(panel(starting, canMessage: false, reason: "Starting George…"), as: "02-starting-up")

        // B and 04: working, with a spoken message waiting to send.
        // The elapsed time is read against the real clock, so the turn starts 72 s ago.
        var clock = Date().addingTimeInterval(-72)
        let working = sample(clock)
        working.now = { clock }
        working.refresh([AgentChatSessionSnapshot(agent: .george, turnActive: true, signals: .init(phase: .running))])
        clock = Date()
        working.noteSpoken("And put a Stop button in the notch too.", to: .george)
        var talking = running
        talking[.george] = .working
        working.updateAgentStates(.init(activities: talking))
        try export(panel(working), as: "B-working")
        working.updateAgentStates(.init(activities: talking, voice: .init(talking: .george)))
        XCTAssertEqual(working.screen(.george).face, .cancel)
        try export(panel(working), as: "04-waiting-to-send")
    }

    // MARK: Hosting

    private func panel(_ model: AgentChatModel, canMessage: Bool = true, reason: String? = nil) -> NSWindow {
        let tabs = SessionAgent.allCases.map {
            AppState.PMTab(id: "project:built-in#tab-\($0.slug)", agent: $0, name: $0.name, isLive: true,
                           isActive: $0 == .george)
        }
        let view = WorkspaceTerminalSurface(tabs: tabs, selectedID: "project:built-in#tab-george",
                                            tabStates: model.screen(.george).tabs, mode: .terminal) {
            AgentChatPanel(model: model, agent: .george, canMessage: canMessage, unavailableReason: reason,
                           workingDirectory: "/tmp")
        }
        .frame(width: 900, height: 620)
        .padding(12)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let size = NSSize(width: 924, height: 644)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        // Long enough for the rows and the beam's fade to settle.
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        return window
    }

    private func export(_ window: NSWindow, as name: String) throws {
        defer { window.close() }
        guard let directory = ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] else { return }
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("rr634-\(name).png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
