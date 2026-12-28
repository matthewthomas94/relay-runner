import Foundation
import Network
import Observation
import os
import RelayRemoteProtocol

public struct SessionTiming: Sendable {
    /// Seconds between pings once welcomed. App-level pings keep a NAT mapping
    /// warm and detect a dead path; swift-nio-ssh has no client keepalive, so
    /// sshd's ClientAliveInterval covers the other direction (RR-420).
    public var pingInterval: Double = 15
    /// No inbound line for this long closes the connection.
    public var livenessTimeout: Double = 40
    /// Connecting plus `welcome` must finish within this.
    public var handshakeTimeout: Double = 15
    /// A connection that stayed welcomed this long resets the backoff.
    public var stableAfter: Double = 15
    /// RR-603: how long the session may try to reach the Mac without an
    /// established channel before it counts as an outage (`isOutage`). Covers
    /// the connect on launch and the reconnect on return to the foreground,
    /// including a first attempt that fails while the network path comes up.
    public var connectionGrace: Double = 6
    /// RR-603: the wait before a Workspace request the helper answered with
    /// `app_unavailable` is sent again, and how many times it is.
    public var workspaceRetryDelay: Double = 1
    public var workspaceRetries = 3
    /// RR-617: a link preview the Mac has not answered within this shows as
    /// a plain row. The Mac itself gives up after 5 seconds.
    public var linkPreviewTimeout: Double = 10
    /// RR-669: how long the phone waits for the notes list, a summary, or the
    /// next part of a note's text; for a delete; and for an answer. Each is
    /// longer than the Mac itself takes to give up.
    public var notesTimeout: Double = 25
    public var noteDeleteTimeout: Double = 45
    public var noteAskTimeout: Double = 160
    /// RR-672: when the Mac says nothing about any recording for this long,
    /// they are offered again, and it answers with where each one is.
    public var recordingTimeout: Double = 30
    public var backoff = Backoff()

    public init() {}
}

/// Injected time and randomness so reconnect scheduling is testable.
public struct SessionEnvironment: Sendable {
    public enum SleepReason: Sendable { case backoff, handshake, ping, grace, workspaceRetry, linkPreview, notes, notesRetry, recording }

    /// Monotonic seconds.
    public var now: @Sendable () -> Double
    public var sleep: @Sendable (SleepReason, Double) async throws -> Void
    public var random: @Sendable (ClosedRange<Double>) -> Double
    /// Unix seconds for `ping.t`.
    public var wallClock: @Sendable () -> Int

    public init(now: @escaping @Sendable () -> Double,
                sleep: @escaping @Sendable (SleepReason, Double) async throws -> Void,
                random: @escaping @Sendable (ClosedRange<Double>) -> Double,
                wallClock: @escaping @Sendable () -> Int) {
        self.now = now
        self.sleep = sleep
        self.random = random
        self.wallClock = wallClock
    }

    public static let live = SessionEnvironment(
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { _, seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) },
        random: { Double.random(in: $0) },
        wallClock: { Int(Date().timeIntervalSince1970) }
    )
}

public struct SessionConfiguration: Sendable {
    public var deviceID: String
    public var deviceName: String
    public var appVersion: String
    public var credentials: SSHCredentials
    public var resumeAfterSeq: Int?
    /// The Remote mode switch at launch; see `RemoteSession.setRemoteMode`.
    public var remoteMode: Bool
    public var timing = SessionTiming()

    public init(deviceID: String, deviceName: String, appVersion: String, credentials: SSHCredentials,
                resumeAfterSeq: Int? = nil, remoteMode: Bool = true) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.credentials = credentials
        self.resumeAfterSeq = resumeAfterSeq
        self.remoteMode = remoteMode
    }
}

/// A frame in the session's record.
public struct FrameRecord: Equatable, Sendable, Identifiable {
    public enum Direction: Sendable { case sent, received }

    public let id: Int
    public let direction: Direction
    public let frame: Frame
}

/// Holds one SSH exec channel to the paired Mac at a time and keeps it alive:
/// hello with `resume_after_seq`, acks, utterance retries, pings, and
/// reconnects with exponential backoff and jitter. Frames are only written
/// after the channel is open, so a refused host key sends nothing.
///
/// With no session running on the Mac the channel reaches Relay Runner's
/// session-control socket instead (RR-456, `.connectedToApp`): projects can
/// be listed and a session started or stopped, and once it is ready the
/// channel is reopened so the helper attaches to its voice bridge.
@MainActor
@Observable
public final class RemoteSession {
    public enum State: Equatable, Sendable {
        case idle
        case connecting
        /// Attached to a running session's voice bridge.
        case connected
        /// Reached Relay Runner on the Mac, which has no session to attach to.
        case connectedToApp
        case waiting(retryIn: Double)
        case failed(RemoteFailure)
    }

    public private(set) var state: State = .idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    /// Called on the main actor with each new `state` (RR-545: the app watches
    /// for a connection that does not come back in the background).
    @ObservationIgnored public var onStateChange: ((State) -> Void)?
    public private(set) var records: [FrameRecord] = []
    public private(set) var pending: [PendingUtterance] = []
    public private(set) var expiredCount = 0
    public private(set) var missedUpdates = false
    public private(set) var lastError: ErrorFrame?
    /// The code of the last non-terminal connection failure.
    public private(set) var lastDisconnect: String?
    /// The Mac's latest `session_state` (RR-456).
    public private(set) var macSession: SessionState?
    /// The Mac's reason for a refused or failed session command.
    public private(set) var sessionError: String?
    /// The helper last found Relay Runner not running on the Mac.
    public private(set) var appUnavailable = false
    /// RR-532: the Mac's latest Workspace feed, from `requestWorkspace()`.
    public private(set) var workspace: WorkspaceState?
    /// RR-669: the Mac's notes library, from `requestNotes()`.
    public private(set) var notes: NotesState?
    /// RR-669: the Mac's Relay Runner predates notes on the phone.
    public var notesUnsupported: Bool { macSession.map { $0.appRunning && $0.notes != true } ?? false }
    /// RR-672: how far each recording handed to `sendRecording(_:file:)` has got, by its id.
    public private(set) var recordings: [String: RecordingProgress] = [:]
    /// RR-672: the Mac's Relay Runner predates recordings from the phone;
    /// they wait until it is updated.
    public var recordingsUnsupported: Bool { macSession.map { $0.appRunning && $0.recordings != true } ?? false }
    /// RR-603: the helper kept answering the Workspace request with
    /// `app_unavailable`, so Relay Runner could not serve it. Cleared by the
    /// next request or list.
    public private(set) var workspaceUnavailable = false
    /// RR-603: the session has tried to reach the Mac for
    /// `timing.connectionGrace` seconds without an established channel, or it
    /// stopped for good (`.failed`). A connect or reconnect that lands within
    /// the grace never sets it, so the phone does not flash "Mac unreachable"
    /// while it connects on launch or on return to the foreground.
    public private(set) var isOutage = false
    /// RR-551: the Mac's ticket text replies, keyed by `SessionCore.ticketKey`.
    public private(set) var workspaceTickets: [String: WorkspaceTicketDetail] = [:]
    /// RR-551: the Mac refused `get`, as one that predates ticket text does.
    public private(set) var ticketUnsupported = false
    /// RR-532: the Mac's latest settings, from `requestSettings()` or
    /// `updateSettings(...)`.
    public private(set) var settings: SettingsState?
    /// RR-532: why the Mac refused the last settings command, if it did.
    public private(set) var settingsError: String?
    /// RR-532: every agent's state from the Mac's latest `session_state`, in
    /// table order; empty from a Mac that does not report it.
    public var agents: [AgentStatus] { macSession?.agents ?? [] }
    /// RR-588: the images, GIFs and videos the agents sent, by media id, as
    /// the chat shows them. Progress moves in whole percent.
    public private(set) var media: [String: ReceivedMedia] = [:]
    /// RR-617: what each link card in the chat shows, by URL. The Mac fetches
    /// every preview; the phone never contacts the linked site.
    public private(set) var linkPreviews: [String: LinkPreviewState] = [:]
    /// The commands and skills each agent's CLI takes, by slug, for the chat's
    /// `/` and `$` menu, as the Mac lists them (`requestCommands(agent:)`).
    public private(set) var commandLists: [String: [CommandEntry]] = [:]
    /// RR-644: the card each agent's Mac chat shows while its provider waits
    /// on an answer (a question, an approval, a picker or a panel), by slug.
    public private(set) var promptCards: [String: PromptCard] = [:]
    /// Each agent's work as the Mac's chat shows it (`agent_work`), by slug:
    /// the working row, its to-do list, context and the 5-hour limit.
    public private(set) var agentWork: [String: AgentWork] = [:]
    /// RR-644: the card the phone's answer went to, by slug, until the Mac
    /// says whether it took it.
    public private(set) var promptAnswering: [String: String] = [:]
    /// RR-644: why the Mac refused the phone's last answer, by slug.
    public private(set) var promptRefusals: [String: String] = [:]

    public var resumeAfterSeq: Int? {
        guard let last = core.lastSeq, let ceiling = resumeCeiling?() else { return core.lastSeq }
        return min(last, max(0, ceiling))
    }
    /// The playback queue's `resumeCeiling` (RR-458): a reconnect resumes no
    /// later than this, so a reply whose audio was cut off is replayed whole.
    public var resumeCeiling: (() -> Int?)?
    /// On: the phone owns the microphone and speaker. Off: the Mac speaks and
    /// listens while the phone shows text (RR-454).
    public var remoteMode: Bool { core.remoteMode }

    public static let recordLimit = 200
    /// Acks held while the channel is down; flushed after the next `welcome`.
    public static let ackOutboxLimit = 200

    /// Called on the main actor with every decoded inbound frame that is not a
    /// duplicate (`welcome`, `accepted`, `error` and `pong` included). The app
    /// feeds these to its speech playback queue.
    public var onInbound: ((Frame) -> Void)?
    /// RR-645: the Mac's session wheel asked for Remote mode on or off. The
    /// app changes its switch, as if the user had, which keeps the preference;
    /// the session then answers the Mac with `remote_mode`.
    public var onRemoteModeRequest: ((Bool) -> Void)?
    /// RR-668: whether the chat already holds the version of a long row the
    /// Mac offers, so it is not pulled again on every connection.
    @ObservationIgnored public var holdsChatRow: ((ChatRowFrame) -> Bool)?
    /// RR-668: puts the Mac's long chat rows together.
    @ObservationIgnored private var chatRowInbox = ChatRowInbox()
    private var ackOutbox: [Ack] = []
    /// Files on their way to the Mac, by upload id.
    @ObservationIgnored private var uploads: [String: UploadJob] = [:]
    /// Pieces sent ahead of the Mac's last progress report.
    public static let uploadWindow = 2 * RelayRemoteProtocol.uploadAckPieces

    /// RR-588: where the Mac's media is assembled and kept.
    @ObservationIgnored private let mediaInbox: MediaInbox
    /// RR-617: the previews the Mac sent, kept across launches.
    @ObservationIgnored private let linkPreviewCache: LinkPreviewCache
    /// RR-617: links asked for while no channel was established; sent once one is.
    @ObservationIgnored private var linkPreviewsWanted: [String] = []
    @ObservationIgnored private var linkPreviewTimeouts: [String: Task<Void, Never>] = [:]
    /// When each agent's command list was last asked for.
    @ObservationIgnored private var commandListAskedAt: [String: Double] = [:]
    @ObservationIgnored private let configuration: SessionConfiguration
    @ObservationIgnored private let transport: RemoteTransport
    @ObservationIgnored private let endpoints: EndpointProvider
    @ObservationIgnored private let environment: SessionEnvironment
    @ObservationIgnored private let log: RemoteLogger
    @ObservationIgnored private var core: SessionCore
    @ObservationIgnored private var backoff: Backoff
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var backoffSleep: Task<Void, Error>?
    @ObservationIgnored private var connection: RemoteConnection?
    @ObservationIgnored private var lastInbound: Double = 0
    @ObservationIgnored private var nextRecordID = 0
    /// The session-control channel just saw its session become ready.
    @ObservationIgnored private var reattachNow = false
    /// RR-561: from asking for the Workspace until the Mac's list arrives.
    @ObservationIgnored private var workspaceLoad: OSSignpostIntervalState?
    /// RR-603: the Workspace was asked for. Every channel that becomes
    /// established asks the Mac for it, which also renews the Mac's pushes.
    @ObservationIgnored private var workspaceWanted = false
    /// RR-603: when the Workspace request on this channel went out, until its list arrives.
    @ObservationIgnored private var workspaceSentAt: Double?
    @ObservationIgnored private var workspaceRetriesLeft = 0
    @ObservationIgnored private var workspaceRetry: Task<Void, Never>?
    /// RR-669: the notes were asked for, and whether this channel's Mac has
    /// been sent the request, which also renews its pushes.
    @ObservationIgnored private var notesWanted = false
    @ObservationIgnored private var notesAsked = false
    /// RR-669: runs while the list is awaited.
    @ObservationIgnored private var notesTimer: Task<Void, Never>?
    @ObservationIgnored private var notesRetriesLeft = 0
    @ObservationIgnored private var notesRetry: Task<Void, Never>?
    @ObservationIgnored private let noteRequests = NotesRequests()
    /// RR-672: the recordings on their way, whether this channel's Mac has
    /// been offered them, and the wait for its next word.
    @ObservationIgnored private var recordingOutbox = RecordingOutbox()
    @ObservationIgnored private var recordingsOffered = false
    @ObservationIgnored private var recordingTimer: Task<Void, Never>?
    /// RR-603: counts down `timing.connectionGrace` while no channel is established.
    @ObservationIgnored private var graceTimer: Task<Void, Never>?

    public init(configuration: SessionConfiguration, transport: RemoteTransport, endpoints: EndpointProvider,
                environment: SessionEnvironment = .live, log: RemoteLogger = .system, mediaInbox: MediaInbox = .standard,
                linkPreviewCache: LinkPreviewCache = .standard) {
        self.mediaInbox = mediaInbox
        self.media = mediaInbox.items
        self.linkPreviewCache = linkPreviewCache
        self.linkPreviews = linkPreviewCache.entries.mapValues(LinkPreviewState.ready)
        self.configuration = configuration
        self.transport = transport
        self.endpoints = endpoints
        self.environment = environment
        self.log = log
        self.core = SessionCore(deviceID: configuration.deviceID, deviceName: configuration.deviceName,
                                appVersion: configuration.appVersion, resumeAfterSeq: configuration.resumeAfterSeq,
                                remoteMode: configuration.remoteMode)
        self.backoff = configuration.timing.backoff
    }

    /// Starts connecting; also the way out of `.failed` after the user acts.
    public func start() {
        guard loop == nil else { return }
        backoff.reset()
        isOutage = false
        beginGrace()
        loop = Task { [weak self] in await self?.run() }
    }

    /// Closes the channel and stops reconnecting (the app went to the
    /// background). A `.failed` state is kept so the refusal stays visible.
    public func stop() {
        loop?.cancel()
        loop = nil
        endGrace()
        failUploads(.offline)
        clearNotesRequests()
        pauseRecordings()
        connection?.close()
        connection = nil
        core.connectionClosed()
        clearPrompts()
        if case .failed = state { return }
        state = .idle
    }

    /// Skips the remaining backoff, for example after a network path change.
    public func retryNow() {
        guard case .waiting = state else { return }
        backoff.reset()
        backoffSleep?.cancel()
    }

    /// Queues a typed utterance and sends it when the channel is up.
    /// RR-532: `agent` is the slug of the agent it is for (one of
    /// `RelayRemoteProtocol.agents`); nil sends it to the agent focused on the
    /// Mac, as before. A retry keeps its agent.
    /// RR-668: the Mac's `accepted` names `clientID`.
    @discardableResult
    public func send(text: String, agent: String? = nil, clientID: String = UUID().uuidString.lowercased()) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let utterance = Utterance(clientId: clientID, text: trimmed,
                                  capturedAt: Self.timestamp(Date()), agent: agent)
        guard (try? FrameCodec.encode(.utterance(utterance))) != nil else { return false }
        if let now = core.enqueue(utterance, now: environment.now()) {
            transmit(.utterance(now))
        }
        pending = core.pending
        return true
    }

    /// Sends a file for the agent and returns the path the Mac saved it at
    /// (user, 2026-11-28). The pieces go out a window at a time, paced by the
    /// Mac's progress reports; `progress` runs on the main actor from 0 to 1.
    public func upload(_ data: Data, name: String,
                       progress: @escaping @MainActor (Double) -> Void = { _ in }) async throws -> String {
        guard data.count <= RelayRemoteProtocol.maxUploadBytes else { throw UploadFailure.tooLarge }
        guard connection != nil, core.isWelcomed else { throw UploadFailure.offline }
        let id = UUID().uuidString.lowercased()
        let size = RelayRemoteProtocol.uploadChunkBytes
        let total = max(1, (data.count + size - 1) / size)
        return try await withCheckedThrowingContinuation { continuation in
            uploads[id] = UploadJob(data: data, name: name, total: total, sent: 0,
                                    continuation: continuation, progress: progress)
            pumpUpload(id, received: 0)
        }
    }

    private func pumpUpload(_ id: String, received: Int) {
        guard var job = uploads[id], let connection else { return }
        let size = RelayRemoteProtocol.uploadChunkBytes
        while job.sent < job.total, job.sent < received + Self.uploadWindow {
            let start = job.sent * size
            let piece = job.data.subdata(in: start..<min(start + size, job.data.count))
            transmit(.fileUpload(FileUpload(uploadId: id, name: job.name, index: job.sent, total: job.total,
                                            data: piece.base64EncodedString())), on: connection)
            job.sent += 1
        }
        uploads[id] = job
    }

    private func receive(_ result: UploadResult) {
        guard let job = uploads[result.uploadId] else { return }
        if let path = result.path {
            uploads[result.uploadId] = nil
            job.progress(1)
            job.continuation.resume(returning: path)
        } else if let error = result.error {
            uploads[result.uploadId] = nil
            job.continuation.resume(throwing: UploadFailure.refused(error))
        } else if let received = result.received {
            job.progress(Double(received) / Double(job.total))
            pumpUpload(result.uploadId, received: received)
        }
    }

    /// Ends every upload in flight: the channel closed, or the Mac's helper
    /// is too old to take files.
    private func failUploads(_ failure: UploadFailure) {
        let jobs = uploads.values
        uploads.removeAll()
        for job in jobs { job.continuation.resume(throwing: failure) }
    }

    /// RR-588: Retry on media that failed: the Mac sends it again from the
    /// start. False when no channel is up or the item is not waiting for it.
    @discardableResult
    public func retryMedia(_ id: String) -> Bool {
        guard let connection, let ack = mediaInbox.retry(id) else { return false }
        transmit(.mediaAck(ack), on: connection)
        publishMedia(id)
        return true
    }

    // MARK: Link previews (RR-617)

    /// The image of a ready preview, from the cache.
    public func linkPreviewImageURL(_ preview: CachedLinkPreview) -> URL? {
        linkPreviewCache.imageURL(preview)
    }

    /// Asks the Mac for `url`'s preview, once. A link to a private or local
    /// address is never asked for and shows as a plain row; others show the
    /// plain row until the Mac answers, or for good if it does not answer
    /// within `linkPreviewTimeout`.
    public func requestLinkPreview(_ url: URL) {
        let key = url.absoluteString
        guard linkPreviews[key] == nil else { return }
        guard WebLinks.isPreviewable(url), key.utf8.count <= LinkPreviewRequest.maxURLBytes else {
            linkPreviews[key] = .plain
            return
        }
        linkPreviews[key] = .loading
        if let connection, core.isEstablished {
            sendLinkPreviewRequest(key, on: connection)
        } else {
            linkPreviewsWanted.append(key)
        }
    }

    private func sendLinkPreviewRequest(_ key: String, on connection: RemoteConnection) {
        transmit(.linkPreviewRequest(LinkPreviewRequest(url: key)), on: connection)
        linkPreviewTimeouts[key]?.cancel()
        let wait = configuration.timing.linkPreviewTimeout
        linkPreviewTimeouts[key] = Task { [environment, weak self] in
            guard (try? await environment.sleep(.linkPreview, wait)) != nil else { return }
            guard let self, self.linkPreviews[key] == .loading else { return }
            self.linkPreviewTimeouts[key] = nil
            self.linkPreviews[key] = .plain
        }
    }

    /// The links asked for while the channel was down.
    private func sendWantedLinkPreviews(on connection: RemoteConnection) {
        let wanted = linkPreviewsWanted
        linkPreviewsWanted.removeAll()
        for key in wanted where linkPreviews[key] == .loading { sendLinkPreviewRequest(key, on: connection) }
    }

    // MARK: Command menu

    /// A list asked for this recently is not asked for again, so skills added
    /// on the Mac show up within this long.
    public static let commandListFreshFor: Double = 30

    /// Asks the Mac for `agent`'s commands and skills, unless it was asked
    /// within `commandListFreshFor` or no channel is established; the answer
    /// lands in `commandLists`.
    public func requestCommands(agent: String) {
        let now = environment.now()
        if let asked = commandListAskedAt[agent], now - asked < Self.commandListFreshFor { return }
        guard let connection, core.isEstablished else { return }
        commandListAskedAt[agent] = now
        transmit(.commandListRequest(CommandListRequest(agent: agent)), on: connection)
    }

    // MARK: Prompt cards (RR-644)

    /// Answers the card the Mac shows for `answer.agent`. False when no
    /// channel is established, the card is no longer the one showing, or an
    /// answer to it is still on its way.
    @discardableResult
    public func answerPrompt(_ answer: PromptAnswer) -> Bool {
        guard let connection, core.isEstablished, promptCards[answer.agent]?.cardId == answer.cardId,
              promptAnswering[answer.agent] == nil,
              (try? FrameCodec.encode(.promptAnswer(answer))) != nil else { return false }
        promptAnswering[answer.agent] = answer.cardId
        promptRefusals[answer.agent] = nil
        transmit(.promptAnswer(answer), on: connection)
        return true
    }

    private func receivePrompt(_ frame: Frame) {
        switch frame {
        case .promptCard(let card):
            // A layout this build would draw wrongly stays on the Mac.
            guard card.cardVersion <= PromptCard.currentVersion else {
                log("prompt card ignored: version \(card.cardVersion)")
                promptCards[card.agent] = nil
                return
            }
            if promptCards[card.agent] != card { promptCards[card.agent] = card }
        case .promptCardClear(let clear):
            guard promptCards[clear.agent]?.cardId == clear.cardId else { return }
            promptCards[clear.agent] = nil
            promptAnswering[clear.agent] = nil
            promptRefusals[clear.agent] = nil
        case .promptAnswerResult(let result):
            if promptAnswering[result.agent] == result.cardId { promptAnswering[result.agent] = nil }
            if !result.accepted { promptRefusals[result.agent] = result.reason ?? "The Mac didn't take that answer." }
        default:
            break
        }
    }

    /// A channel that ends takes its cards with it; the Mac offers the ones
    /// still showing when the next one is established.
    private func clearPrompts() {
        if !promptCards.isEmpty { promptCards = [:] }
        if !promptAnswering.isEmpty { promptAnswering = [:] }
        if !promptRefusals.isEmpty { promptRefusals = [:] }
        // The Mac sends every agent's work again on the next channel.
        if !agentWork.isEmpty { agentWork = [:] }
        // It offers a long chat row cut off here again too.
        chatRowInbox = ChatRowInbox()
    }

    private func receive(_ preview: LinkPreview) {
        linkPreviewTimeouts.removeValue(forKey: preview.url)?.cancel()
        linkPreviews[preview.url] = linkPreviewCache.store(preview)
    }

    private func receiveMedia(_ frame: Frame, on connection: RemoteConnection) {
        let ack: MediaAck?
        let id: String
        switch frame {
        case .media(let header):
            ack = mediaInbox.receive(header)
            id = header.mediaId
        case .mediaChunk(let chunk):
            ack = mediaInbox.receive(chunk)
            id = chunk.mediaId
        default:
            return
        }
        if let ack { transmit(.mediaAck(ack), on: connection) }
        publishMedia(id)
    }

    /// Copies an item's state for the chat when it changed by a visible
    /// amount, so a long transfer does not redraw the chat for every chunk.
    private func publishMedia(_ id: String) {
        let current = mediaInbox.items[id]
        if let current, let shown = media[id], case .receiving = current.phase, case .receiving = shown.phase,
           Int(current.progress * 100) == Int(shown.progress * 100) {
            return
        }
        if current != media[id] {
            if current?.phase == .ready || media.count != mediaInbox.items.count {
                media = mediaInbox.items
            } else {
                media[id] = current
            }
        }
    }

    /// Sends a control frame (stop, interrupt, cancel, play, replay) with a
    /// fresh `client_id`. Returns false when the channel is down, since a
    /// control for a reply that may already be over has no value later.
    /// RR-532: `agent` is the slug of the agent it is for; nil is the focused one.
    @discardableResult
    public func send(control action: ControlAction, agent: String? = nil) -> Bool {
        guard connection != nil, core.isWelcomed else { return false }
        transmit(.control(Control(clientId: UUID().uuidString.lowercased(), action: action, agent: agent)))
        return true
    }

    /// Lists projects, or starts, stops or inspects the Mac's session (RR-456).
    /// Works attached to a voice bridge, where the helper hands it to the app,
    /// and on a session-control channel. False when no channel is up: a
    /// start or stop the user asked for minutes ago should not run later.
    /// RR-523: `agent` is the slug of the agent a start asks for; without it
    /// the Mac starts its most recently active agent, or Puck. RR-532: a start
    /// without `projectID` starts in the Mac's built-in general-tasks project.
    @discardableResult
    public func send(sessionCommand action: SessionAction, projectID: String? = nil, agent: String? = nil) -> Bool {
        guard let connection, core.isEstablished else { return false }
        core.sessionCommandSent()
        sessionError = nil
        transmit(.sessionCommand(Self.sessionCommand(action, projectID: projectID, agent: agent)), on: connection)
        return true
    }

    /// RR-532: asks the Mac for its Workspace; the answer lands in `workspace`.
    /// Works on either kind of channel. False when no channel is up. RR-603:
    /// the ask is kept either way, so it goes out as soon as a channel is
    /// established, and again on every later one so the Mac keeps pushing.
    @discardableResult
    public func requestWorkspace() -> Bool {
        workspaceWanted = true
        workspaceUnavailable = false
        workspaceRetriesLeft = configuration.timing.workspaceRetries
        guard let connection, core.isEstablished else {
            log("workspace request queued until connected")
            return false
        }
        sendWorkspaceRequest(on: connection)
        return true
    }

    private func sendWorkspaceRequest(on connection: RemoteConnection) {
        if workspaceLoad == nil { workspaceLoad = RelayPerf.begin("WorkspaceLoad") }
        if workspaceSentAt == nil { workspaceSentAt = environment.now() }
        transmit(.workspaceCommand(WorkspaceCommand(clientId: UUID().uuidString.lowercased())), on: connection)
    }

    /// RR-603: the helper could not hand the Workspace request to Relay Runner
    /// (`app_unavailable`). It opens that link again on the next request, so
    /// ask again shortly, a few times, before reporting it.
    private func workspaceRefused(on connection: RemoteConnection) {
        guard workspaceSentAt != nil, workspaceRetry == nil else { return }
        guard workspaceRetriesLeft > 0 else {
            log("workspace unavailable: app_unavailable")
            workspaceSentAt = nil
            workspaceUnavailable = true
            return
        }
        workspaceRetriesLeft -= 1
        log("workspace refused: app_unavailable, asking again")
        let delay = configuration.timing.workspaceRetryDelay
        workspaceRetry = Task { [environment, weak self] in
            try? await environment.sleep(.workspaceRetry, delay)
            guard !Task.isCancelled, let self else { return }
            self.workspaceRetry = nil
            guard self.connection === connection, self.core.isEstablished else { return }
            self.sendWorkspaceRequest(on: connection)
        }
    }

    /// RR-603: starts counting down the grace unless it is already running or
    /// an outage is already reported.
    private func beginGrace() {
        guard graceTimer == nil, !isOutage else { return }
        let grace = configuration.timing.connectionGrace
        graceTimer = Task { [environment, weak self] in
            try? await environment.sleep(.grace, grace)
            guard !Task.isCancelled, let self else { return }
            self.graceTimer = nil
            guard !self.core.isEstablished else { return }
            self.log("no connection within the grace")
            self.isOutage = true
        }
    }

    private func endGrace() {
        graceTimer?.cancel()
        graceTimer = nil
    }

    /// RR-551: asks the Mac for one ticket's text; the answer lands in
    /// `workspaceTickets`, or `ticketUnsupported` is set by a Mac that predates
    /// it. Works on either kind of channel. False when no channel is up.
    @discardableResult
    public func requestWorkspaceTicket(projectID: String, ticketID: String) -> Bool {
        guard let connection, core.isEstablished else { return false }
        core.ticketRequested()
        ticketUnsupported = false
        transmit(.workspaceCommand(WorkspaceCommand(clientId: UUID().uuidString.lowercased(), action: .get,
                                                    projectId: projectID, ticketId: ticketID)), on: connection)
        return true
    }

    /// RR-551: drops the text held for a ticket, so the next open starts empty.
    public func forgetWorkspaceTicket(projectID: String, ticketID: String) {
        core.forgetTicket(projectID: projectID, ticketID: ticketID)
        workspaceTickets = core.workspaceTickets
    }

    // MARK: Notes (RR-669)

    /// Asks the Mac for its notes library; the answer, and a fresh list
    /// whenever the library changes, lands in `notes`. Like
    /// `requestWorkspace()`, the ask is kept while no channel is up and sent
    /// again on every later one. `notesUnsupported` says when the Mac is too
    /// old to answer, and it is then not asked.
    @discardableResult
    public func requestNotes() -> Bool {
        notesWanted = true
        notesAsked = false
        notesRetriesLeft = configuration.timing.workspaceRetries
        guard let connection, core.isEstablished else { return false }
        askForNotes(on: connection)
        return true
    }

    /// Sends the wanted request once the Mac has said it has notes. A list
    /// that does not come in time ends as an error, or a stale list.
    private func askForNotes(on connection: RemoteConnection) {
        guard notesWanted, !notesAsked else { return }
        guard !notesUnsupported else { return endNotesWait() }
        if notesTimer == nil {
            let wait = configuration.timing.notesTimeout
            notesTimer = Task { [environment, weak self] in
                guard (try? await environment.sleep(.notes, wait)) != nil, !Task.isCancelled else { return }
                self?.notesFailed(NotesFailure.noAnswer.message)
            }
        }
        guard core.macSession?.notes == true else { return }
        notesAsked = true
        transmit(.notesCommand(NotesCommand(clientId: UUID().uuidString.lowercased())), on: connection)
    }

    private func notesFailed(_ reason: String) {
        endNotesWait()
        core.notesFailed(reason)
        notes = core.notes
    }

    private func endNotesWait() {
        notesTimer?.cancel()
        notesTimer = nil
        notesRetry?.cancel()
        notesRetry = nil
    }

    /// The helper could not reach Relay Runner. It tries again on the next
    /// request (RR-603), so the list is asked for again a few times.
    private func notesRefused(on connection: RemoteConnection) {
        noteRequests.failAll(.refused(NotesFailure.appNotRunning))
        guard notesTimer != nil, notesRetry == nil else { return }
        guard notesRetriesLeft > 0 else { return notesFailed(NotesFailure.appNotRunning) }
        notesRetriesLeft -= 1
        let delay = configuration.timing.workspaceRetryDelay
        notesRetry = Task { [environment, weak self] in
            try? await environment.sleep(.notesRetry, delay)
            guard !Task.isCancelled, let self else { return }
            self.notesRetry = nil
            guard self.connection === connection, self.core.isEstablished else { return }
            self.notesAsked = false
            // Until the Mac has said it has notes, ask it that.
            if self.core.macSession?.notes != true {
                self.transmit(.sessionCommand(Self.sessionCommand(.state)), on: connection)
            }
            self.askForNotes(on: connection)
        }
    }

    private func clearNotesRequests() {
        noteRequests.failAll(.offline)
        endNotesWait()
        notesAsked = false
    }

    /// One note's summary, and whether it has text and a transcript to copy.
    /// This and the other calls about one note throw `NotesFailure`.
    public func noteDetail(_ noteID: String) async throws -> NoteDetail {
        let answer = try await askAboutNote(NotesCommand(clientId: UUID().uuidString.lowercased(), action: .get, noteId: noteID),
                                            wait: configuration.timing.notesTimeout)
        guard case .detail(let detail) = answer else { throw NotesFailure.noAnswer }
        return detail
    }

    /// One note's whole Markdown or transcript, as the Mac copies it.
    public func noteText(_ noteID: String, format: NoteTextFormat) async throws -> String {
        let answer = try await askAboutNote(NotesCommand(clientId: UUID().uuidString.lowercased(), action: .text, noteId: noteID,
                                                         format: format), wait: configuration.timing.notesTimeout)
        guard case .text(let text) = answer else { throw NotesFailure.noAnswer }
        return text
    }

    /// Deletes one note on the Mac. The Mac then sends the shorter list.
    public func deleteNote(_ noteID: String) async throws {
        _ = try await askAboutNote(NotesCommand(clientId: UUID().uuidString.lowercased(), action: .delete, noteId: noteID),
                                   wait: configuration.timing.noteDeleteTimeout)
    }

    /// Asks about one note. `messages` is the conversation so far, oldest
    /// first, ending with the new question; the oldest turns are left out
    /// when they do not fit one frame.
    public func askNote(_ noteID: String, messages: [NoteTurn]) async throws -> NoteAnswer {
        let whole = NotesCommand(clientId: UUID().uuidString.lowercased(), action: .ask, noteId: noteID, messages: messages)
        guard let command = NotesRequests.fitting(whole) else { throw NotesFailure.refused(NotesFailure.questionTooLong) }
        let answer = try await askAboutNote(command, wait: configuration.timing.noteAskTimeout)
        guard case .reply(let reply) = answer else { throw NotesFailure.noAnswer }
        return reply
    }

    private func askAboutNote(_ command: NotesCommand, wait: Double) async throws -> NotesRequests.Answer {
        guard let connection, core.isEstablished else { throw NotesFailure.offline }
        guard !notesUnsupported else { throw NotesFailure.unsupported }
        return try await withCheckedThrowingContinuation { continuation in
            noteRequests.add(command.clientId, continuation) { [environment] in try await environment.sleep(.notes, wait) }
            transmit(.notesCommand(command), on: connection)
        }
    }

    // MARK: Recordings (RR-672)

    /// Hands a saved recording to the Mac, which makes the note. It needs no
    /// connection: it goes when there is one, carries on from the part it had
    /// reached, and `recordings` says how far it is. Call it again to retry
    /// one that was refused or failed, and after a launch for each one not yet
    /// `saved`; the same offer never makes a second note.
    public func sendRecording(_ offer: RecordingOffer, file: URL) {
        recordingOutbox.add(offer, file: file)
        publishRecordings()
        recordingsOffered = false
        if let connection, core.isEstablished { offerRecordings(on: connection) }
    }

    /// Offers the recordings once the Mac has said it takes them.
    private func offerRecordings(on connection: RemoteConnection) {
        guard !recordingsOffered, core.macSession?.recordings == true else { return }
        recordingsOffered = true
        recordingOutbox.offers().forEach { transmit($0, on: connection) }
        awaitRecordingStatus(on: connection)
    }

    private func receive(_ status: RecordingStatus, on connection: RemoteConnection) {
        recordingOutbox.receive(status).forEach { transmit($0, on: connection) }
        publishRecordings()
        awaitRecordingStatus(on: connection)
    }

    private func awaitRecordingStatus(on connection: RemoteConnection) {
        recordingTimer?.cancel()
        recordingTimer = nil
        guard recordingOutbox.isWaitingForTheMac else { return }
        let wait = configuration.timing.recordingTimeout
        recordingTimer = Task { [environment, weak self] in
            guard (try? await environment.sleep(.recording, wait)) != nil, !Task.isCancelled, let self,
                  self.connection === connection, self.core.isEstablished else { return }
            self.recordingsOffered = false
            self.offerRecordings(on: connection)
        }
    }

    private func pauseRecordings() {
        recordingTimer?.cancel()
        recordingTimer = nil
        recordingsOffered = false
        recordingOutbox.disconnected()
        publishRecordings()
    }

    private func publishRecordings() {
        let progress = recordingOutbox.progress
        if recordings != progress { recordings = progress }
    }

    /// RR-532: asks the Mac for its settings; the answer lands in `settings`.
    /// False when no channel is up.
    @discardableResult
    public func requestSettings() -> Bool {
        send(settingsCommand: SettingsCommand(clientId: UUID().uuidString.lowercased(), action: .get))
    }

    /// RR-532: changes only the settings given; nil leaves one alone. Values
    /// come from `settings`' option lists. The Mac answers with its settings
    /// after the change, or with the unchanged ones and `settingsError` when it
    /// refuses. False when no channel is up: a change should not land later.
    @discardableResult
    public func updateSettings(speechSpeedPercent: Int? = nil, model: String? = nil, effort: String? = nil,
                               sizing: String? = nil) -> Bool {
        send(settingsCommand: SettingsCommand(clientId: UUID().uuidString.lowercased(), action: .set,
                                              speechSpeedPercent: speechSpeedPercent, model: model, effort: effort,
                                              sizing: sizing))
    }

    /// Changes one agent's work style (`RelayRemoteProtocol.workStyles`). The
    /// agent routes its next request by it, and its `session_state` entry
    /// reports it. False when no channel is up.
    @discardableResult
    public func updateWorkStyle(_ style: String, agent: String) -> Bool {
        send(settingsCommand: SettingsCommand(clientId: UUID().uuidString.lowercased(), action: .set,
                                              agent: agent, workStyle: style))
    }

    private func send(settingsCommand command: SettingsCommand) -> Bool {
        guard let connection, core.isEstablished else { return false }
        core.settingsCommandSent()
        settingsError = nil
        transmit(.settingsCommand(command), on: connection)
        return true
    }

    /// Changes the Remote mode switch. A connected Mac hears it at once; the
    /// next `hello` carries it either way, so a change made offline still lands.
    public func setRemoteMode(_ enabled: Bool) {
        guard core.remoteMode != enabled else { return }
        core.remoteMode = enabled
        transmit(.remoteMode(RemoteMode(clientId: UUID().uuidString.lowercased(), enabled: enabled)))
    }

    /// RR-673: this phone started recording a note at `startedAt`, or (nil)
    /// saved or cancelled it; a pause changes nothing. A connected Mac hears it
    /// at once and speaks nothing meanwhile; every `hello` restates it.
    public func setRecording(startedAt: Date?) {
        let started = startedAt.map { Int($0.timeIntervalSince1970) }
        guard core.recordingStartedAt != started else { return }
        core.recordingStartedAt = started
        if let connection, core.isWelcomed { sendRecordingState(on: connection) }
    }

    /// RR-673: a note is being recorded, on this phone or on the connected
    /// Mac: nothing may be heard and Play is refused.
    public var isTakingNotes: Bool { core.isTakingNotes }

    private func sendRecordingState(on connection: RemoteConnection) {
        let seconds = core.recordingSeconds(at: environment.wallClock())
        transmit(.recordingState(RecordingState(clientId: UUID().uuidString.lowercased(), recording: seconds != nil,
                                                recordingSeconds: seconds)), on: connection)
    }

    /// RR-645: applies the Mac's Remote mode request and answers with the
    /// switch as it is now, also when it was already so, on the channel the
    /// request came on: a bridge, or the app's own socket when no session runs.
    /// The switch is set first, so the app's change sends nothing more.
    private func answer(_ request: RemoteModeRequest, on connection: RemoteConnection) {
        core.remoteMode = request.enabled
        onRemoteModeRequest?(request.enabled)
        log("remote mode set by the Mac: \(request.enabled ? "on" : "off")")
        transmit(.remoteMode(RemoteMode(clientId: UUID().uuidString.lowercased(), enabled: core.remoteMode)), on: connection)
    }

    /// Acknowledges a Mac frame. While the channel is down the ack waits in a
    /// bounded outbox so a reply that finished playing during a reconnect is
    /// still recorded as played.
    public func send(ack: Ack) {
        if connection != nil, core.isWelcomed {
            transmit(.ack(ack))
            return
        }
        ackOutbox.append(ack)
        if ackOutbox.count > Self.ackOutboxLimit {
            ackOutbox.removeFirst(ackOutbox.count - Self.ackOutboxLimit)
        }
    }

    public func dismissMissedUpdates() {
        core.clearMissedUpdates()
        missedUpdates = false
    }

    // MARK: Connection loop

    private func run() async {
        while !Task.isCancelled {
            state = .connecting
            var welcomedAt: Double?
            do {
                welcomedAt = try await connectAndServe()
            } catch let failure as RemoteFailure where failure.isTerminal && !Task.isCancelled {
                core.connectionFailed()
                appUnavailable = core.appUnavailable
                finishConnection()
                endGrace()
                isOutage = true
                state = .failed(failure)
                log("session stopped: \(failure.code)")
                loop = nil
                return
            } catch {
                core.connectionFailed()
                appUnavailable = core.appUnavailable
                if !Task.isCancelled {
                    lastDisconnect = RemoteFailure.code(for: error)
                    log("connection ended: \(RemoteFailure.code(for: error))")
                }
            }
            // After stop() the session may already belong to a newer loop.
            guard !Task.isCancelled else { return }
            finishConnection()
            beginGrace()
            if reattachNow {
                // The session the phone asked for is up: attach to it now.
                reattachNow = false
                backoff.reset()
                log("attaching to the new session")
                continue
            }

            if let welcomedAt, environment.now() - welcomedAt >= configuration.timing.stableAfter {
                backoff.reset()
            }
            let delay = backoff.nextDelay(random: environment.random)
            state = .waiting(retryIn: delay)
            log("reconnect scheduled: attempt \(backoff.attempt)")
            let sleeper = Task { [environment] in try await environment.sleep(.backoff, delay) }
            backoffSleep = sleeper
            await withTaskCancellationHandler {
                _ = await sleeper.result
            } onCancel: {
                sleeper.cancel()
            }
            backoffSleep = nil
        }
    }

    /// Returns when the connection was welcomed by a bridge or answered by the
    /// session-control socket, or nil when it ended before either.
    private func connectAndServe() async throws -> Double? {
        let timing = configuration.timing
        let connection = try await openChannel()
        guard !Task.isCancelled else {
            connection.close()
            throw CancellationError()
        }
        self.connection = connection
        lastInbound = environment.now()

        let handshake = Task { [environment, weak self] in
            try await environment.sleep(.handshake, timing.handshakeTimeout)
            guard let self, !self.core.isEstablished else { return }
            self.lastDisconnect = RemoteFailure.handshakeTimeout.code
            connection.close()
        }
        var pinger: Task<Void, Error>?
        defer {
            handshake.cancel()
            pinger?.cancel()
        }

        let hello = core.connectionOpened(resumeCeiling: resumeCeiling?(), wallClock: environment.wallClock())
        let recordingInHello = core.recordingStartedAt
        transmit(.hello(hello), on: connection)
        var welcomedAt: Double?
        var welcome: OSSignpostIntervalState? = RelayPerf.begin("ConnectWelcome")
        defer { if let welcome { RelayPerf.end("ConnectWelcome", welcome) } }
        for try await line in connection.lines {
            // After stop() a buffered line must not bring the session back.
            guard !Task.isCancelled else { break }
            lastInbound = environment.now()
            let frame: Frame
            do {
                frame = try FrameCodec.decode(line)
            } catch {
                log("frame ignored: \((error as? FrameError)?.code ?? "decode")")
                continue
            }
            if case .workspaceState = frame {
                endWorkspaceLoad()
                if let sentAt = workspaceSentAt {
                    log("workspace answered in \(Int((environment.now() - sentAt) * 1000)) ms")
                }
                workspaceSentAt = nil
                workspaceUnavailable = false
            }
            if case .error(let error) = frame, error.code == "app_unavailable" {
                workspaceRefused(on: connection)
                notesRefused(on: connection)
            }
            if case .uploadResult(let result) = frame {
                receive(result)
                continue
            }
            if case .linkPreview(let preview) = frame {
                receive(preview)
                continue
            }
            if case .commandList(let list) = frame {
                commandLists[list.agent] = list.commands
                continue
            }
            if case .remoteModeRequest(let request) = frame {
                answer(request, on: connection)
                continue
            }
            switch frame {
            case .promptCard, .promptCardClear, .promptAnswerResult:
                receivePrompt(frame)
                continue
            // RR-669: answers about one note go to whoever asked, never the record.
            case .noteDetail, .noteText, .noteDeleted, .noteAnswer:
                if let ack = noteRequests.receive(frame) { transmit(.mediaAck(ack), on: connection) }
                continue
            case .recordingStatus(let status):
                receive(status, on: connection)
                continue
            case .notesState:
                endNotesWait()
            case .agentWork(let work):
                // Also reaches `onInbound`, which files its tool calls in the chat.
                if agentWork[work.agent] != work { agentWork[work.agent] = work }
            default:
                break
            }
            // RR-588: chunks are answered here and never recorded; a header
            // also reaches `onInbound` so the chat can show it.
            if case .mediaChunk = frame {
                receiveMedia(frame, on: connection)
                continue
            }
            if case .media = frame { receiveMedia(frame, on: connection) }
            // RR-668: a long row reaches `onInbound` once it is whole.
            if case .chatRow(let row) = frame {
                let reaction = chatRowInbox.receive(row, holds: holdsChatRow?(row) ?? false)
                for ack in reaction.acks { transmit(.mediaAck(ack), on: connection) }
                if let whole = reaction.whole { onInbound?(.chatRow(whole)) }
                continue
            }
            if case .error(let error) = frame, ["unknown_type", "unexpected_frame"].contains(error.code) {
                failUploads(.unsupported)
                noteRequests.failAll(.unsupported)
            }
            let wasEstablished = core.isEstablished
            let reaction = core.receive(frame, now: environment.now())
            if reaction.isNew { append(.received, frame) }
            expiredCount += reaction.expired.count
            for out in reaction.send { transmit(out, on: connection) }
            if !wasEstablished, core.isEstablished {
                welcomedAt = environment.now()
                if let welcome { RelayPerf.end("ConnectWelcome", welcome) }
                welcome = nil
                lastDisconnect = nil
                endGrace()
                isOutage = false
                if core.isWelcomed {
                    state = .connected
                    log("welcomed")
                    flushAckOutbox(on: connection)
                    // The first ping doubles as the replay barrier.
                    transmit(.ping(Ping(t: environment.wallClock())), on: connection)
                    // RR-673: it changed after `hello` went out.
                    if core.recordingStartedAt != recordingInHello { sendRecordingState(on: connection) }
                    // Which project this session belongs to (RR-456).
                    transmit(.sessionCommand(Self.sessionCommand(.state)), on: connection)
                } else {
                    state = .connectedToApp
                    log("reached the app without a session")
                    transmit(.ping(Ping(t: environment.wallClock())), on: connection)
                }
                if workspaceWanted {
                    workspaceRetriesLeft = configuration.timing.workspaceRetries
                    sendWorkspaceRequest(on: connection)
                }
                sendWantedLinkPreviews(on: connection)
                pinger = startPinger(connection)
            }
            pending = core.pending
            missedUpdates = core.missedUpdates
            lastError = core.lastError
            macSession = core.macSession
            sessionError = core.sessionError
            appUnavailable = core.appUnavailable
            workspace = core.workspace
            workspaceTickets = core.workspaceTickets
            notes = core.notes
            ticketUnsupported = core.ticketUnsupported
            settings = core.settings
            settingsError = core.settingsError
            if core.isEstablished {
                askForNotes(on: connection)
                offerRecordings(on: connection)
            }
            if reaction.isNew || frame.seq == nil { onInbound?(frame) }
            if let reattach = reaction.reattach {
                reattachNow = reattach == .now
                log("session ready: reconnecting to attach")
                connection.close()
                break
            }
        }
        return welcomedAt
    }

    /// Acks that waited out a disconnect. One above the Mac's current seq
    /// belongs to a sequence that no longer exists (the bridge restarted).
    private func flushAckOutbox(on connection: RemoteConnection) {
        guard !ackOutbox.isEmpty else { return }
        let serverSeq = core.welcome?.serverSeq ?? 0
        let held = ackOutbox
        ackOutbox.removeAll()
        for ack in held where ack.seq <= serverSeq {
            transmit(.ack(ack), on: connection)
        }
        log("ack outbox flushed")
    }

    /// Tries each candidate in order. A refused host key stops at once. A
    /// refused device key moves on to the next address, because a key paired
    /// with "Only from my home network and Tailscale" carries a `from=` list
    /// that sshd checks against the client address, so the same Mac can refuse
    /// one address and accept another. The refusal becomes terminal only when
    /// no candidate connected and every one that answered refused the key.
    private func openChannel() async throws -> RemoteConnection {
        let resolve = RelayPerf.begin("ConnectResolve")
        let candidates = await endpoints.candidates()
        RelayPerf.end("ConnectResolve", resolve)
        var lastFailure: Error = RemoteFailure.unreachable
        var keyRejected = false
        for endpoint in candidates {
            try Task.checkCancellation()
            let ssh = RelayPerf.begin("ConnectSSH")
            defer { RelayPerf.end("ConnectSSH", ssh) }
            do {
                let connection = try await transport.connect(to: endpoint, credentials: configuration.credentials)
                log("channel open: \(Self.describe(endpoint))")
                return connection
            } catch RemoteFailure.authenticationRejected {
                keyRejected = true
                log("candidate refused: \(Self.describe(endpoint)) \(RemoteFailure.authenticationRejected.code)")
            } catch let failure as RemoteFailure where failure.isTerminal {
                throw failure
            } catch {
                lastFailure = error
                log("candidate failed: \(Self.describe(endpoint)) \((error as? RemoteFailure)?.code ?? "error")")
            }
        }
        if keyRejected { throw RemoteFailure.authenticationRejected }
        throw lastFailure
    }

    /// Host and port only, for the transport log: the address a connection
    /// was tried on, never any key material.
    private static func describe(_ endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, let port) = endpoint { return "\(host):\(port)" }
        return "\(endpoint)"
    }

    private func startPinger(_ connection: RemoteConnection) -> Task<Void, Error> {
        let timing = configuration.timing
        return Task { [environment, weak self] in
            while true {
                try await environment.sleep(.ping, timing.pingInterval)
                guard let self else { return }
                if environment.now() - self.lastInbound > timing.livenessTimeout {
                    self.lastDisconnect = RemoteFailure.livenessTimeout.code
                    connection.close()
                    return
                }
                self.transmit(.ping(Ping(t: environment.wallClock())), on: connection)
            }
        }
    }

    private func endWorkspaceLoad() {
        if let workspaceLoad { RelayPerf.end("WorkspaceLoad", workspaceLoad) }
        workspaceLoad = nil
    }

    private func finishConnection() {
        endWorkspaceLoad()
        workspaceSentAt = nil
        workspaceRetry?.cancel()
        workspaceRetry = nil
        failUploads(.offline)
        clearNotesRequests()
        pauseRecordings()
        connection?.close()
        connection = nil
        core.connectionClosed()
        clearPrompts()
    }

    private func transmit(_ frame: Frame) {
        guard let connection, core.isWelcomed else { return }
        transmit(frame, on: connection)
    }

    private func transmit(_ frame: Frame, on connection: RemoteConnection) {
        guard let line = try? FrameCodec.encode(frame) else { return }
        connection.send(line)
        switch frame {
        case .hello, .utterance, .control, .remoteMode, .recordingState, .sessionCommand, .workspaceCommand, .settingsCommand:
            append(.sent, frame)
        default: break
        }
    }

    private static func sessionCommand(_ action: SessionAction, projectID: String? = nil,
                                       agent: String? = nil) -> SessionCommand {
        SessionCommand(clientId: UUID().uuidString.lowercased(), action: action, projectId: projectID, agent: agent)
    }

    private func append(_ direction: FrameRecord.Direction, _ frame: Frame) {
        records.append(FrameRecord(id: nextRecordID, direction: direction, frame: frame))
        nextRecordID += 1
        if records.count > Self.recordLimit { records.removeFirst(records.count - Self.recordLimit) }
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// Why a file did not reach the Mac.
public enum UploadFailure: Error, Equatable {
    case offline
    case tooLarge
    /// The Mac's Relay Runner predates file uploads.
    case unsupported
    /// The Mac's reason, such as a full disk.
    case refused(String)
}

private struct UploadJob {
    let data: Data
    let name: String
    let total: Int
    var sent: Int
    let continuation: CheckedContinuation<String, Error>
    let progress: @MainActor (Double) -> Void
}
