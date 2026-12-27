import RelayRemoteKit
import XCTest
@testable import RelayRemote

/// RR-557: "Talk to Relay" from the Action button, the Talk control and the
/// App Shortcut: what a press does, the audio held before the analyzer is
/// ready, and the spoken message held until the Mac and its agent are.
@MainActor
final class TalkActionTests: XCTestCase {
    // MARK: - The decision

    private func context(isTalking: Bool = false, isPaired: Bool = true, remoteMode: Bool = true,
                         reachability: AgentsModel.Reachability = .reachable, selected: String = "puck",
                         trigger: String = "puck", stopped: Bool = false, starting: Bool = false,
                         playing: Bool = false, talkMode: TalkMode = .toggle) -> TalkAction.Context {
        TalkAction.Context(isTalking: isTalking, isPaired: isPaired, remoteMode: remoteMode,
                           reachability: reachability, selected: selected, trigger: trigger,
                           triggerStopped: stopped, triggerStarting: starting, isPlaying: playing,
                           talkMode: talkMode)
    }

    func testAPressStartsTalkingToTheTriggerAgent() {
        XCTAssertEqual(TalkAction.decide(context()), .start(TalkAction.Start(agent: "puck")))
    }

    func testAPressWhileTalkingStopsAndSends() {
        XCTAssertEqual(TalkAction.decide(context(isTalking: true)), .stopAndSend)
        // Talking wins over everything else, so a second press always sends.
        XCTAssertEqual(TalkAction.decide(context(isTalking: true, reachability: .unreachable)), .stopAndSend)
    }

    func testAStoppedAgentIsStartedAndListeningStartsAtOnce() {
        XCTAssertEqual(TalkAction.decide(context(stopped: true)),
                       .start(TalkAction.Start(agent: "puck", startsAgent: true)))
        XCTAssertEqual(TalkAction.decide(context(starting: true)), .start(TalkAction.Start(agent: "puck")),
                       "an agent already starting is not started again; the message waits for it")
    }

    func testAnUnreachableMacOrRelayRunnerNotRunningRefuses() {
        XCTAssertEqual(TalkAction.decide(context(reachability: .unreachable)), .refuse(.unreachable))
        XCTAssertEqual(TalkAction.decide(context(reachability: .appNotRunning)), .refuse(.appNotRunning))
        XCTAssertEqual(TalkAction.decide(context(isPaired: false)), .refuse(.notPaired))
        XCTAssertEqual(TalkAction.decide(context(remoteMode: false)), .refuse(.remoteModeOff))
    }

    /// RR-671: the microphone is recording a note.
    func testAPressWhileANoteIsRecordedRefuses() {
        var recording = context(reachability: .unreachable)
        recording.isRecordingNote = true
        XCTAssertEqual(TalkAction.decide(recording), .refuse(.takingNotes))
    }

    func testAPlayingReplyIsStopped() {
        XCTAssertEqual(TalkAction.decide(context(playing: true)),
                       .start(TalkAction.Start(agent: "puck", stopsPlayback: true)))
    }

    func testAnotherAgentsTabSwitchesToTheTriggerAgent() {
        XCTAssertEqual(TalkAction.decide(context(selected: "sky", trigger: "george")),
                       .start(TalkAction.Start(agent: "george", switchesTab: true)))
    }

    func testHoldModeStillToggles() {
        XCTAssertEqual(TalkAction.decide(context(talkMode: .hold)), .start(TalkAction.Start(agent: "puck")))
        XCTAssertEqual(TalkAction.decide(context(isTalking: true, talkMode: .hold)), .stopAndSend)
    }

    func testADoublePressWhileStartingStopsAndSends() {
        // The first press turns listening on at once, before the microphone
        // and analyzer have started, so the second sees it talking.
        let first = TalkAction.decide(context())
        guard case .start = first else { return XCTFail("the first press starts") }
        XCTAssertEqual(TalkAction.decide(context(isTalking: true)), .stopAndSend)
    }

    func testOnlyAFailedAttemptCountsAsUnreachable() {
        XCTAssertEqual(TalkAction.reachability(phase: .unreachable, sessionIdle: true), .reachable,
                       "not tried yet (a cold launch): listen, the message waits")
        XCTAssertEqual(TalkAction.reachability(phase: .unreachable, sessionIdle: false), .unreachable)
        XCTAssertEqual(TalkAction.reachability(phase: .connecting, sessionIdle: false), .reachable)
        XCTAssertEqual(TalkAction.reachability(phase: .appNotRunning, sessionIdle: true), .appNotRunning)
        XCTAssertEqual(TalkAction.reachability(phase: .ready, sessionIdle: false), .reachable)
    }

    // MARK: - Presses before the app is ready

    func testPressesBeforeTheAppIsReadyRunInOrderOnceItIs() {
        let inbox = TalkActionInbox()
        var runs = 0
        inbox.press()
        inbox.press()
        inbox.setHandler { runs += 1 }
        XCTAssertEqual(runs, 2, "a quick second press on a cold launch still stops and sends")
        inbox.press()
        XCTAssertEqual(runs, 3)
    }

    // MARK: - The setting

    func testTheActionButtonAgentDefaultsToPuckAndPersists() {
        let suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TriggerAgentPreference(defaults: defaults).agent, "puck")
        TriggerAgentPreference(defaults: defaults).agent = "sky"
        XCTAssertEqual(TriggerAgentPreference(defaults: defaults).agent, "sky", "kept across launches")
        TriggerAgentPreference(defaults: defaults).agent = "nobody"
        XCTAssertEqual(TriggerAgentPreference(defaults: defaults).agent, "sky", "only the four agents")
        defaults.set("nobody", forKey: TriggerAgentPreference.key)
        XCTAssertEqual(TriggerAgentPreference(defaults: defaults).agent, "puck")
    }

    // MARK: - Audio before the analyzer is ready

    /// Stands in for `SpeechAnalyzer`: records the buffers it is fed, in order.
    private final class FakeAnalyzer {
        var heard: [Int] = []
        func feed(_ buffers: [Int]) { heard += buffers }
    }

    func testAudioBeforeTheAnalyzerIsReadyIsHeldAndFedFirst() {
        var handoff = CaptureHandoff<Int>(limit: 100)
        let analyzer = FakeAnalyzer()
        handoff.arm()
        for buffer in 1...3 { analyzer.feed(handoff.receive(buffer).map { [$0] } ?? []) }
        XCTAssertEqual(analyzer.heard, [], "nothing reaches an analyzer that is not ready")
        XCTAssertEqual(handoff.held, [1, 2, 3])

        analyzer.feed(handoff.attach())
        XCTAssertEqual(analyzer.heard, [1, 2, 3], "the first words go in first, in order")
        for buffer in 4...5 { analyzer.feed(handoff.receive(buffer).map { [$0] } ?? []) }
        XCTAssertEqual(analyzer.heard, [1, 2, 3, 4, 5], "then the live audio")
        XCTAssertEqual(handoff.held, [])
    }

    func testHeldAudioKeepsTheFirstWordsAndEndsWithTheUtterance() {
        var handoff = CaptureHandoff<Int>(limit: 2)
        _ = handoff.receive(0)
        XCTAssertEqual(handoff.held, [], "nothing is held before it is armed")
        handoff.arm()
        for buffer in 1...4 { _ = handoff.receive(buffer) }
        XCTAssertEqual(handoff.held, [1, 2], "past the limit the earliest audio is kept")
        handoff.arm()
        XCTAssertEqual(handoff.held, [1, 2], "arming again keeps what is held")
        handoff.end()
        XCTAssertEqual(handoff.held, [])
        XCTAssertEqual(handoff.mode, .off)
    }

    func testPlaybackPausesTheLiveFeed() {
        var handoff = CaptureHandoff<Int>(limit: 10)
        handoff.arm()
        _ = handoff.attach()
        handoff.pause()
        XCTAssertNil(handoff.receive(1), "the phone's own voice is not transcribed")
        handoff.resume()
        XCTAssertEqual(handoff.receive(2), 2)
    }

    // MARK: - Sending once connected and the agent is ready

    /// Stands in for the session: up or down, and what it sent.
    private final class FakeConnection {
        var isUp = false
        var ready: Set<String> = []
        var sent: [String] = []
        func canReceive(_ agent: String) -> Bool { isUp && ready.contains(agent) }
        func send(_ item: SpokenOutbox.Item) -> Bool {
            guard isUp else { return false }
            sent.append("\(item.agent): \(item.text)")
            return true
        }
    }

    private func item(_ agent: String, _ text: String) -> SpokenOutbox.Item {
        SpokenOutbox.Item(id: UUID(), agent: agent, text: text, date: Date())
    }

    func testASpokenMessageWaitsForTheConnectionAndTheAgent() {
        var outbox = SpokenOutbox()
        let mac = FakeConnection()
        outbox.add(item("puck", "Cut a release"))
        outbox.deliver(canReceive: mac.canReceive, send: mac.send)
        XCTAssertEqual(mac.sent, [], "the connection is not up")
        XCTAssertEqual(outbox.pending(for: "puck").map(\.text), ["Cut a release"])

        mac.isUp = true
        outbox.deliver(canReceive: mac.canReceive, send: mac.send)
        XCTAssertEqual(mac.sent, [], "Puck is still starting")

        mac.ready = ["puck"]
        let delivered = outbox.deliver(canReceive: mac.canReceive, send: mac.send)
        XCTAssertEqual(mac.sent, ["puck: Cut a release"])
        XCTAssertEqual(delivered.map(\.text), ["Cut a release"])
        XCTAssertTrue(outbox.items.isEmpty)
    }

    func testEachAgentsMessagesGoInOrderAndOneAgentDoesNotHoldUpAnother() {
        var outbox = SpokenOutbox()
        let mac = FakeConnection()
        mac.isUp = true
        mac.ready = ["sky"]
        outbox.add(item("puck", "One"))
        outbox.add(item("sky", "Hi Sky"))
        outbox.add(item("puck", "Two"))
        outbox.deliver(canReceive: mac.canReceive, send: mac.send)
        XCTAssertEqual(mac.sent, ["sky: Hi Sky"])
        XCTAssertEqual(outbox.agents, ["puck"])

        mac.ready.insert("puck")
        var failNext = true
        outbox.deliver(canReceive: mac.canReceive) { item in
            if failNext { failNext = false; return false }
            return mac.send(item)
        }
        XCTAssertEqual(outbox.pending(for: "puck").map(\.text), ["One", "Two"], "a failed send keeps the later ones behind it")
        outbox.deliver(canReceive: mac.canReceive, send: mac.send)
        XCTAssertEqual(mac.sent, ["sky: Hi Sky", "puck: One", "puck: Two"])
    }
}
