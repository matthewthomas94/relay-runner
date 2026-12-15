import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// RR-634: the Agents chat's playback, status and agent states, mirroring
/// Relay Remote's `AgentsScreenStateTests` and its dock's ReplayFace rules.
final class AgentChatScreenStateTests: XCTestCase {
    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        var sent: [Frame] = []
        var reachable = true
        func send(_ frame: Frame) -> Bool {
            guard reachable else { return false }
            sent.append(frame)
            return true
        }
        func connectIfNeeded() {}
        func close() {}
    }

    private let date = Date(timeIntervalSince1970: 1_000)
    private let running: [SessionAgent: AgentActivity] = [.puck: .ready, .isabella: .ready, .george: .ready, .sky: .ready]

    private func model(_ link: FakeLink = FakeLink(), at clock: @escaping () -> Date = { Date(timeIntervalSince1970: 2_000) })
        -> AgentChatModel {
        let model = AgentChatModel(store: AgentChatStore(directory: nil),
                                   link: link)
        model.now = clock
        return model
    }

    private func reply(_ text: String, seq: Int) -> AgentChatMessage {
        AgentChatMessage(role: .agent, text: text, date: date, commandSeq: seq, isFullMessage: true)
    }

    private func screen(_ agent: SessionAgent = .george, messages: [AgentChatMessage] = [],
                        unheard: [SessionAgent: [AgentChatMessage.ID]] = [:],
                        activities: [SessionAgent: AgentActivity]? = nil, workingOn: [SessionAgent: String] = [:],
                        voice: AgentChatVoiceSnapshot = AgentChatVoiceSnapshot()) -> AgentChatScreenState {
        AgentChatScreenState(agent: agent, messages: messages, unheard: unheard, activities: activities ?? running,
                             workingOn: workingOn, voice: voice)
    }

    // MARK: ReplayFace

    func testEachFaceInTheIPhonesOrder() {
        func face(talking: Bool = false, preparing: Bool = false, playing: Bool = false, play: Bool = false,
                  replay: Bool = false) -> AgentChatReplayFace? {
            AgentChatReplayFace.resolve(isTalking: talking, isPreparing: preparing, isPlaying: playing, canPlay: play,
                                        canReplay: replay)
        }
        XCTAssertEqual(face(talking: true, preparing: true, playing: true, play: true, replay: true), .cancel)
        XCTAssertEqual(face(preparing: true, playing: true, play: true, replay: true), .preparing)
        XCTAssertEqual(face(playing: true, play: true, replay: true), .stop)
        XCTAssertEqual(face(play: true, replay: true), .play)
        XCTAssertEqual(face(replay: true), .replay)
        XCTAssertNil(face(), "Hidden when none applies")
    }

    func testFacesCarryTheIPhonesLabels() {
        XCTAssertEqual(AgentChatReplayFace.cancel.label, "Cancel message")
        XCTAssertEqual(AgentChatReplayFace.preparing.label, "Preparing message")
        XCTAssertEqual(AgentChatReplayFace.stop.label, "Stop message")
        XCTAssertEqual(AgentChatReplayFace.play.label, "Play new message")
        XCTAssertEqual(AgentChatReplayFace.replay.label, "Replay message")
        XCTAssertNil(AgentChatReplayFace.preparing.icon, "Preparing draws its spinner")
        XCTAssertEqual(AgentChatReplayFace.stop.icon, .square)
    }

    func testTheScreensFaceFollowsTheMacsVoice() {
        XCTAssertNil(screen().face)
        XCTAssertEqual(screen(voice: .init(playback: [.george: .replay])).face, .replay)
        XCTAssertEqual(screen(voice: .init(playback: [.george: .play])).face, .play)
        // A reply playing, any agent's, reads Stop and stops that agent's speech.
        let other = screen(voice: .init(playing: .sky, playback: [.george: .play, .sky: .stop]))
        XCTAssertEqual(other.face, .stop)
        XCTAssertEqual(other.stopTarget, .sky)
        XCTAssertEqual(screen(voice: .init(preparing: .george)).face, .preparing)
        XCTAssertEqual(screen(voice: .init(talking: .george, playing: .sky)).face, .cancel)
        // Talking to another agent is not this agent's Cancel.
        XCTAssertEqual(screen(voice: .init(talking: .puck, playing: .sky)).face, .stop)
        // A stopped agent has the Start bar instead.
        XCTAssertNil(screen(activities: [.george: .off], voice: .init(playback: [.george: .replay])).face)
    }

    // MARK: Waiting reply

    func testPlayPlaysTheNewestWaitingReplyAndSkipsTheOlderOnes() {
        let first = reply("Looking.", seq: 1), second = reply("Found it.", seq: 2), third = reply("Done.", seq: 3)
        let messages = [first, second, third]
        let state = screen(messages: messages, unheard: [.george: [first.id, third.id]],
                           voice: .init(playback: [.george: .play]))
        XCTAssertEqual(state.waiting, .init(id: third.id, skipping: [first.id]))

        // Only while the speech queue holds a reply for the agent.
        XCTAssertNil(screen(messages: messages, unheard: [.george: [third.id]],
                            voice: .init(playback: [.george: .replay])).waiting)
        // Another agent's waiting reply is not this chat's.
        XCTAssertNil(screen(messages: messages, unheard: [.sky: [third.id]], voice: .init(playback: [.sky: .play])).waiting)
        // A reply that is playing is not waiting.
        let playing = screen(messages: messages, unheard: [.george: [second.id, third.id]],
                             voice: .init(playing: .george, playingCommandSeq: 3, playback: [.george: .play]))
        XCTAssertNil(playing.waiting)
        XCTAssertEqual(playing.speakingID, third.id)
    }

    func testTappingPlaySendsPlayAndForgetsTheSkippedReplies() throws {
        let link = FakeLink()
        let model = model(link)
        for (seq, text) in [(1, "Looking."), (2, "Done.")] {
            model.apply(.userTurn(text: "Turn \(seq)", source: .voice, commandSeq: seq, date: date), to: .george)
            link.onFrame?(.speech(Speech(seq: seq, kind: .final, source: .orchestrator, text: text,
                                         relayCommandSeq: seq, agent: "george")))
        }
        model.updateAgentStates(.init(activities: running, voice: .init(playback: [.george: .play])))
        let ids = model.messages(.george).filter { $0.role == .agent }.map(\.id)
        let waiting = try XCTUnwrap(model.screen(.george).waiting)
        XCTAssertEqual(waiting, .init(id: ids[1], skipping: [ids[0]]))

        model.play(.george, skipping: waiting.skipping)
        guard case .control(let control) = try XCTUnwrap(link.sent.last) else { return XCTFail("not a control") }
        XCTAssertEqual(control.action, .play)
        XCTAssertEqual(control.agent, "george")
        XCTAssertEqual(model.unheard[.george], [ids[1]], "The older reply never waits again")

        // Once it plays it is heard.
        model.updateAgentStates(.init(activities: running,
                                      voice: .init(playing: .george, playingCommandSeq: 2, playback: [.george: .stop])))
        XCTAssertNil(model.unheard[.george])
        XCTAssertEqual(model.screen(.george).speakingID, ids[1])
    }

    func testAReplyTheQueueNeverReportsStopsWaitingAfterTheGrace() {
        var clock = Date(timeIntervalSince1970: 2_000)
        let link = FakeLink()
        let model = model(link) { clock }
        link.onFrame?(.speech(Speech(seq: 1, kind: .final, source: .orchestrator, text: "Done.", relayCommandSeq: 4,
                                     agent: "puck")))
        model.updateAgentStates(.init(activities: running))
        XCTAssertEqual(model.unheard[.puck]?.count, 1, "The queue reports a new reply within the grace")
        clock = clock.addingTimeInterval(AgentChatModel.unheardGrace + 1)
        model.updateAgentStates(.init(activities: running))
        XCTAssertNil(model.unheard[.puck])
    }

    func testReplayAndStopSendTheirControlsForTheAgent() throws {
        let link = FakeLink()
        let model = model(link)
        model.replay(.isabella)
        model.stopPlayback(.sky)
        let actions = link.sent.compactMap { frame -> (ControlAction, String?)? in
            if case .control(let control) = frame { return (control.action, control.agent) }
            return nil
        }
        XCTAssertEqual(actions.map(\.0), [.replay, .stop])
        XCTAssertEqual(actions.map(\.1), ["isabella", "sky"])

        link.reachable = false
        model.play(.puck)
        XCTAssertEqual(model.messages(.puck).last?.text, "Couldn't reach Puck's session to play the reply.")
    }

    // MARK: Speaking and preparing meta

    func testTheReplyMetaReadsSpeakingThenPreparingThenItsTime() {
        XCTAssertEqual(AgentChatRow.replyMeta(agentName: "George", time: "4:11 pm",
                                              playback: .init(speaking: true)), "George · speaking")
        XCTAssertEqual(AgentChatRow.replyMeta(agentName: "George", time: "4:11 pm",
                                              playback: .init(preparing: true)), "George · preparing audio…")
        XCTAssertEqual(AgentChatRow.replyMeta(agentName: "George", time: "4:11 pm", playback: .init()),
                       "George · 4:11 pm")

        let older = reply("Old.", seq: 9), newer = reply("New.", seq: 9)
        let state = screen(messages: [older, newer], voice: .init(preparing: .george, preparingCommandSeq: 9))
        XCTAssertEqual(state.preparingID, newer.id, "Only the newest reply with the seq")
        XCTAssertNil(state.speakingID)
    }

    // MARK: Status line and agent states

    func testStatusLineOrder() {
        XCTAssertEqual(AgentChatScreenState.status(glyph: .listening, workingOn: "Tabs", replyWaiting: true), "Listening")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .playing, workingOn: "Tabs", replyWaiting: true), "Playing reply")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .off, workingOn: "Tabs", replyWaiting: true), "Not running")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .working, workingOn: "Tabs", replyWaiting: true, starting: true),
                       "Starting up")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .working, workingOn: "Tabs", replyWaiting: true), "Tabs")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .ready, workingOn: "", replyWaiting: true), "New reply")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .working, workingOn: nil, replyWaiting: false), "Working")
        XCTAssertEqual(AgentChatScreenState.status(glyph: .ready, workingOn: nil, replyWaiting: false), "Ready")
    }

    func testAgentStatesDriveTheStatusTheTabsAndTheBox() {
        let states = screen(activities: [.puck: .working, .isabella: .starting, .george: .ready, .sky: .off],
                            workingOn: [.puck: "Fixing the tab strip"],
                            voice: .init(talking: .isabella, playing: .puck, playback: [.george: .play]))
        XCTAssertEqual(states.tabs[.puck]?.glyph, .playing)
        XCTAssertEqual(states.tabs[.puck]?.status, "Playing reply")
        XCTAssertEqual(states.tabs[.isabella]?.glyph, .listening)
        XCTAssertEqual(states.tabs[.isabella]?.status, "Listening")
        // A queued reply shows the purple glyph on the tab; the line still says New reply.
        XCTAssertEqual(states.tabs[.george]?.glyph, .playing)
        XCTAssertEqual(states.status, "New reply")
        XCTAssertEqual(states.tabs[.sky]?.glyph, .off)
        XCTAssertEqual(states.tabs[.sky]?.status, "Not running")

        let starting = screen(.isabella, activities: [.isabella: .starting])
        XCTAssertEqual(starting.status, "Starting up")
        XCTAssertTrue(starting.isStarting)
        XCTAssertEqual(starting.tabs[.isabella]?.glyph, .working)

        let working = screen(.puck, activities: [.puck: .working], workingOn: [.puck: "Fixing the tab strip"])
        XCTAssertEqual(working.status, "Fixing the tab strip")

        let stopped = screen(.sky, activities: [.sky: .off])
        XCTAssertTrue(stopped.notRunning)
        XCTAssertEqual(stopped.status, "Not running")
        // Before the first refresh nothing is known: no Start bar flashes in.
        XCTAssertFalse(screen(.sky, activities: [:]).notRunning)
    }

    // MARK: Working indicator

    func testElapsedReadsSecondsThenMinutesThenHours() {
        XCTAssertEqual(AgentChatModel.elapsed(-3), "0s")
        XCTAssertEqual(AgentChatModel.elapsed(12), "12s")
        XCTAssertEqual(AgentChatModel.elapsed(72), "1m 12s")
        XCTAssertEqual(AgentChatModel.elapsed(3_900), "1h 5m")
    }

    func testWorkingSinceStartsWithTheTurnAndClearsAfter() {
        var clock = Date(timeIntervalSince1970: 3_000)
        let model = model { clock }
        let running = AgentChatSessionSnapshot(agent: .george, turnActive: true, signals: .init(phase: .running))
        model.refresh([running])
        XCTAssertEqual(model.workingSince[.george], clock)
        let started = clock
        clock = clock.addingTimeInterval(72)
        model.refresh([running])
        XCTAssertEqual(model.workingSince[.george], started, "The turn keeps its start")
        model.refresh([AgentChatSessionSnapshot(agent: .george, turnActive: false, signals: .init(phase: .running))])
        XCTAssertNil(model.workingSince[.george])
    }

    /// The user, 2026-12-15: "working" went before the agent had finished.
    /// A turn in the journal keeps the row until its final message, or until
    /// a provider with no active turn has been quiet a while (an interrupt
    /// writes no final).
    func testWorkingLastsUntilTheTurnsFinalMessage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("working-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl")
        var clock = Date(timeIntervalSince1970: 6_000)
        let model = model { clock }
        func session(active: Bool, output: Date?) -> AgentChatSessionSnapshot {
            AgentChatSessionSnapshot(agent: .sky, journalPath: journal.path, turnActive: active,
                                     signals: .init(phase: .running, lastOutputAt: output))
        }
        func write(_ lines: [String]) throws {
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: journal)
        }
        model.refresh([session(active: false, output: nil)])
        clock = clock.addingTimeInterval(1)
        let user = #"{"at":6001,"kind":"user","origin":"relay","relay_command_seq":40,"text":"Fix it"}"#
        try write([user])
        model.refresh([session(active: true, output: clock)])
        XCTAssertTrue(model.isWorking(.sky))

        // The turn store lets go early, but the provider is still drawing.
        clock = clock.addingTimeInterval(20)
        model.refresh([session(active: false, output: clock.addingTimeInterval(-1))])
        XCTAssertTrue(model.isWorking(.sky), "Still working until the final message")

        // The final message ends it.
        clock = clock.addingTimeInterval(1)
        try write([user, #"{"at":6022,"kind":"final","text":"Done."}"#])
        model.refresh([session(active: false, output: clock)])
        XCTAssertFalse(model.isWorking(.sky))

        // An interrupted turn has no final: a quiet provider has finished.
        clock = clock.addingTimeInterval(5)
        try write([user, #"{"at":6022,"kind":"final","text":"Done."}"#,
                   #"{"at":6027,"kind":"user","origin":"manual","text":"Another"}"#])
        model.refresh([session(active: false, output: clock)])
        XCTAssertTrue(model.isWorking(.sky))
        clock = clock.addingTimeInterval(AgentChatModel.openTurnQuiet + 1)
        model.refresh([session(active: false, output: clock.addingTimeInterval(-AgentChatModel.openTurnQuiet - 1))])
        XCTAssertFalse(model.isWorking(.sky))
    }

    /// One spoken message can reach the agent in parts that share its
    /// command: each part joins the bubble instead of being dropped.
    func testLaterPartsOfOneSpokenMessageJoinItsBubble() {
        var transcript = AgentChatTranscript()
        let date = Date(timeIntervalSince1970: 8_000)
        XCTAssertTrue(transcript.apply(.userTurn(text: "It lags. Um yeah, try", source: .voice, commandSeq: 288, date: date)))
        XCTAssertTrue(transcript.apply(.userTurn(text: "fix the lag as well.", source: .voice, commandSeq: 288, date: date)))
        XCTAssertFalse(transcript.apply(.userTurn(text: "fix the lag as well.", source: .voice, commandSeq: 288, date: date)),
                       "the journal read twice")
        XCTAssertEqual(transcript.messages.map(\.text), ["It lags. Um yeah, try fix the lag as well."])
        // A message sent from the chat shows its own text, not the file list the agent read.
        XCTAssertTrue(transcript.apply(.userTurn(text: "Look", source: .chat, commandSeq: 300, date: date)))
        XCTAssertFalse(transcript.apply(.userTurn(text: "Look\n\nI attached a file.", source: .chat, commandSeq: 300, date: date)))
        XCTAssertEqual(transcript.messages.last?.text, "Look")
    }

    func testCompactionShowsInTheChatAsOneRow() throws {
        let started = try XCTUnwrap(AgentChatEvent.journalLine(Data(#"{"at":7000,"kind":"compaction","stage":"started","text":"","trigger":"auto"}"#.utf8)))
        let finished = try XCTUnwrap(AgentChatEvent.journalLine(Data(#"{"at":7060,"kind":"compaction","stage":"finished","text":""}"#.utf8)))
        var transcript = AgentChatTranscript()
        XCTAssertTrue(transcript.apply(started))
        XCTAssertEqual(transcript.messages.map(\.text), ["Compacting the conversation…"])
        XCTAssertEqual(transcript.messages.first?.status, .compaction)
        XCTAssertTrue(transcript.apply(finished))
        XCTAssertEqual(transcript.messages.map(\.text), ["Compacted the conversation"], "The row says it is done")
        XCTAssertEqual(AgentChatRow.icon(.compaction), .layers)
    }

    // MARK: Message sources

    func testUserMetaNamesWhereEachMessageCameFrom() {
        func meta(_ source: AgentChatMessage.Source?, pending: Bool? = nil) -> String {
            AgentChatMessage(role: .user, text: "hi", date: date, source: source, pending: pending).userMeta(time: "4:09 pm")
        }
        XCTAssertEqual(meta(.chat), "You · 4:09 pm")
        XCTAssertEqual(meta(nil), "You · 4:09 pm")
        XCTAssertEqual(meta(.phone), "You · phone · 4:09 pm")
        XCTAssertEqual(meta(.voice), "You · voice · 4:09 pm")
        XCTAssertEqual(meta(.terminal), "You · terminal · 4:09 pm")
        XCTAssertEqual(meta(.voice, pending: true), "You · Waiting to send")
    }

    func testASpokenMessageWaitsUntilItsAgentTakesIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rr634-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl").path
        var clock = Date(timeIntervalSince1970: 5_000)
        let model = model { clock }

        model.noteSpoken("  And put a Stop button in the notch too. ", to: .george)
        model.noteSpoken("   ", to: .george)
        let feed = model.feed(.george)
        XCTAssertEqual(feed.map(\.text), ["And put a Stop button in the notch too."])
        XCTAssertEqual(feed.first?.pending, true)
        XCTAssertEqual(feed.first?.source, .voice)
        XCTAssertTrue(model.messages(.george).isEmpty, "Waiting rows are not part of the saved chat")

        // The provider takes it: the waiting row goes and the turn is filed.
        let session = AgentChatSessionSnapshot(agent: .george, journalPath: journal, signals: .init(phase: .running))
        model.refresh([session])
        clock = clock.addingTimeInterval(2)
        let line = #"{"at":5002,"kind":"user","origin":"relay","relay_command_seq":12,"text":"And put a Stop button in the notch too."}"#
        try Data((line + "\n").utf8).write(to: URL(fileURLWithPath: journal))
        model.refresh([session])
        XCTAssertEqual(model.feed(.george).map(\.pending), [nil])
        XCTAssertEqual(model.feed(.george).first?.userMeta(time: "t"), "You · voice · t")

        // One that is never taken stops waiting after the limit.
        model.noteSpoken("Lost on the way", to: .sky)
        clock = clock.addingTimeInterval(AgentChatModel.pendingLimit + 1)
        model.updateAgentStates(AgentChatAgentStates())
        XCTAssertTrue(model.feed(.sky).isEmpty)
    }

    /// The user, 2026-12-15: a voice turn that went straight through also
    /// stayed below as "Waiting to send". A turn the agent takes clears every
    /// row spoken before it, not only the oldest.
    func testATakenVoiceTurnClearsEveryRowSpokenBeforeIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rr634b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl").path
        var clock = Date(timeIntervalSince1970: 5_000)
        let model = model { clock }
        let session = AgentChatSessionSnapshot(agent: .sky, journalPath: journal, signals: .init(phase: .running))
        model.refresh([session])

        model.noteSpoken("One that went elsewhere", to: .sky)
        clock = clock.addingTimeInterval(3)
        model.noteSpoken("Why did I get Puck?", to: .sky)
        clock = clock.addingTimeInterval(1)
        let line = #"{"at":5003.4,"kind":"user","origin":"relay","relay_command_seq":281,"text":"Why did I get Puck?"}"#
        try Data((line + "\n").utf8).write(to: URL(fileURLWithPath: journal))
        model.refresh([session])

        XCTAssertEqual(model.feed(.sky).map(\.text), ["Why did I get Puck?"])
        XCTAssertEqual(model.feed(.sky).map(\.pending), [nil], "Nothing left waiting")

        // A row spoken after the turn the agent took still waits.
        clock = clock.addingTimeInterval(5)
        model.noteSpoken("Still on its way", to: .sky)
        XCTAssertEqual(model.feed(.sky).last?.pending, true)
    }

    // MARK: Beam

    func testTheBeamHoldsStillUnderReduceMotionAndSwellsWithinItsFloor() {
        XCTAssertEqual(AgentChatPlaybackBeam.mode(active: false, reduceMotion: false), .hidden)
        XCTAssertEqual(AgentChatPlaybackBeam.mode(active: true, reduceMotion: true), .still)
        XCTAssertEqual(AgentChatPlaybackBeam.mode(active: true, reduceMotion: false), .moving)
        for step in 0..<40 {
            let swell = AgentChatPlaybackBeam.swell(at: Double(step) / 40, time: Double(step) * 0.37)
            XCTAssertTrue((0...1).contains(swell))
            XCTAssertGreaterThanOrEqual(AgentChatPlaybackBeam.window(swell: swell), AgentChatPlaybackBeam.windowFloor)
        }
        XCTAssertEqual(AgentChatPlaybackBeam.blobs.count, 9)
        XCTAssertEqual(AgentChatPlaybackBeam.blobs.first?.rgb, 0x5342DC)
        // The iPhone's beam exactly at phone widths; wider Mac replies stretch the blobs.
        XCTAssertEqual(AgentChatPlaybackBeam.horizontalStretch(width: 280), 1)
        XCTAssertEqual(AgentChatPlaybackBeam.horizontalStretch(width: 640), 2)
    }
}
