import Foundation
import Network
import NIOSSH
import os
import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// A scripted Mac bridge built from the shared protocol pieces, so it seqs,
/// replays, trims and de-duplicates exactly like services/relay_remote.py.
final class FakeMac: @unchecked Sendable {
    private let lock = NSLock()
    private var seq = SeqCounter()
    private var replay = ReplayBuffer()
    private var dedup = ClientIDDeduplicator()
    private var acceptedByID: [String: Accepted] = [:]
    private var connection: FakeConnection?
    private(set) var hellos: [Hello] = []
    private(set) var commands: [Utterance] = []
    private(set) var utteranceFrames: [Utterance] = []
    private(set) var acks: [Ack] = []
    private(set) var controls: [Control] = []
    private(set) var modes: [RemoteMode] = []
    private(set) var recordings: [RecordingState] = []
    /// RR-673: what `session_state.recording` reports.
    var isRecording: Bool?
    /// When false, utterances are recorded but not accepted (a drop before the receipt).
    var acceptsUtterances = true
    /// Sent once before `welcome`, like the bridge's reply to the helper's `identify` line.
    var errorBeforeWelcome: ErrorFrame?
    var now: Double = 0
    /// RR-456: false stands in for a Mac with no voice bridge. The helper then
    /// joins Relay Runner's session-control socket, which answers its
    /// `identify` with `session_state`, ignores `hello` and answers `ping`.
    var sessionRunning = true
    /// False: neither socket listens, so the helper reports `app_running: false` and exits.
    var appRunning = true
    var phase = SessionPhase.noSession
    var projects = [
        ProjectSummary(projectId: "p-relay", displayName: "relay-runner", availability: "available"),
        ProjectSummary(projectId: "p-old", displayName: "old", availability: "missing"),
    ]
    private(set) var sessionCommands: [SessionCommand] = []
    /// The agent the last start asked for; the Mac's default is Puck.
    private var startedAgent = "puck"
    /// RR-532: what `session_state.agents` reports; nil is a Mac that does not.
    var agents: [AgentStatus]?
    /// RR-532: the app's answer to `workspace_command`.
    var workspace = WorkspaceState(projects: [], tickets: [])
    /// RR-551: the app's answer to a `get`. Nil is a Mac that predates it, which
    /// rejects the unknown action as an invalid field.
    var ticketReply: ((WorkspaceCommand) -> WorkspaceTicketDetail)?
    /// RR-532: the app's answer to each `settings_command`.
    var settingsReply: (SettingsCommand) -> SettingsState = { _ in SettingsState() }
    private(set) var workspaceCommands: [WorkspaceCommand] = []
    /// RR-669: the app's answers to a `notes_command`. Nil is a Mac that
    /// predates it: its bridge refuses the frame and its app ignores it.
    var notesReply: ((NotesCommand) -> [Frame])?
    private(set) var notesCommands: [NotesCommand] = []
    private(set) var mediaAcks: [MediaAck] = []
    /// RR-672: the app's answer to an offer or a part. Nil is a Mac that
    /// predates recordings from the phone.
    var recordingReply: ((Frame) -> [RecordingStatus])?
    private(set) var recordingFrames: [Frame] = []
    /// RR-603: how many more list requests the helper answers with
    /// `app_unavailable`, as when it cannot reach Relay Runner beside a bridge.
    var workspaceRefusals = 0
    private(set) var settingsCommands: [SettingsCommand] = []

    var isConnected: Bool { lock.withLock { connection != nil } }

    func attach(_ connection: FakeConnection) {
        lock.lock()
        defer { lock.unlock() }
        guard appRunning else {
            connection.deliver(.sessionState(SessionState(appRunning: false, session: .noSession)))
            connection.finish()
            return
        }
        self.connection = connection
        if !sessionRunning {
            connection.isControlLink = true
            connection.deliver(.sessionState(controlState(includingProjects: true)))
        }
    }

    /// The `start` the phone asked for has finished: the bridge is consuming.
    func finishStart() {
        lock.lock()
        defer { lock.unlock() }
        phase = .ready
        sessionRunning = true
        connection?.deliver(.sessionState(controlState()))
    }

    private func controlState(includingProjects: Bool = false) -> SessionState {
        SessionState(appRunning: true, session: phase,
                     projectId: phase == .noSession ? nil : "p-relay",
                     projectName: phase == .noSession ? nil : "relay-runner",
                     projects: includingProjects ? projects : nil,
                     activeAgent: phase == .noSession ? nil : startedAgent,
                     runningAgents: phase == .noSession ? nil : [startedAgent], agents: agents,
                     notes: notesReply == nil ? nil : true, recording: isRecording,
                     recordings: recordingReply == nil ? nil : true)
    }

    /// RR-532: the app pushes a changed `session_state`, as it does once a second.
    func pushSessionState() {
        lock.withLock { connection?.deliver(.sessionState(controlState())) }
    }

    /// RR-544: the app pushes a `settings_state` nobody asked for, as when the
    /// user changes a setting on the Mac.
    func pushSettingsState(_ state: SettingsState) {
        lock.withLock { connection?.deliver(.settingsState(state)) }
    }

    func receive(_ frame: Frame, on connection: FakeConnection) {
        lock.lock()
        defer { lock.unlock() }
        if case .sessionCommand(let command) = frame {
            // The app answers, on a control link or through the helper beside a bridge.
            sessionCommands.append(command)
            switch command.action {
            case .start where phase == .noSession || phase == .failed:
                phase = .starting
                startedAgent = command.agent ?? "puck"
            case .stop: phase = .noSession
            default: break
            }
            connection.deliver(.sessionState(controlState(includingProjects: command.action == .listProjects)))
            return
        }
        // RR-532: the app answers these too, on either kind of channel.
        if case .workspaceCommand(let command) = frame {
            workspaceCommands.append(command)
            if command.action == .get {
                if let reply = ticketReply?(command) {
                    connection.deliver(.workspaceTicket(reply))
                } else {
                    connection.deliver(.error(ErrorFrame(code: "invalid_field", message: "Frame rejected")))
                }
                return
            }
            if workspaceRefusals > 0 {
                workspaceRefusals -= 1
                connection.deliver(.error(ErrorFrame(code: "app_unavailable", message: "Relay Runner is not running")))
                return
            }
            connection.deliver(.workspaceState(workspace))
            return
        }
        if case .notesCommand(let command) = frame {
            notesCommands.append(command)
            if let notesReply {
                notesReply(command).forEach(connection.deliver)
            } else if !connection.isControlLink {
                connection.deliver(.error(ErrorFrame(code: "unknown_type", message: "Frame rejected")))
            }
            return
        }
        switch frame {
        case .recordingOffer, .recordingChunk:
            recordingFrames.append(frame)
            recordingReply?(frame).forEach { connection.deliver(.recordingStatus($0)) }
            return
        default: break
        }
        if case .mediaAck(let ack) = frame {
            mediaAcks.append(ack)
            return
        }
        if case .settingsCommand(let command) = frame {
            settingsCommands.append(command)
            connection.deliver(.settingsState(settingsReply(command)))
            return
        }
        if connection.isControlLink {
            if case .ping(let ping) = frame { connection.deliver(.pong(Pong(t: ping.t))) }
            return
        }
        switch frame {
        case .hello(let hello):
            hellos.append(hello)
            if let error = errorBeforeWelcome { connection.deliver(.error(error)) }
            let resume = replay.resume(after: hello.resumeAfterSeq, at: now)
            connection.deliver(.welcome(Welcome(sessionState: "running", serverSeq: resume.serverSeq,
                                                resumedFrom: hello.resumeAfterSeq, dropped: resume.dropped)))
            resume.frames.forEach(connection.deliver)
        case .utterance(let utterance):
            utteranceFrames.append(utterance)
            guard acceptsUtterances else { return }
            if dedup.isDuplicate(utterance.clientId) {
                if let accepted = acceptedByID[utterance.clientId] { connection.deliver(.accepted(accepted)) }
                return
            }
            commands.append(utterance)
            let accepted = Accepted(clientId: utterance.clientId, relayCommandSeq: commands.count,
                                    relayCommandId: "cmd-\(commands.count)")
            acceptedByID[utterance.clientId] = accepted
            connection.deliver(.accepted(accepted))
        case .ack(let ack):
            acks.append(ack)
            replay.ack(ack.seq)
        case .control(let control):
            controls.append(control)
        case .remoteMode(let mode):
            modes.append(mode)
        case .recordingState(let recording):
            recordings.append(recording)
        case .ping(let ping):
            connection.deliver(.pong(Pong(t: ping.t)))
        default:
            break
        }
    }

    /// Sends a frame nobody asked for.
    func push(_ frame: Frame) {
        lock.withLock { connection?.deliver(frame) }
    }

    /// Emits a sequenced speech frame, held for replay while disconnected.
    @discardableResult
    func speak(_ text: String, agent: String? = nil) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let frame = Frame.speech(Speech(seq: seq.next(), kind: .final, source: .orchestrator, text: text,
                                        agent: agent))
        try! replay.record(frame, at: now)
        connection?.deliver(frame)
        return seq.last
    }

    /// Emits a `speech` frame whose audio follows in `audio(...)` (RR-457).
    @discardableResult
    func speakVoiced(_ text: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let frame = Frame.speech(Speech(seq: seq.next(), kind: .final, source: .orchestrator, text: text,
                                        spokenBy: .phone, audio: true))
        try! replay.record(frame, at: now)
        connection?.deliver(frame)
        return seq.last
    }

    /// Emits one `speech_audio` part, kept for replay with its frame.
    func audio(_ seq: Int, part: Int, _ text: String, last: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        let audio = SpeechAudio(seq: seq, part: part, parts: last ? part + 1 : 0, format: .aac, sampleRate: 24000,
                                data: Data(text.utf8).base64EncodedString(), last: last ? true : nil)
        replay.attach(audio)
        connection?.deliver(.speechAudio(audio))
    }

    /// Emits a sequenced `speech_control` frame, held for replay like speech.
    @discardableResult
    func speechControl(_ action: SpeechControlAction, reason: String? = nil) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let frame = Frame.speechControl(SpeechControl(seq: seq.next(), action: action, reason: reason))
        try! replay.record(frame, at: now)
        connection?.deliver(frame)
        return seq.last
    }

    /// Emits a sequenced `status` frame.
    @discardableResult
    func status(_ text: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let frame = Frame.status(Status(seq: seq.next(), text: text))
        try! replay.record(frame, at: now)
        connection?.deliver(frame)
        return seq.last
    }

    /// Ends the connection as a network drop would.
    func dropConnection() {
        let current = lock.withLock { () -> FakeConnection? in
            defer { connection = nil }
            return connection
        }
        current?.finish()
    }

    func detach(_ connection: FakeConnection) {
        lock.withLock { if self.connection === connection { self.connection = nil } }
    }
}

final class FakeConnection: RemoteConnection, @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private weak var mac: FakeMac?
    private let lock = NSLock()
    private(set) var sentLines: [Data] = []
    private(set) var closed = false
    /// Joined to the app's session-control socket rather than a voice bridge.
    var isControlLink = false
    /// Replaces the Mac for tests that answer by hand.
    var onSend: ((Data) -> Void)?

    init(mac: FakeMac?) {
        (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        self.mac = mac
    }

    func send(_ line: Data) {
        lock.withLock { sentLines.append(line) }
        if let onSend { onSend(line); return }
        guard let mac, !closed, let frame = try? FrameCodec.decode(line) else { return }
        mac.receive(frame, on: self)
    }

    func close() {
        lock.withLock { closed = true }
        mac?.detach(self)
        continuation.finish()
    }

    func deliver(_ frame: Frame) {
        let line = try! FrameCodec.encode(frame)
        continuation.yield(line.dropLast())
    }

    func deliver(line: String) {
        continuation.yield(Data(line.utf8))
    }

    func finish(throwing error: Error? = nil) {
        lock.withLock { closed = true }
        continuation.finish(throwing: error)
    }

    var sentFrames: [Frame] { lock.withLock { sentLines }.compactMap { try? FrameCodec.decode($0) } }
}

/// Each connect takes the next scripted outcome; the last one repeats.
final class FakeTransport: RemoteTransport, @unchecked Sendable {
    enum Outcome {
        case fail(RemoteFailure)
        case connect
    }

    private let lock = NSLock()
    private var outcomes: [Outcome]
    private let mac: FakeMac?
    private(set) var attempts: [(endpoint: NWEndpoint, credentials: SSHCredentials)] = []
    private(set) var connections: [FakeConnection] = []
    /// Configures each connection before the caller can write to it.
    var onConnect: ((FakeConnection) -> Void)?

    init(mac: FakeMac?, outcomes: [Outcome] = [.connect]) {
        self.mac = mac
        self.outcomes = outcomes
    }

    func script(_ outcomes: [Outcome]) {
        lock.withLock { self.outcomes = outcomes }
    }

    func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
        let outcome = lock.withLock { () -> Outcome in
            attempts.append((endpoint, credentials))
            return outcomes.count > 1 ? outcomes.removeFirst() : outcomes[0]
        }
        switch outcome {
        case .fail(let failure):
            throw failure
        case .connect:
            let connection = FakeConnection(mac: mac)
            onConnect?(connection)
            mac?.attach(connection)
            lock.withLock { connections.append(connection) }
            return connection
        }
    }

    var attemptCount: Int { lock.withLock { attempts.count } }
    var lastConnection: FakeConnection? { lock.withLock { connections.last } }
}

/// Controlled time: backoff sleeps are recorded and return at once; handshake
/// and ping sleeps wait until cancelled unless a test releases them.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Double = 1000
    private(set) var backoffDelays: [Double] = []
    var holdBackoff = false
    var pingSleepsReturn = false
    /// RR-603: the connection grace runs out at once; otherwise it never does.
    var graceElapses = false
    /// RR-603: a refused Workspace request is asked again at once; otherwise never.
    var workspaceRetriesReturn = false
    /// RR-669: a notes request waits this long before it gives up; otherwise forever.
    var notesTimeoutElapses = false
    var notesRetriesReturn = false
    /// RR-672: the Mac is taken to have gone quiet about a recording at once; otherwise never.
    var recordingTimeoutElapses = false

    var now: Double { lock.withLock { current } }

    func advance(_ seconds: Double) {
        lock.withLock { current += seconds }
    }

    var environment: SessionEnvironment {
        SessionEnvironment(
            now: { [self] in now },
            sleep: { [self] reason, seconds in
                switch reason {
                case .backoff:
                    let hold = lock.withLock { () -> Bool in
                        backoffDelays.append(seconds)
                        return holdBackoff
                    }
                    if hold { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
                case .ping where lock.withLock({ pingSleepsReturn }):
                    try await Task.sleep(nanoseconds: 1_000_000)
                case .grace where lock.withLock({ graceElapses }):
                    try await Task.sleep(nanoseconds: 1_000_000)
                case .workspaceRetry where lock.withLock({ workspaceRetriesReturn }):
                    try await Task.sleep(nanoseconds: 1_000_000)
                case .notes where lock.withLock({ notesTimeoutElapses }):
                    try await Task.sleep(nanoseconds: 50_000_000)
                case .recording where lock.withLock({ recordingTimeoutElapses }):
                    try await Task.sleep(nanoseconds: 20_000_000)
                case .notesRetry where lock.withLock({ notesRetriesReturn }):
                    try await Task.sleep(nanoseconds: 1_000_000)
                default:
                    try await Task.sleep(nanoseconds: 3_600_000_000_000)
                }
            },
            random: { $0.upperBound },
            wallClock: { 1_761_124_443 }
        )
    }

    var delays: [Double] { lock.withLock { backoffDelays } }
}

final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var logger: RemoteLogger { RemoteLogger { [self] line in lock.withLock { lines.append(line) } } }
    var text: String { lock.withLock { lines.joined(separator: "\n") } }
}

enum Fixtures {
    static let hostPin = "SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"

    static func credentials(pins: Set<String> = [hostPin]) -> SSHCredentials {
        SSHCredentials(user: "me", privateKey: NIOSSHPrivateKey(ed25519Key: .init()), pinnedHostKeys: pins)
    }

    static let endpoint = NWEndpoint.hostPort(host: "192.168.1.20", port: 22)

    @MainActor
    /// `autoAck` stands in for the app's playback queue: every sequenced Mac
    /// frame is acknowledged (unplayed) as soon as it arrives, which the
    /// transport tests use as their sync point.
    static func session(transport: RemoteTransport, clock: TestClock, resumeAfterSeq: Int? = nil,
                        log: RemoteLogger = .silent,
                        endpoints: [NWEndpoint] = [endpoint], autoAck: Bool = true,
                        remoteMode: Bool = true, mediaInbox: MediaInbox? = nil,
                        linkPreviewCache: LinkPreviewCache? = nil) -> RemoteSession {
        var configuration = SessionConfiguration(deviceID: "b6f1c0d2-77a4-4e1b-8c39-2a5d9e0f4b13", deviceName: "Test iPhone",
                                                 appVersion: "0.1", credentials: credentials(),
                                                 resumeAfterSeq: resumeAfterSeq, remoteMode: remoteMode)
        configuration.timing.backoff = Backoff(base: 0.5, cap: 30)
        // RR-588: media lands in a throwaway folder, never the real caches.
        let inbox = mediaInbox ?? MediaInbox(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayRemoteMediaTests-\(UUID().uuidString)", isDirectory: true))
        // RR-617: link previews too.
        let previews = linkPreviewCache ?? LinkPreviewCache(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayRemoteLinkPreviewTests-\(UUID().uuidString)", isDirectory: true))
        let session = RemoteSession(configuration: configuration, transport: transport, endpoints: StaticEndpoints(endpoints),
                                    environment: clock.environment, log: log, mediaInbox: inbox, linkPreviewCache: previews)
        if autoAck {
            session.onInbound = { [weak session] frame in
                guard let seq = frame.seq else { return }
                session?.send(ack: Ack(seq: seq, played: false))
            }
        }
        return session
    }
}

extension XCTestCase {
    /// Polls `condition` on the main actor, yielding to the session's tasks.
    @MainActor
    func eventually(timeout: Double = 3, file: StaticString = #filePath, line: UInt = #line,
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
}
