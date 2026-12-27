import Foundation
import Network
import RelayAgentOrb
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import RelayRemote

/// A scripted Mac over the kit's `RemoteTransport`: the test delivers frames
/// and reads what the phone sent. The kit's own `FakeMac` lives in its test
/// target, which the app's tests cannot import.
private final class ScriptedConnection: RemoteConnection, @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var sent: [Data] = []

    init() {
        (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func send(_ line: Data) { lock.withLock { sent.append(line) } }
    func close() { continuation.finish() }

    func deliver(_ frame: Frame) {
        continuation.yield(try! FrameCodec.encode(frame).dropLast())
    }

    var sentFrames: [Frame] { lock.withLock { sent }.compactMap { try? FrameCodec.decode($0) } }
}

private final class ScriptedTransport: RemoteTransport, @unchecked Sendable {
    let connection = ScriptedConnection()

    func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
        connection
    }
}

@MainActor
final class AgentsTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var keychain: KeychainStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString)")
        suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        keychain = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
        try? keychain.delete("device-key.ed25519")
        try? keychain.delete("device-key.secure-enclave-p256")
    }

    private func model() -> AgentsModel {
        AgentsModel(store: ChatStore(directory: directory), defaults: defaults)
    }

    // MARK: - The Mac chat's work

    private func work(_ row: String?, _ states: [WorkStep.State], working: Bool,
                      compaction: String? = nil) -> Frame {
        .agentWork(AgentWork(agent: "sky", rowId: row,
                             steps: states.enumerated().map { WorkStep(id: "\($0.offset)", verb: "Ran",
                                                                       target: "swift test", state: $0.element) },
                             working: working, compaction: compaction, compactionId: compaction == nil ? nil : "c1"))
    }

    /// A turn's tool calls join the chat as one row that grows, a new row
    /// starts after the messages since, and a turn that ends leaves none running.
    func testTheMacsToolCallsJoinTheChatAsRows() {
        let agents = model()
        agents.receive(work("r1", [.running], working: true))
        XCTAssertEqual(agents.chat("sky").count, 1)
        XCTAssertEqual(agents.chat("sky")[0].tools?.map(\.state), [.running])
        agents.receive(work("r1", [.done, .running], working: true))
        XCTAssertEqual(agents.chat("sky").count, 1, "the same row grows")
        XCTAssertEqual(agents.chat("sky")[0].tools?.count, 2)
        XCTAssertEqual(agents.work["sky"]?.working, true)

        agents.receive(.speech(Speech(seq: 1, kind: .progress, source: .orchestrator, text: "Halfway.", agent: "sky")))
        agents.receive(work("r2", [.running], working: true))
        XCTAssertEqual(agents.chat("sky").map(\.role), [.status, .agent, .status])
        XCTAssertEqual(agents.chat("sky")[0].tools?.map(\.state), [.done, .done], "the row before it ended")

        agents.receive(work("r2", [.running], working: false))
        XCTAssertEqual(agents.chat("sky")[2].tools?.map(\.state), [.done], "the turn ended")

        // A connection that brings an old turn's row while idle adds nothing.
        agents.receive(work("old", [.done], working: false))
        XCTAssertEqual(agents.chat("sky").count, 3)
        // It survives a relaunch.
        XCTAssertEqual(model().chat("sky").last?.macRowId, "r2")
    }

    /// The Mac's compaction row shows, and turns from compacting to compacted.
    func testACompactionShowsAndFinishes() {
        let agents = model()
        agents.receive(work(nil, [], working: false, compaction: "Compacting the conversation…"))
        agents.receive(work(nil, [], working: false, compaction: "Compacted the conversation"))
        XCTAssertEqual(agents.chat("sky").map(\.text), ["Compacted the conversation"])
    }

    func testToolCallsAreSummedUpAsOnTheMac() {
        let steps = ["Ran", "Read", "Ran", "Edited"].enumerated().map {
            WorkStep(id: "\($0.offset)", verb: $0.element, target: "x", state: .done)
        }
        XCTAssertEqual(WorkSummary.summary(steps), "Ran 2 commands, read 1 file and edited 1 file")
        XCTAssertEqual(WorkSummary.headline([WorkStep(id: "1", verb: "Read", target: "a.swift")]), "Read a.swift")
        XCTAssertEqual(WorkSummary.elapsed(72), "1m 12s")
        XCTAssertEqual(LimitRing.lit(42), 5)
        XCTAssertEqual(LimitRing.lit(0), 0)
    }

    // MARK: - RR-638: a voice turn is one reply

    private func speech(_ seq: Int, _ kind: SpeechKind, _ source: SpeechSource, _ text: String, command: Int?,
                        corrects: Bool? = nil) -> Frame {
        .speech(Speech(seq: seq, kind: kind, source: source, text: text, relayCommandSeq: command,
                       agent: "sky", correctsAcknowledgement: corrects))
    }

    func testAcknowledgementThenFinalIsOneMessageWithBoth() {
        let agents = model()
        agents.receive(speech(1, .handoff, .messenger, "On it.", command: 7))
        XCTAssertEqual(agents.chat("sky").map(\.text), ["On it."])
        agents.receive(speech(2, .final, .orchestrator, "Done, the build is green.", command: 7))
        let chat = agents.chat("sky")
        XCTAssertEqual(chat.map(\.text), ["Done, the build is green."])
        XCTAssertEqual(chat[0].acknowledgement, "On it.")
        XCTAssertEqual(chat[0].seq, 2, "Play follows the final")
        XCTAssertEqual(agents.agent(ofSeq: 1), "sky")
        XCTAssertEqual(agents.agent(ofSeq: 2), "sky")
    }

    func testCorrectingFinalKeepsTheAcknowledgementAsAMutedLine() {
        let agents = model()
        agents.receive(speech(1, .handoff, .messenger, "Checking the History tab.", command: 7))
        agents.receive(speech(2, .final, .orchestrator, "It was the Notes tab.", command: 7, corrects: true))
        let chat = agents.chat("sky")
        XCTAssertEqual(chat.count, 1)
        XCTAssertEqual(chat[0].text, "It was the Notes tab.")
        XCTAssertEqual(chat[0].acknowledgement, "Checking the History tab.")
    }

    func testAnswerWithNoFinalStaysAsTheReply() {
        let agents = model()
        agents.receive(speech(1, .final, .messenger, "It is the Agents tab.", command: 9))
        XCTAssertEqual(agents.chat("sky").map(\.text), ["It is the Agents tab."])
        agents.receive(speech(1, .final, .messenger, "It is the Agents tab.", command: 9))
        XCTAssertEqual(agents.chat("sky").count, 1, "A replay is not a second message")
    }

    func testRepliesForDifferentCommandsNeverMerge() {
        let agents = model()
        agents.receive(speech(1, .handoff, .messenger, "On it.", command: 7))
        agents.receive(speech(2, .handoff, .messenger, "Looking.", command: 8))
        agents.receive(speech(3, .final, .orchestrator, "First done.", command: 7))
        agents.receive(speech(4, .final, .orchestrator, "Second done.", command: 8))
        XCTAssertEqual(agents.chat("sky").map(\.text), ["First done.", "Second done."])
    }

    func testAnAcknowledgementAfterTheFinalJoinsIt() {
        let agents = model()
        agents.receive(speech(2, .final, .orchestrator, "Done.", command: 7))
        agents.receive(speech(1, .handoff, .messenger, "On it.", command: 7))
        XCTAssertEqual(agents.chat("sky").map(\.text), ["Done."])
        XCTAssertEqual(agents.chat("sky")[0].acknowledgement, "On it.")
    }

    func testGroupedReplySurvivesARelaunch() {
        let first = model()
        first.receive(speech(1, .handoff, .messenger, "Checking.", command: 7))
        first.receive(speech(2, .final, .orchestrator, "Different.", command: 7, corrects: true))
        let second = model()
        XCTAssertEqual(second.chat("sky").count, 1)
        XCTAssertEqual(second.chat("sky")[0].acknowledgement, "Checking.")
    }

    /// A session welcomed by the scripted Mac, feeding `agents` as the app does.
    private func connect(_ agents: AgentsModel) async throws -> (RemoteSession, ScriptedConnection) {
        let key = try DeviceKeyStore.loadOrCreate(in: keychain)
        let configuration = SessionConfiguration(
            deviceID: "phone-1", deviceName: "iPhone", appVersion: "0.1",
            credentials: SSHCredentials(user: "me", privateKey: key.privateKey,
                                        pinnedHostKeys: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"]))
        let transport = ScriptedTransport()
        let environment = SessionEnvironment(
            now: { 0 }, sleep: { _, _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            random: { $0.upperBound }, wallClock: { 0 })
        let session = RemoteSession(configuration: configuration, transport: transport,
                                    endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]),
                                    environment: environment, log: .silent)
        agents.session = session
        session.onInbound = { [weak agents] frame in agents?.receive(frame) }
        session.start()
        let connection = transport.connection
        await eventually { connection.sentFrames.contains { if case .hello = $0 { return true } else { return false } } }
        connection.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, resumedFrom: nil, dropped: false)))
        await eventually { session.state == .connected }
        return (session, connection)
    }

    private func eventually(timeout: Double = 3, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met in \(timeout)s", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    private func speech(_ seq: Int, _ text: String, agent: String? = nil) -> Frame {
        .speech(Speech(seq: seq, kind: .final, source: .orchestrator, text: text, agent: agent))
    }

    // MARK: - Chats

    func testEachAgentHasItsOwnChatAndRepliesAreFiledByAgent() async throws {
        let agents = model()
        agents.select("george")
        let (_, mac) = try await connect(agents)

        XCTAssertTrue(agents.send("Cut a release"))
        let utterance = mac.sentFrames.compactMap { frame -> Utterance? in
            if case .utterance(let utterance) = frame { return utterance } else { return nil }
        }.last
        XCTAssertEqual(utterance?.agent, "george")
        XCTAssertEqual(utterance?.text, "Cut a release")
        XCTAssertEqual(agents.chat("george").map(\.text), ["Cut a release"])

        mac.deliver(speech(1, "Puck here.", agent: "puck"))
        await eventually { !agents.chat("puck").isEmpty }
        XCTAssertEqual(agents.chat("puck").map(\.text), ["Puck here."])
        XCTAssertEqual(agents.chat("george").map(\.text), ["Cut a release"], "Puck's reply stays out of George's chat")
        XCTAssertTrue(agents.marked.contains("puck"), "a reply for another agent marks its tab")
        XCTAssertEqual(agents.agent(ofSeq: 1), "puck")

        // A Mac before RR-534 sends untagged replies: the active agent owns them,
        // or the selected agent when it reports none.
        mac.deliver(speech(2, "Untagged, nobody active."))
        await eventually { agents.chat("george").count == 2 }
        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "sky",
                                               runningAgents: ["sky"])))
        mac.deliver(speech(3, "Untagged, Sky active."))
        await eventually { !agents.chat("sky").isEmpty }
        XCTAssertEqual(agents.chat("sky").map(\.text), ["Untagged, Sky active."])

        mac.deliver(.status(Status(seq: 4, text: "Created RR-531 in relay-runner", agent: "george")))
        await eventually { agents.chat("george").count == 3 }
        XCTAssertEqual(agents.chat("george").last?.role, .status)

        agents.select("puck")
        XCTAssertFalse(agents.marked.contains("puck"), "opening the tab clears its mark")
    }

    func testHistorySurvivesARelaunchCappedAt200PerAgent() {
        let agents = model()
        for seq in 1...230 { agents.receive(speech(seq, "Reply \(seq)", agent: "isabella")) }
        agents.receive(speech(231, "For Sky", agent: "sky"))
        agents.select("isabella")
        XCTAssertEqual(agents.chat("isabella").count, ChatStore.limit)

        let relaunched = model()
        XCTAssertEqual(relaunched.selected, "isabella", "the selected agent persists")
        XCTAssertEqual(relaunched.chat("isabella").count, 200)
        XCTAssertEqual(relaunched.chat("isabella").first?.text, "Reply 31")
        XCTAssertEqual(relaunched.chat("isabella").last?.text, "Reply 230")
        XCTAssertEqual(relaunched.chat("sky").map(\.text), ["For Sky"])
        XCTAssertEqual(relaunched.chat("puck"), [])

        // A replay after the relaunch does not file a reply twice.
        relaunched.receive(speech(230, "Reply 230", agent: "isabella"))
        XCTAssertEqual(relaunched.chat("isabella").count, 200)
        XCTAssertEqual(relaunched.chat("isabella").last?.seq, 230)
    }

    func testAnUnknownSavedSelectionFallsBackToPuck() {
        defaults.set("nobody", forKey: AgentsModel.selectionKey)
        XCTAssertEqual(model().selected, "puck")
        let agents = model()
        agents.select("nobody")
        XCTAssertEqual(agents.selected, "puck")
    }

    // MARK: - State mapping

    func testTabGlyphsFollowTheMacsPerAgentState() async throws {
        let agents = model()
        let (session, mac) = try await connect(agents)
        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "george",
                                               runningAgents: ["isabella", "george", "sky"], agents: [
            AgentStatus(agent: "puck", running: false, state: .off),
            AgentStatus(agent: "isabella", running: false, state: .starting),
            AgentStatus(agent: "george", running: true, state: .ready),
            AgentStatus(agent: "sky", running: true, state: .working),
        ])))
        await eventually { session.agents.count == 4 }
        agents.update(MacSessionStatus(session))
        XCTAssertEqual(AgentsModel.slugs.map { agents.glyph(for: $0, talking: nil, playing: nil) },
                       [.off, .working, .ready, .working])
        XCTAssertTrue(agents.isStopped("puck"))
        XCTAssertFalse(agents.isStopped("isabella"))

        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "george",
                                               runningAgents: ["isabella", "george", "sky"], agents: [
            AgentStatus(agent: "puck", running: false, state: .off),
            AgentStatus(agent: "isabella", running: true, state: .listening),
            AgentStatus(agent: "george", running: true, state: .playing),
            AgentStatus(agent: "sky", running: true, state: .ready),
        ])))
        await eventually { session.agents.first { $0.agent == "george" }?.state == .playing }
        agents.update(MacSessionStatus(session))
        XCTAssertEqual(AgentsModel.slugs.map { agents.glyph(for: $0, talking: nil, playing: nil) },
                       [.off, .listening, .playing, .ready])

        // The phone's own talking and playback win over the Mac's report.
        XCTAssertEqual(agents.glyph(for: "sky", talking: "sky", playing: nil), .listening)
        XCTAssertEqual(agents.glyph(for: "puck", talking: nil, playing: "puck"), .playing)

        // Losing the Mac keeps the last states under the banner.
        session.stop()
        agents.update(MacSessionStatus(connection: .waiting(retryIn: 1), appUnavailable: false, mac: nil, error: nil))
        XCTAssertEqual(agents.reachability, .unreachable)
        XCTAssertEqual(agents.glyph(for: "sky", talking: nil, playing: nil), .ready)
        agents.update(MacSessionStatus(connection: .connecting, appUnavailable: false, mac: nil, error: nil))
        XCTAssertEqual(agents.reachability, .unreachable, "the banner stays while reconnecting")
        agents.update(MacSessionStatus(connection: .idle, appUnavailable: true, mac: nil, error: nil))
        XCTAssertEqual(agents.reachability, .appNotRunning)
    }

    /// The header's work style switch (user, 2026-11-28): it shows the Mac's
    /// style, sends a change, shows the choice at once and settles on the Mac's.
    func testTheWorkStyleSwitchSendsTheChangeAndShowsItAtOnce() async throws {
        let agents = model()
        var clock = Date(timeIntervalSince1970: 1000)
        agents.now = { clock }
        let (session, mac) = try await connect(agents)
        func report(_ georgeStyle: String) async {
            mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, agents: [
                AgentStatus(agent: "puck", running: true, state: .ready, workStyle: "auto"),
                AgentStatus(agent: "george", running: true, state: .ready, workStyle: georgeStyle),
            ])))
            await eventually { session.agents.first { $0.agent == "george" }?.workStyle == georgeStyle }
            agents.update(MacSessionStatus(session))
        }
        await report("auto")
        XCTAssertEqual(agents.workStyle("george"), "auto")
        XCTAssertNil(agents.workStyle("sky"), "no switch for an agent the Mac gives no style")

        agents.setWorkStyle("direct", for: "george")
        await eventually { mac.sentFrames.contains { if case .settingsCommand = $0 { return true } else { return false } } }
        let set = mac.sentFrames.compactMap { frame -> SettingsCommand? in
            if case .settingsCommand(let command) = frame { return command } else { return nil }
        }
        XCTAssertEqual(set.map(\.agent), ["george"])
        XCTAssertEqual(set.map(\.workStyle), ["direct"])
        XCTAssertEqual(set.first?.action, .set)
        XCTAssertEqual(agents.workStyle("george"), "direct", "the choice shows before the Mac answers")

        await report("auto")
        XCTAssertEqual(agents.workStyle("george"), "direct", "an older report does not undo it")
        await report("direct")
        XCTAssertEqual(agents.workStyle("george"), "direct")

        agents.setWorkStyle("orchestrated", for: "george")
        clock.addTimeInterval(AgentsModel.workStyleWait + 1)
        await report("direct")
        XCTAssertEqual(agents.workStyle("george"), "direct", "a change the Mac never takes falls back to its style")
    }

    func testRunningAgentsFromAMacWithoutPerAgentState() {
        func activity(_ slug: String, _ phase: SessionPhase, running: [String]?, active: String?) -> AgentActivity {
            AgentsModel.activity(of: slug, in: MacSessionStatus(
                connection: .connectedToApp, appUnavailable: false,
                mac: SessionState(appRunning: true, session: phase, activeAgent: active, runningAgents: running),
                error: nil))
        }
        XCTAssertEqual(activity("george", .ready, running: ["puck", "george"], active: "puck"), .ready)
        XCTAssertEqual(activity("sky", .ready, running: ["puck", "george"], active: "puck"), .off)
        XCTAssertEqual(activity("puck", .starting, running: ["puck"], active: "puck"), .starting)
        XCTAssertEqual(activity("puck", .noSession, running: nil, active: nil), .off)
        XCTAssertEqual(activity("sky", .ready, running: nil, active: nil), .ready, "a Mac that names no agents")
    }

    // MARK: - Starting an agent

    func testStartAndMessagingAStoppedAgentStartIt() async throws {
        let agents = model()
        agents.select("puck")
        let (session, mac) = try await connect(agents)
        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "george",
                                               runningAgents: ["george"])))
        await eventually { session.macSession?.runningAgents == ["george"] }
        agents.update(MacSessionStatus(session))
        XCTAssertTrue(AgentsScreenState(agents: agents, voice: VoiceSnapshot(), talkMode: .hold).notRunning)

        agents.start("puck")
        let start = mac.sentFrames.compactMap { frame -> SessionCommand? in
            if case .sessionCommand(let command) = frame, command.action == .start { return command } else { return nil }
        }
        XCTAssertEqual(start.last?.agent, "puck")
        XCTAssertNil(start.last?.projectId, "no project: the Mac's general-tasks project")
        XCTAssertEqual(agents.glyph(for: "puck", talking: nil, playing: nil), .working, "starting spins")
        XCTAssertFalse(agents.isStopped("puck"))

        agents.select("isabella")
        XCTAssertTrue(agents.send("Hi Isabella"))
        let frames = mac.sentFrames
        let startIndex = frames.lastIndex { if case .sessionCommand(let c) = $0 { return c.agent == "isabella" } else { return false } }
        let utteranceIndex = frames.lastIndex { if case .utterance(let u) = $0 { return u.agent == "isabella" } else { return false } }
        XCTAssertNotNil(startIndex, "sending to a stopped agent starts it")
        XCTAssertNotNil(utteranceIndex)
        XCTAssertLessThan(startIndex ?? .max, utteranceIndex ?? .min)

        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "george",
                                               runningAgents: ["puck", "george"])))
        await eventually { session.macSession?.runningAgents == ["puck", "george"] }
        agents.update(MacSessionStatus(session))
        XCTAssertEqual(agents.glyph(for: "puck", talking: nil, playing: nil), .ready, "the dot split into four")
        XCTAssertEqual(agents.glyph(for: "isabella", talking: nil, playing: nil), .working, "still starting")
    }

    // MARK: - Playback and talking

    func testQueueModeShowsTheSelectedAgentsWaitingReplyAndPlaybackMarksItsAgent() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(5, "For Puck", agent: "puck"))
        agents.receive(speech(6, "George one", agent: "george"))
        agents.receive(speech(7, "George two", agent: "george"))

        let waiting = AgentsScreenState(agents: agents, voice: VoiceSnapshot(waitingSeqs: [5, 6, 7]), talkMode: .hold)
        XCTAssertEqual(waiting.waiting?.seq, 7)
        XCTAssertEqual(waiting.waiting?.skipping, [6])
        XCTAssertEqual(waiting.feed.map(\.text), ["George one", "George two"],
                       "every waiting reply shows in the chat as a bubble at once")
        XCTAssertEqual(waiting.orb.state, .idle)
        let glyphs = Dictionary(uniqueKeysWithValues: waiting.tabs.map { ($0.slug, $0.glyph) })
        XCTAssertEqual(glyphs["puck"], .playing, "an agent with a reply waiting shows the purple glyph, as on the Mac")
        XCTAssertEqual(glyphs["george"], .playing)
        XCTAssertNotEqual(glyphs["isabella"], .playing, "no reply waiting")
        let nothingWaiting = AgentsScreenState(agents: agents, voice: VoiceSnapshot(), talkMode: .hold)
        XCTAssertNotEqual(nothingWaiting.tabs.first { $0.slug == "george" }?.glyph, .playing, "played replies clear it")

        let playingPuck = AgentsScreenState(agents: agents, voice: VoiceSnapshot(playingSeq: 5), talkMode: .hold)
        XCTAssertNil(playingPuck.waiting)
        XCTAssertEqual(playingPuck.tabs.first { $0.slug == "puck" }?.glyph, .playing)
        XCTAssertTrue(playingPuck.tabs.first { $0.slug == "puck" }?.marked == true)
        XCTAssertEqual(playingPuck.orb.state, .idle, "the header follows only the selected agent")
        XCTAssertEqual(playingPuck.orbVoice, .none)

        let playingGeorge = AgentsScreenState(agents: agents, voice: VoiceSnapshot(playingSeq: 7), talkMode: .hold)
        XCTAssertEqual(playingGeorge.orb.state, .responding)
        XCTAssertEqual(playingGeorge.orbVoice, .speech, "the phone plays the reply")
        XCTAssertEqual(playingGeorge.speakingSeq, 7)
        XCTAssertEqual(playingGeorge.feed.map(\.text), ["George one", "George two"])

        let talking = AgentsScreenState(agents: agents, voice: VoiceSnapshot(isTalking: true, transcript: "Hi"),
                                        talkMode: .toggle)
        XCTAssertEqual(talking.orb.state, .listening)
        XCTAssertEqual(talking.orbVoice, .microphone, "the phone is the voice input")
        XCTAssertEqual(talking.tabs.first { $0.slug == "george" }?.glyph, .listening)
        XCTAssertEqual(talking.transcript, "Hi")
    }

    func testAReplyReusingAnOldSeqAfterAMacRestartWaitsAsItself() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(6, "Old George reply", agent: "george"))
        // The Mac restarted and its numbering began again.
        agents.receive(speech(6, "New George reply", agent: "george"))

        let state = AgentsScreenState(agents: agents, voice: VoiceSnapshot(waitingSeqs: [6]), talkMode: .hold)
        XCTAssertEqual(state.feed.map(\.text), ["Old George reply", "New George reply"],
                       "the older reply stays in the chat")
        XCTAssertEqual(state.waiting?.seq, 6)
    }

    func testTheDockReadsPlayForAnUnplayedReplyThenReplay() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(5, "For Puck", agent: "puck"))
        agents.receive(speech(6, "For George", agent: "george"))

        func face(_ voice: VoiceSnapshot) -> AgentDock.ReplayFace {
            let state = AgentsScreenState(agents: agents, voice: voice, talkMode: .hold)
            return AgentDock(text: .constant(""), placeholder: "", isTalking: state.isTalking,
                             canPlay: state.waiting != nil, isPlaying: state.isPlaying,
                             isPreparing: state.isPreparing, isPlayRefused: state.isPlayRefused).replayFace
        }

        XCTAssertEqual(face(VoiceSnapshot(waitingSeqs: [5, 6])), .play, "George's reply has not played")
        XCTAssertEqual(face(VoiceSnapshot(playingSeq: 6, waitingSeqs: [5])), .stop, "while it plays it reads Stop")
        XCTAssertEqual(face(VoiceSnapshot(waitingSeqs: [5])), .replay, "once played it reads Replay")
        XCTAssertEqual(face(VoiceSnapshot(playingSeq: 5)), .stop, "another agent's reply playing reads Stop too")
        XCTAssertEqual(face(VoiceSnapshot(isTalking: true, waitingSeqs: [6])), .cancel, "talking still reads Cancel")
        XCTAssertEqual(face(VoiceSnapshot(waitingSeqs: [5], isPreparing: true)), .preparing,
                       "a pressed Replay reads Preparing until its audio starts")
        XCTAssertEqual(face(VoiceSnapshot(playingSeq: 6, isPreparing: true)), .preparing,
                       "a reply whose audio has not arrived reads Preparing, not Stop")
        XCTAssertEqual(face(VoiceSnapshot(isTalking: true, isPreparing: true)), .cancel, "talking wins")
        XCTAssertEqual(face(VoiceSnapshot(waitingSeqs: [6], isPlayRefused: true)), .takingNotes,
                       "a refused Play says why")

        agents.select("puck")
        XCTAssertEqual(face(VoiceSnapshot(waitingSeqs: [5])), .play, "Puck's own reply is still unplayed")
        XCTAssertEqual(face(VoiceSnapshot()), .replay, "auto-play leaves nothing waiting")
    }

    func testTheHeaderStatusSaysWhatTheAgentIsDoing() {
        func status(_ glyph: StatusGlyphState, _ workingOn: String? = nil, waiting: Bool = false) -> String {
            AgentsScreenState.status(glyph: glyph, workingOn: workingOn, replyWaiting: waiting)
        }
        XCTAssertEqual(status(.listening, "Replay states"), "Listening", "talking wins")
        XCTAssertEqual(status(.playing, "Replay states"), "Playing reply")
        XCTAssertEqual(status(.working, "Replay states"), "Replay states", "the agent card's work while working")
        XCTAssertEqual(status(.ready, "Replay states"), "Replay states", "and while it waits on the user")
        XCTAssertEqual(status(.working), "Working")
        XCTAssertEqual(status(.ready), "Ready")
        XCTAssertEqual(status(.ready, waiting: true), "New reply")
        XCTAssertEqual(status(.off, "Old work"), "Not running")
    }

    func testAnAgentStartingUpSaysSoUntilItIsReady() {
        let agents = model()
        agents.setSample(activities: ["puck": .starting, "isabella": .ready, "george": .off, "sky": .working],
                         marked: [], reachability: .reachable, chats: [:])
        func status(_ slug: String, _ voice: VoiceSnapshot = VoiceSnapshot()) -> String {
            agents.select(slug)
            return AgentsScreenState(agents: agents, voice: voice, talkMode: .hold).status
        }
        XCTAssertEqual(status("puck"), "Starting up", "a starting agent can't take a message yet")
        XCTAssertEqual(status("puck", VoiceSnapshot(isTalking: true)), "Listening", "talking still wins")
        XCTAssertEqual(status("isabella"), "Ready")
        XCTAssertEqual(status("sky"), "Working", "a turn in progress is not starting up")
        XCTAssertEqual(status("george"), "Not running")

        // Nothing can be sent to it, by text or voice, until it is ready.
        agents.select("puck")
        XCTAssertTrue(AgentsScreenState(agents: agents, voice: VoiceSnapshot(), talkMode: .hold).isStarting)
        XCTAssertFalse(agents.send("Hello?"), "a starting agent takes no message")
        XCTAssertTrue(agents.chat("puck").isEmpty)
        agents.select("isabella")
        XCTAssertFalse(AgentsScreenState(agents: agents, voice: VoiceSnapshot(), talkMode: .hold).isStarting)
    }

    func testAReplayedReplyPlaysWithoutBeingFiledAgain() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(4, "Done, installed.", agent: "george"))
        agents.replayRequested(for: "george")
        agents.receive(speech(5, "Done, installed.", agent: "george"))
        XCTAssertEqual(agents.chat("george").map(\.text), ["Done, installed."])
        XCTAssertEqual(agents.agent(ofSeq: 5), "george", "the replay still plays as George's")
        agents.receive(speech(6, "Done, installed.", agent: "george"))
        XCTAssertEqual(agents.chat("george").count, 2, "only the one replay is folded in")
    }

    func testTheTutorialSpeaksInTheTalkSetting() {
        XCTAssertEqual(TutorialStep.releaseToSend.hero(talkMode: .hold), "Now release to send")
        XCTAssertNotEqual(TutorialStep.releaseToSend.hero(talkMode: .toggle), "Now release to send")
        XCTAssertNotEqual(TutorialStep.holdToTalk.hero(talkMode: .hold), TutorialStep.holdToTalk.hero(talkMode: .toggle))
    }

    func testTalkModes() {
        // Hold: touching starts, letting go sends.
        XCTAssertEqual(TalkGesture.touchDown(mode: .hold, isTalking: false), .start)
        XCTAssertEqual(TalkGesture.touchUp(mode: .hold, isTalking: true), .send)
        XCTAssertEqual(TalkGesture.touchUp(mode: .hold, isTalking: false), .none, "a start that failed sends nothing")
        XCTAssertEqual(TalkGesture.touchDown(mode: .hold, isTalking: true), .none)
        // Toggle: one tap starts, the next sends; touching down does nothing.
        XCTAssertEqual(TalkGesture.touchDown(mode: .toggle, isTalking: false), .none)
        XCTAssertEqual(TalkGesture.touchUp(mode: .toggle, isTalking: false), .start)
        XCTAssertEqual(TalkGesture.touchDown(mode: .toggle, isTalking: true), .none)
        XCTAssertEqual(TalkGesture.touchUp(mode: .toggle, isTalking: true), .send)
        XCTAssertEqual(TalkMode.allCases, [.hold, .toggle], "there is no hands-free mode")
    }

    func testSpokenRequestGoesToTheSelectedAgentsChat() async throws {
        let agents = model()
        agents.select("sky")
        let (session, mac) = try await connect(agents)
        let voice = VoiceController(session: session)
        voice.onSpokenRequest = { text, _ in agents.send(text) }
        voice.onSpokenRequest?("Hello Sky", "sky")
        XCTAssertEqual(agents.chat("sky").map(\.text), ["Hello Sky"])
        XCTAssertTrue(mac.sentFrames.contains { if case .utterance(let u) = $0 { return u.agent == "sky" } else { return false } })
        voice.stop(agents: ["sky"])
        voice.replay(agent: "sky")
        let controls = mac.sentFrames.compactMap { frame -> Control? in
            if case .control(let control) = frame { return control } else { return nil }
        }
        XCTAssertEqual(controls.map(\.action), [.stop, .replay])
        XCTAssertEqual(controls.map(\.agent), ["sky", "sky"])
    }

    /// RR-646: the silent-microphone notice shows once per input, as a banner
    /// in the Agents chat, and goes when real input arrives or the input changes.
    func testSilentMicrophoneNoticeShowsOnceAndClears() async throws {
        let agents = model()
        let (session, _) = try await connect(agents)
        let voice = VoiceController(session: session)
        let airPods = SilentMicrophoneNotice.Input(name: "AirPods Pro", uid: "airpods", type: "BluetoothHFP")
        let builtIn = SilentMicrophoneNotice.Input(name: "iPhone Microphone", uid: "built-in", type: "MicrophoneBuiltIn")

        voice.silentInputChanged(true, input: airPods)
        XCTAssertEqual(voice.microphoneNotice?.title, "No sound from AirPods Pro")
        voice.silentInputChanged(true, input: builtIn)
        XCTAssertEqual(voice.microphoneNotice?.inputName, "AirPods Pro", "not repeated at the next press")
        voice.clearMicrophoneNoticeIfInputChanged("airpods")
        XCTAssertNotNil(voice.microphoneNotice, "the same input keeps it")

        let state = AgentsScreenState(agents: agents, voice: VoiceSnapshot(microphoneNotice: voice.microphoneNotice),
                                      talkMode: .hold)
        XCTAssertEqual(state.microphoneNotice?.title, "No sound from AirPods Pro")

        voice.silentInputChanged(false, input: airPods)
        XCTAssertNil(voice.microphoneNotice, "real input clears it")

        voice.silentInputChanged(true, input: airPods)
        voice.clearMicrophoneNoticeIfInputChanged("built-in")
        XCTAssertNil(voice.microphoneNotice, "another input clears it")
    }

    func testAutoPlayWaitsAfterLeavingUntilAReplyIsPlayedByHand() async throws {
        let agents = model()
        let (session, _) = try await connect(agents)
        let voice = VoiceController(session: session)
        voice.playbackMode = .autoPlay
        voice.pauseAutoPlay()
        voice.receive(.speech(Speech(seq: 1, kind: .final, source: .orchestrator, text: "First", agent: "sky")))
        XCTAssertEqual(voice.waitingSeqs, [1], "after leaving, a reply waits for Play")
        voice.play(seq: 1, skipping: [])
        XCTAssertFalse(voice.autoPlayPaused)
        voice.receive(.speech(Speech(seq: 2, kind: .final, source: .orchestrator, text: "Second", agent: "sky")))
        XCTAssertEqual(voice.waitingSeqs, [], "once one is played by hand, auto-play is back")
        voice.playbackMode = .onDemand
        voice.receive(.speech(Speech(seq: 3, kind: .final, source: .orchestrator, text: "Third", agent: "sky")))
        XCTAssertEqual(voice.waitingSeqs, [3], "Queue mode still waits")
    }

    /// RR-557: a spoken message from the Action button before the Mac is
    /// connected shows as pending, starts its stopped agent, and is sent once
    /// the agent is running.
    func testASpokenMessageWaitsPendingUntilTheMacAndItsAgentAreReady() async throws {
        let agents = model()
        agents.select("sky")
        agents.sendSpoken("Cut a release", to: "puck")
        XCTAssertEqual(agents.chat("puck"), [], "not sent and not filed yet")
        XCTAssertEqual(agents.feed("puck").map(\.text), ["Cut a release"])
        XCTAssertEqual(agents.feed("puck").first?.pending, true, "the chat shows it waiting")
        let pendingID = agents.feed("puck").first?.id

        let (session, mac) = try await connect(agents)
        func utterances() -> [Utterance] {
            mac.sentFrames.compactMap { if case .utterance(let u) = $0 { return u } else { return nil } }
        }
        func report(_ puck: AgentStatus) async {
            mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: "sky",
                                                   runningAgents: ["sky"], agents: [puck])))
            await eventually { session.agents.first?.state == puck.state && session.agents.first?.running == puck.running }
            agents.update(MacSessionStatus(session))
        }
        await report(AgentStatus(agent: "puck", running: false, state: .off))
        XCTAssertEqual(utterances(), [], "Puck is stopped")
        XCTAssertTrue(mac.sentFrames.contains { if case .sessionCommand(let c) = $0 { return c.action == .start && c.agent == "puck" } else { return false } },
                      "the waiting message starts its agent")

        await report(AgentStatus(agent: "puck", running: false, state: .starting))
        XCTAssertEqual(utterances(), [], "an agent starting up takes nothing yet")
        XCTAssertEqual(agents.feed("puck").first?.pending, true)

        await report(AgentStatus(agent: "puck", running: true, state: .ready))
        XCTAssertEqual(utterances().map(\.text), ["Cut a release"])
        XCTAssertEqual(utterances().first?.agent, "puck")
        XCTAssertEqual(agents.chat("puck").map(\.text), ["Cut a release"])
        XCTAssertNil(agents.chat("puck").first?.pending)
        XCTAssertEqual(agents.chat("puck").first?.id, pendingID, "the pending row becomes the sent one")
        XCTAssertTrue(agents.outbox.items.isEmpty)
    }

    /// RR-557 review: a waiting message starts its stopped agent once. When the
    /// Mac refuses, later reports do not send another start; the message stays
    /// pending, and a new spoken message may ask again.
    func testARefusedStartForAWaitingMessageIsSentOnlyOnce() async throws {
        let agents = model()
        let (session, mac) = try await connect(agents)
        func starts() -> Int {
            mac.sentFrames.filter { if case .sessionCommand(let c) = $0 { return c.action == .start && c.agent == "puck" } else { return false } }.count
        }
        func report(error: String?, marker: String) async {
            mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, error: error, activeAgent: "sky",
                                                   runningAgents: ["sky"],
                                                   agents: [AgentStatus(agent: "puck", running: false, state: .off,
                                                                        workingOn: marker)])))
            await eventually { session.agents.first?.workingOn == marker }
            agents.update(MacSessionStatus(session))
        }
        await report(error: nil, marker: "0")
        agents.sendSpoken("Cut a release", to: "puck")
        XCTAssertEqual(starts(), 1, "the waiting message starts Puck")

        for round in 1...5 { await report(error: "A session is already starting", marker: "\(round)") }
        XCTAssertEqual(starts(), 1, "no start again after a refusal")
        XCTAssertEqual(agents.feed("puck").map(\.pending), [true], "the message stays pending")

        agents.sendSpoken("And tag it", to: "puck")
        XCTAssertEqual(starts(), 2, "a new message asks once more")
        await report(error: "A session is already starting", marker: "6")
        XCTAssertEqual(starts(), 2)
    }

    // MARK: - Paste

    /// The attach menu's Paste: a copied image attaches as a JPEG, and
    /// copied text or a link goes into the box.
    func testPasteAttachesCopiedImagesAndTakesCopiedText() throws {
        let board = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("AgentsTests-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: board.name) }

        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        board.images = [image, image]
        let pastedImages = AgentsScreen.pasted(from: board)
        XCTAssertEqual(pastedImages.images.count, 2)
        XCTAssertNotNil(UIImage(data: pastedImages.images[0]))
        XCTAssertNil(pastedImages.text)

        board.string = "ship it"
        XCTAssertEqual(AgentsScreen.pasted(from: board).images, [])
        XCTAssertEqual(AgentsScreen.pasted(from: board).text, "ship it")

        board.url = URL(string: "https://example.com/a")
        XCTAssertEqual(AgentsScreen.pasted(from: board).text, "https://example.com/a")

        board.items = []
        XCTAssertNil(AgentsScreen.pasted(from: board).text)
    }

    // MARK: - Jump to latest

    /// Scrolled more than 48 pt up from the newest message, as on the Mac,
    /// the chat shows "Jump to latest"; resting at the bottom it does not.
    func testJumpToLatestShowsOnceScrolledUpFromTheNewestMessage() {
        XCTAssertFalse(AgentChatFeed.isAway(fromBottom: 0))
        XCTAssertFalse(AgentChatFeed.isAway(fromBottom: -20), "the bottom's bounce")
        XCTAssertFalse(AgentChatFeed.isAway(fromBottom: 48))
        XCTAssertTrue(AgentChatFeed.isAway(fromBottom: 49))
        XCTAssertTrue(AgentChatFeed.isAway(fromBottom: 2_000))
    }

    /// Measured on an iPhone 17 Pro resting at its newest message, with the
    /// dock's 278 pt as the bottom inset: the chat is at the bottom.
    func testAChatRestingAboveTheDockIsAtTheBottom() {
        let resting = AgentChatFeed.fromBottom(contentHeight: 2244, bottomInset: 278,
                                               visibleHeight: 754, offset: 1767.67)
        XCTAssertEqual(resting, 0, accuracy: 1)
        XCTAssertFalse(AgentChatFeed.isAway(fromBottom: resting))
        XCTAssertEqual(AgentChatFeed.fromBottom(contentHeight: 2244, bottomInset: 278,
                                                visibleHeight: 754, offset: 1467.67), 300, accuracy: 1)
    }

    // MARK: - Entrances (RR-589)

    /// The rows that rise in between two feeds. The feed animates on
    /// `AgentChatFeed.entranceKey`, so the entrance fires only when the key
    /// changes, and SwiftUI's `ForEach` inserts, with the entrance
    /// transition, exactly the identities the old feed did not have.
    private func risingIn(_ before: [ChatMessage], _ after: [ChatMessage],
                          file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let known = Set(before.map(\.id))
        let joined = after.filter { !known.contains($0.id) }
        XCTAssertEqual(AgentChatFeed.entranceKey(before) != AgentChatFeed.entranceKey(after), !joined.isEmpty,
                       "the entrance fires when, and only when, a row joins", file: file, line: line)
        return joined.map(\.text)
    }

    private func feed(_ agents: AgentsModel, _ voice: VoiceSnapshot = VoiceSnapshot()) -> [ChatMessage] {
        AgentsScreenState(agents: agents, voice: voice, talkMode: .hold).feed
    }

    /// Reports `agent` running and ready, so a spoken message goes at once.
    private func reportReady(_ agent: String, _ session: RemoteSession, _ mac: ScriptedConnection,
                             _ agents: AgentsModel) async {
        mac.deliver(.sessionState(SessionState(appRunning: true, session: .ready, activeAgent: agent,
                                               runningAgents: [agent],
                                               agents: [AgentStatus(agent: agent, running: true, state: .ready)])))
        await eventually { session.agents.first?.running == true }
        agents.update(MacSessionStatus(session))
    }

    func testATypedMessageRisesInOnce() async throws {
        let agents = model()
        agents.select("puck")
        let (session, _) = try await connect(agents)
        agents.receive(speech(1, "Morning.", agent: "puck"))
        let before = feed(agents)
        XCTAssertTrue(agents.send("Cut a release"))
        let sent = feed(agents)
        XCTAssertEqual(risingIn(before, sent), ["Cut a release"])
        agents.receive(speech(2, "On it.", agent: "puck"))
        XCTAssertEqual(risingIn(sent, feed(agents)), ["On it."], "the typed message does not rise in again")
        withExtendedLifetime(session) {}
    }

    func testASpokenMessageSentAtOnceRisesInOnce() async throws {
        let agents = model()
        agents.select("puck")
        let (session, mac) = try await connect(agents)
        await reportReady("puck", session, mac, agents)
        let before = feed(agents)
        agents.sendSpoken("Cut a release", to: "puck")
        let after = feed(agents)
        XCTAssertEqual(risingIn(before, after), ["Cut a release"])
        XCTAssertNil(after.last?.pending, "sent at once, never shown waiting")
    }

    func testASpokenMessageThatWaitsRisesInOnceAndStaysWhenSent() async throws {
        let agents = model()
        agents.select("puck")
        let before = feed(agents)
        agents.sendSpoken("Cut a release", to: "puck")
        let waiting = feed(agents)
        XCTAssertEqual(risingIn(before, waiting), ["Cut a release"], "the waiting row rises in when it appears")
        XCTAssertEqual(waiting.last?.pending, true)

        let (session, mac) = try await connect(agents)
        await reportReady("puck", session, mac, agents)
        let sent = feed(agents)
        XCTAssertNil(sent.last?.pending)
        XCTAssertEqual(risingIn(waiting, sent), [], "sending it neither re-inserts nor moves the row")
        XCTAssertEqual(AgentChatFeed.entranceKey(sent), AgentChatFeed.entranceKey(waiting))
    }

    func testAQueuedReplyRisesInWhileAnotherWaits() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(6, "George one", agent: "george"))
        let oneWaiting = VoiceSnapshot(waitingSeqs: [6])
        let before = feed(agents, oneWaiting)
        agents.receive(speech(7, "George two", agent: "george"))
        let twoWaiting = VoiceSnapshot(waitingSeqs: [6, 7])
        XCTAssertEqual(risingIn(before, feed(agents, twoWaiting)), ["George two"])
        XCTAssertEqual(AgentsScreenState(agents: agents, voice: twoWaiting, talkMode: .hold).waiting?.seq, 7,
                       "the beam moves to the new reply, which still rises in")
    }

    func testAReplyRisesInWhileAnotherIsSpeaking() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(6, "George one", agent: "george"))
        let speaking = VoiceSnapshot(playingSeq: 6)
        let before = feed(agents, speaking)
        agents.receive(speech(7, "George two", agent: "george"))
        XCTAssertEqual(risingIn(before, feed(agents, speaking)), ["George two"])
        // The first reply finishing and the new one starting only swap captions.
        XCTAssertEqual(risingIn(feed(agents, speaking), feed(agents, VoiceSnapshot(playingSeq: 7))), [])
    }

    func testAStatusRowRisesIn() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(6, "Writing the ticket.", agent: "george"))
        let before = feed(agents)
        agents.receive(.status(Status(seq: 7, text: "Created RR-589 in relay-runner", agent: "george")))
        XCTAssertEqual(risingIn(before, feed(agents)), ["Created RR-589 in relay-runner"])
    }

    func testAReconnectReplayRaisesOnlyItsNewRows() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(1, "Before the drop.", agent: "george"))
        let before = feed(agents)
        // `resume_after_seq` replays from the last acknowledged frame, which
        // the chat already holds.
        for frame in [speech(1, "Before the drop.", agent: "george"), speech(2, "One.", agent: "george"),
                      .status(Status(seq: 3, text: "Created RR-590 in relay-runner", agent: "george")),
                      speech(4, "Three.", agent: "george")] {
            agents.receive(frame)
        }
        XCTAssertEqual(risingIn(before, feed(agents)), ["One.", "Created RR-590 in relay-runner", "Three."],
                       "the replayed row already there stays still")
    }

    func testAnAppendToAFullChatRisesIn() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let full = (0..<ChatStore.limit).map { ChatMessage(role: .agent, text: "Old \($0)", date: start, seq: $0 + 1) }
        ChatStore(directory: directory).save(full, for: "george")
        let agents = model()
        agents.select("george")
        let before = feed(agents)
        XCTAssertEqual(before.count, ChatStore.limit)

        agents.receive(speech(1000, "New at the cap.", agent: "george"))
        let after = feed(agents)
        XCTAssertEqual(after.count, before.count, "the count does not change: keying on it never animated")
        XCTAssertEqual(risingIn(before, after), ["New at the cap."])
        XCTAssertFalse(after.contains { $0.id == before.first?.id }, "the oldest row leaves")

        agents.receive(speech(1001, "And another.", agent: "george"))
        XCTAssertEqual(risingIn(after, feed(agents)), ["And another."])
    }

    func testAnAppendWhileHistoryIsHeldRisesInWithoutShiftingTheRest() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        for total in [ChatStore.limit, 100] {
            let chat = (0..<total).map { ChatMessage(role: .agent, text: "Old \($0)", date: start, seq: $0 + 1) }
            // As `AgentChatFeed.init` holds them.
            let held = max(0, chat.count - AgentChatFeed.page)
            let shown = Array(AgentChatFeed.shown(chat, held: held))
            XCTAssertEqual(shown.count, AgentChatFeed.page)

            let grown = ChatStore.capped(chat + [ChatMessage(role: .agent, text: "New", date: start, seq: 5000)])
            let shownAfter = Array(AgentChatFeed.shown(grown, held: held))
            XCTAssertEqual(risingIn(shown, shownAfter), ["New"], "\(total) rows")
            XCTAssertEqual(Array(shownAfter.dropLast().map(\.id).suffix(AgentChatFeed.page - 1)),
                           Array(shown.map(\.id).suffix(AgentChatFeed.page - 1)),
                           "the rows above keep their identities and order, \(total) rows")
        }
    }

    func testARelaunchedChatIsAlreadyInPlace() {
        let agents = model()
        agents.select("george")
        agents.receive(speech(1, "Saved.", agent: "george"))
        agents.receive(.status(Status(seq: 2, text: "Created RR-589 in relay-runner", agent: "george")))
        let relaunched = model()
        XCTAssertEqual(AgentChatFeed.entranceKey(feed(relaunched)), AgentChatFeed.entranceKey(feed(agents)),
                       "the same identities after a relaunch, so nothing rises in")
    }

    func testRowsJoiningAwayFromTheAppDoNotRiseInLate() {
        XCTAssertNotNil(AgentChatFeed.entrance(.active))
        XCTAssertNil(AgentChatFeed.entrance(.inactive))
        XCTAssertNil(AgentChatFeed.entrance(.background))
    }

    func testSampleScreensBuild() {
        for sample in AgentsSample.allCases {
            let state = sample.state
            XCTAssertEqual(state.tabs.map(\.name), ["Puck", "Isabella", "George", "Sky"])
            XCTAssertEqual(state.notRunning, sample == .notRunning)
            XCTAssertEqual(state.reachability == .unreachable, sample == .unreachable)
        }
        XCTAssertEqual(LaunchOptions(arguments: ["--agents-sample=holding"]).agentsSample, "holding")
    }
}

/// The chat's `/` and `$` menu reads the draft as the Mac's chat does.
final class CommandMenuTests: XCTestCase {
    private let commands = [
        CommandEntry(trigger: "/", name: "compact", detail: "Clear history but keep a summary"),
        CommandEntry(trigger: "/", name: "context", detail: "Show context usage"),
        CommandEntry(trigger: "/", name: "figma:figma-use", detail: ""),
        CommandEntry(trigger: "$", name: "figma-use", detail: ""),
    ]

    func testASlashOnlyStartsTheMessageAndADollarCanBeAnyWord() throws {
        XCTAssertEqual(CommandQuery(draft: "/co")?.prefix, "co")
        XCTAssertEqual(CommandQuery(draft: "/")?.prefix, "")
        XCTAssertNil(CommandQuery(draft: "look in /Users"), "a path mid-message is not a command")
        XCTAssertNil(CommandQuery(draft: "/compact "), "the name is finished")
        XCTAssertNil(CommandQuery(draft: ""))
        XCTAssertEqual(CommandQuery(draft: "use $fig")?.trigger, "$")
    }

    func testMatchesStartWithTheNameThenContainItAndCompleteTheWord() throws {
        let slash = try XCTUnwrap(CommandQuery(draft: "/co"))
        XCTAssertEqual(slash.matches(in: commands).map(\.name), ["compact", "context"])
        XCTAssertEqual(try XCTUnwrap(CommandQuery(draft: "/figma")).matches(in: commands).map(\.invocation),
                       ["/figma:figma-use"], "only the trigger typed")
        XCTAssertEqual(try XCTUnwrap(CommandQuery(draft: "/use")).matches(in: commands).map(\.name), ["figma:figma-use"])
        XCTAssertEqual(slash.complete("/co", with: commands[1]), "/context ")
        let dollar = try XCTUnwrap(CommandQuery(draft: "please use $fi"))
        XCTAssertEqual(dollar.complete("please use $fi", with: commands[3]), "please use $figma-use ")
    }
}
