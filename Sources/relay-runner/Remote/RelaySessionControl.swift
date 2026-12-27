import Foundation
import RelayRemoteProtocol

/// What the session-control socket needs from the app (RR-456). `AppState`
/// supplies the live closures; tests inject fakes.
struct RelaySessionControlHost {
    struct Project: Equatable {
        let id: String
        let name: String
        let path: String
        /// `RegisteredProjectAvailability.rawValue`.
        let availability: String
    }

    struct LiveSession: Equatable {
        let projectID: String?
        let name: String
        /// RR-523: the agent this session runs.
        var agent: SessionAgent = .puck
        /// RR-534: its provider is ready for input.
        var ready = true
    }

    /// RR-534: what each agent is doing, from the sources the notch glyph
    /// resolves (`NotchSessionStatus.resolve`) and the agent cards.
    struct Activity: Equatable {
        /// The agent a launch was accepted for, before its session is live.
        var launching: SessionAgent?
        /// The agent receiving the Mac recording (the notch's Listening).
        var listening: SessionAgent?
        /// The agent whose reply is playing (the notch's Playing).
        var playing: SessionAgent?
        /// Agents running a turn: the notch's Working for the active agent,
        /// and every agent whose provider turn is active.
        var working: Set<SessionAgent> = []
        /// The card's "Currently working on" description, per agent.
        var workingOn: [SessionAgent: String] = [:]
        /// RR-649: each agent's orb cue, so the phone's orb plays what the Mac's does.
        var orbs: [SessionAgent: AgentOrbStatus] = [:]
    }

    struct Snapshot: Equatable {
        /// Live embedded sessions, the focused one first.
        var live: [LiveSession] = []
        /// RR-523: the active agent, when its session is live.
        var activeAgent: SessionAgent?
        /// `newSession` accepted a launch that has not produced a live session yet.
        var launching = false
        /// Why Start is unavailable right now, worded as the session wheel words it.
        var startBlockedReason: String?
        /// RR-534: per-agent activity for `session_state.agents`.
        var activity = Activity()
        /// RR-673: the Mac is recording a note.
        var recordingNote = false
    }

    /// Registered projects in display order (`ProjectRegistryV2Service.projects()`).
    var projects: () -> [Project]
    var snapshot: () -> Snapshot
    /// The Workspace Start path, `AppState.newSession(workingDirectory:agent:)`. A nil
    /// agent, a Remote start from an older phone build, starts the most recently
    /// active agent, or Puck. False when it refused.
    var start: (_ path: String, _ agent: SessionAgent?) -> Bool
    /// `AppState.endSession()`.
    var stop: () -> Void
    /// The app's current session message; one that appears during a refused start explains it.
    var message: () -> String?
    /// RR-532: the built-in general-tasks project's id, which a `start`
    /// without `project_id` uses, as the Mac's own Start Session does. Nil
    /// when the registry cannot provide it.
    var generalTasksProjectID: () -> String? = { nil }
    /// RR-536: the app's config and `AppState.saveConfig`, which the phone's
    /// `settings_command` reads and changes.
    var config: () -> AppConfig = { AppConfig() }
    var saveConfig: (AppConfig) -> Void = { _ in }
}

/// The app's side of remote session control (RR-456), shared by every
/// connection on the session-control socket. The forced-command helper opens
/// each connection with `identify`; the phone then sends `hello`, `ping` and
/// `session_command` frames. Commands are answered, and changes pushed, as
/// `session_state`. RR-532: `settings_command` is answered here too, by its
/// own handler; `workspace_command` and `notes_command` are validated here and answered by the server. The phone's provider, model
/// and effort are not chosen by a start: a session started from the phone
/// uses the Mac's defaults and is otherwise identical to one started from the
/// Workspace. Main-thread only, like the `AppState` it calls; the server hops
/// there for every line.
final class RelaySessionControl {
    private let host: RelaySessionControlHost
    private var dedup = ClientIDDeduplicator()
    /// A start this socket requested that has not been seen ready yet.
    private var pendingStart: (id: String, name: String)?
    private var failure: (id: String, name: String, error: String)?
    /// Set by `stop` until the sessions are gone, so the phone sees `none` at once.
    private var stopRequested = false
    private var lastPushed: SessionState?
    /// The settings the phone last saw, answered or pushed (RR-536).
    private var lastSettings: SettingsState?
    /// Whether the voice bridge's Relay Remote socket answers `status` with
    /// `running`. The server probes it before every line and tick.
    var bridgeAccepting = false

    init(host: RelaySessionControlHost) {
        self.host = host
    }

    /// The replies to one line from the helper, in order. `hello` and frames
    /// meant for a voice bridge get none: there is no bridge on this socket.
    func handle(line: Data) -> [Frame] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        switch type {
        case "identify":
            return [.sessionState(state(includingProjects: true))]
        case "ping", "session_command", "workspace_command", "settings_command", "notes_command":
            if type == "settings_command", let reply = RelayRemoteSettings.refusal(forKeysIn: object, host: host) {
                return [.settingsState(reply)]
            }
            let frame: Frame
            do {
                frame = try FrameCodec.decode(line)
            } catch {
                let code = (error as? FrameError)?.code ?? "invalid_json"
                return [.error(ErrorFrame(code: code, message: "Frame rejected"))]
            }
            switch frame {
            case .ping(let ping): return [.pong(Pong(t: ping.t))]
            case .sessionCommand(let command): return [.sessionState(perform(command))]
            // RR-535: the Workspace needs the daemon, so the socket server answers it
            // asynchronously (`RelaySessionControlServer.serveWorkspace`).
            // RR-669: and the notes library (`serveNotes`).
            case .workspaceCommand, .notesCommand: return []
            case .settingsCommand(let command):
                let reply = RelayRemoteSettings.reply(to: command, host: host)
                lastSettings = RelayRemoteSettings.state(host.config())
                return [.settingsState(reply)]
            default: return []
            }
        default:
            return []
        }
    }

    /// The state to push to every connection, when it changed since the last push.
    func pushIfChanged() -> SessionState? {
        let current = state()
        guard current != lastPushed else { return nil }
        lastPushed = current
        return current
    }

    /// RR-536: the settings, when they changed on the Mac since the phone last
    /// saw them. The first call only takes the baseline.
    func settingsPushIfChanged() -> SettingsState? {
        let current = RelayRemoteSettings.state(host.config())
        defer { lastSettings = current }
        guard let last = lastSettings, last != current else { return nil }
        return current
    }

    func state(includingProjects: Bool = false, error: String? = nil) -> SessionState {
        let snapshot = host.snapshot()
        if stopRequested, snapshot.live.isEmpty, !snapshot.launching { stopRequested = false }
        var result = SessionState(appRunning: true, session: .noSession, notes: true,
                                  recording: snapshot.recordingNote ? true : nil, recordings: true)
        if stopRequested {
            // Ending: the Mac's own controls revert at once, and so does the phone.
        } else if let running = snapshot.live.first {
            result.session = bridgeAccepting ? .ready : .starting
            result.projectId = running.projectID
            result.projectName = running.name
            failure = nil
            if bridgeAccepting { pendingStart = nil }
        } else if snapshot.launching {
            result.session = .starting
            result.projectId = pendingStart?.id
            result.projectName = pendingStart?.name
        } else {
            if let pending = pendingStart {
                failure = (pending.id, pending.name, "The session for \(pending.name) ended before it was ready.")
                pendingStart = nil
            }
            if let failure {
                result.session = .failed
                result.projectId = failure.id
                result.projectName = failure.name
                result.error = failure.error
            }
        }
        if !stopRequested, !snapshot.live.isEmpty {
            let running = Set(snapshot.live.map(\.agent))
            result.activeAgent = snapshot.activeAgent?.slug
            result.runningAgents = SessionAgent.allCases.filter(running.contains).map(\.slug)
        }
        result.agents = RelayRemoteAgents.states(snapshot, sessionReady: bridgeAccepting && !stopRequested,
                                                 stopping: stopRequested, agents: host.config().agents)
        if let error { result.error = error }
        if includingProjects {
            result.projects = host.projects().map {
                ProjectSummary(projectId: $0.id, displayName: $0.name, availability: $0.availability)
            }
        }
        return result
    }

    private func perform(_ command: SessionCommand) -> SessionState {
        // A retry after a reconnect reports the current state instead of acting twice.
        if dedup.isDuplicate(command.clientId) { return state() }
        if command.action == .start, let name = command.agent {
            guard let agent = SessionAgent(choice: name) else {
                return state(error: "Unknown agent '\(name)'. Choose Puck, Isabella, George or Sky.")
            }
            return start(projectID: command.projectId, agent: agent)
        }
        return perform(command.action, projectID: command.projectId)
    }

    /// One session action, shared by the phone's `session_command` and Relay App (RR-459).
    /// RR-523: a start without `agent` exists only for older phone builds; Relay
    /// App's `start_session` always names one.
    func perform(_ action: SessionAction, projectID: String? = nil, agent: SessionAgent? = nil) -> SessionState {
        switch action {
        case .listProjects: return state(includingProjects: true)
        case .state: return state()
        case .stop: return stop()
        case .start: return start(projectID: projectID, agent: agent)
        }
    }

    private func stop() -> SessionState {
        pendingStart = nil
        failure = nil
        let snapshot = host.snapshot()
        if !snapshot.live.isEmpty || snapshot.launching {
            host.stop()
            stopRequested = true
        }
        return state()
    }

    private func start(projectID: String?, agent: SessionAgent?) -> SessionState {
        // RR-532: no project is the built-in general-tasks project. RR-534:
        // while a session runs, a named agent with no project starts beside
        // it in the running project, as the Mac's "+" does.
        let running = agent == nil ? nil : host.snapshot().live.first?.projectID
        guard let projectID = projectID.flatMap({ $0.isEmpty ? nil : $0 }) ?? running ?? host.generalTasksProjectID() else {
            return state(error: "Choose a project to start.")
        }
        guard let project = host.projects().first(where: { $0.id == projectID }) else {
            return state(includingProjects: true, error: "That project is no longer registered on this Mac.")
        }
        guard project.availability == "available" else {
            return state(error: "\(project.name) is not available on this Mac.")
        }
        let snapshot = host.snapshot()
        if let running = snapshot.live.first {
            // Starting the running project again is an attach, as is starting an
            // agent that already runs there; switching projects is not offered.
            let here = snapshot.live.filter { $0.projectID == project.id }
            if !here.isEmpty, agent == nil || here.contains(where: { $0.agent == agent }) { return state() }
            // RR-523: a named agent starts beside the ones running in this project.
            if here.isEmpty {
                return state(error: "\(running.name) is already running on this Mac. Stop it before starting \(project.name).")
            }
        }
        if let reason = snapshot.startBlockedReason ?? (snapshot.launching ? "A session is already starting on this Mac." : nil) {
            return state(error: reason)
        }
        failure = nil
        stopRequested = false
        let before = host.message()
        guard host.start(project.path, agent) else {
            let after = host.message()
            let reason = after != before ? after : nil
            failure = (project.id, project.name, reason ?? "Relay Runner could not start \(project.name) on this Mac.")
            return state()
        }
        pendingStart = (project.id, project.name)
        return state()
    }
}

/// Listens on `/tmp/relay_session_control-<uid>.sock` while the app runs (RR-456),
/// owner-only like the Relay Actions and pairing sockets, and accepts only
/// peers with this user's uid. It is the app's command surface with two kinds
/// of client, told apart by a connection's first line:
///
/// - `relay-remote-shell`, run by a paired device's forced `command=` key,
///   opens with `identify` and then relays the phone's `session_command`s.
/// - `relay-app-mcp` (RR-459) opens with `app_command` and gets `app_result`
///   replies from `RelayAppCommands`. A connection that began with anything
///   else is refused app commands, so a phone can never reach them.
final class RelaySessionControlServer: @unchecked Sendable {
    static let defaultSocketPath = RelayRuntimePath.sessionControlSocket
    static let defaultBridgeSocketPath = RelayRuntimePath.remoteSocket

    /// Confined to `queue`; Relay App's main-actor hop only carries it back there.
    private final class Client: @unchecked Sendable {
        enum Role { case undecided, remote, app }

        let fd: Int32
        let source: DispatchSourceRead
        var buffer = Data()
        var role = Role.undecided
        /// RR-535: set by the phone's `workspace_command`; it then gets a
        /// `workspace_state` whenever the board changes.
        var workspaceSubscribed = false
        var lastWorkspace: WorkspaceState?
        /// RR-669: the same for the phone's `notes_command` `list`.
        var notesSubscribed = false
        var lastNotes: NotesState?
        /// RR-669: the note texts this phone is pulling, by the `client_id`
        /// it asked with. No other connection can pull them.
        var noteTexts: [String: NoteTextTransfer] = [:]
        /// RR-672: the recordings this phone offered, which it hears about.
        var recordings: Set<String> = []
        /// RR-563: the phone's Remote mode from its `hello` and `remote_mode`
        /// frames; nil until it sends one.
        var remoteMode: Bool?
        /// RR-588: the paired device a `relay-remote-shell --device`
        /// connection named in its `identify`; such a connection is a phone
        /// that media is offered to.
        var deviceID: String?
        var media = RelayRemoteMediaTransfer()
        /// RR-645: when it connected, so the newest phone is known.
        let order: Int
        /// Bytes the socket could not take yet, sent before anything newer.
        var output = Data()
        var flushScheduled = false

        init(fd: Int32, source: DispatchSourceRead, order: Int) {
            self.fd = fd
            self.source = source
            self.order = order
        }
    }

    private let path: String
    private let bridgePath: String
    private let tickInterval: TimeInterval
    private let control: RelaySessionControl
    private let commands: RelayAppCommands?
    private let workspace: RelayRemoteWorkspaceFeed?
    /// RR-669: the notes library.
    private let notes: RelayRemoteNotesFeed?
    /// RR-672: recordings the phone sends for the Mac to make notes of.
    private let recordings: RelayRemoteRecordings?
    private let media: RelayRemoteMedia?
    /// RR-617: the previews the phone asks for with `link_preview_request`.
    private let linkPreviews: RelayLinkPreviews?
    /// The commands and skills an agent takes, by slug, for the phone's
    /// `command_list_request`.
    private let commandCatalog: (@Sendable (String) async -> [CommandEntry])?
    /// RR-644: the agents' chat cards, shown on every phone and answered from it.
    private let promptCards: AgentPromptRemotePublisher?
    private let agentWork: AgentWorkRemotePublisher?
    /// RR-668: the rows of the agents' chats.
    private let chatRows: AgentChatRowPublisher?
    private let workspaceInterval: TimeInterval
    private let notesInterval: TimeInterval
    private let queue = DispatchQueue(label: "com.relayrunner.session-control")
    // Confined to `queue`.
    private var listenSource: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var acceptedClients = 0
    private var workspacePollInFlight = false
    private var lastWorkspacePoll = Date.distantPast
    private var notesPollInFlight = false
    private var lastNotesPoll = Date.distantPast

    /// `workspaceInterval` is the least time between two Workspace board reads
    /// (RR-535), so a burst of changes becomes one push.
    /// RR-588: `media` is the outbox of images, GIFs and videos agents send
    /// the phone; this server offers them to each phone connection.
    /// RR-617: `linkPreviews` answers the phone's `link_preview_request`.
    /// A phone connected here turned Remote mode on (in its `hello` or a
    /// `remote_mode` frame). Called on the main queue. Set before `start()`.
    var onRemoteModeOn: (() -> Void)?

    init(control: RelaySessionControl, commands: RelayAppCommands? = nil, workspace: RelayRemoteWorkspaceFeed? = nil,
         notes: RelayRemoteNotesFeed? = nil, recordings: RelayRemoteRecordings? = nil,
         media: RelayRemoteMedia? = nil, linkPreviews: RelayLinkPreviews? = nil,
         commandCatalog: (@Sendable (String) async -> [CommandEntry])? = nil,
         promptCards: AgentPromptRemotePublisher? = nil, agentWork: AgentWorkRemotePublisher? = nil,
         chatRows: AgentChatRowPublisher? = nil,
         path: String = defaultSocketPath,
         bridgePath: String = defaultBridgeSocketPath, tickInterval: TimeInterval = 1, workspaceInterval: TimeInterval = 2,
         notesInterval: TimeInterval = 5) {
        self.control = control
        self.commands = commands
        self.workspace = workspace
        self.notes = notes
        self.recordings = recordings
        self.notesInterval = notesInterval
        self.media = media
        self.linkPreviews = linkPreviews
        self.commandCatalog = commandCatalog
        self.promptCards = promptCards
        self.agentWork = agentWork
        self.chatRows = chatRows
        self.workspaceInterval = workspaceInterval
        self.path = path
        self.bridgePath = bridgePath
        self.tickInterval = tickInterval
    }

    func start() throws {
        let fd = try Self.listen(at: path)
        queue.sync {
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptClient(listenFD: fd) }
            source.setCancelHandler { close(fd) }
            source.resume()
            listenSource = source
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + tickInterval, repeating: tickInterval)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
        media?.offer = { [weak self] header in self?.offer(header) ?? 0 }
        promptCards?.broadcast = { [weak self] frame in self?.broadcast(frame) }
        agentWork?.broadcast = { [weak self] frame in self?.broadcast(frame) }
        chatRows?.broadcast = { [weak self] frame in self?.broadcast(frame) }
        recordings?.onStatus = { [weak self] status in self?.report(status) }
        recordings?.resume()
    }

    /// RR-563: true while a phone connected here has Remote mode on. A
    /// bridge started now learns that only when the phone reconnects to it.
    var phoneInRemoteMode: Bool {
        queue.sync { clients.values.contains { $0.remoteMode == true } }
    }

    /// RR-645: the phones connected here, oldest first, each with the Remote
    /// mode its own connection reported. That is nil beside a bridge, which
    /// hears the phone's `hello` and `remote_mode` instead.
    var connectedPhones: [RelayRemotePhone] {
        queue.sync {
            phones.sorted { $0.order < $1.order }
                .compactMap { client in client.deviceID.map { RelayRemotePhone(deviceID: $0, remoteMode: client.remoteMode) } }
        }
    }

    /// RR-645: asks a connected phone to turn Remote mode on or off. The phone
    /// answers with `remote_mode`, on this socket or through its bridge.
    /// False when that phone is not connected.
    @discardableResult
    func requestRemoteMode(_ enabled: Bool, deviceID: String) -> Bool {
        queue.sync {
            guard let phone = phones.filter({ $0.deviceID == deviceID }).max(by: { $0.order < $1.order }),
                  let line = try? FrameCodec.encode(.remoteModeRequest(RemoteModeRequest(enabled: enabled))) else {
                return false
            }
            write([line], to: phone)
            return true
        }
    }

    /// `hello` carries the mode (absent means on, as the bridge reads it);
    /// a `remote_mode` frame changes it.
    static func remoteMode(in object: [String: Any]?) -> Bool? {
        switch object?["type"] as? String {
        case "hello": return object?["remote_mode"] as? Bool ?? true
        case "remote_mode": return object?["enabled"] as? Bool
        default: return nil
        }
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            listenSource?.cancel()
            listenSource = nil
            clients.values.forEach { $0.source.cancel() }
            clients.removeAll()
        }
        unlink(path)
    }

    // MARK: Connections

    private func acceptClient(listenFD: Int32) {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        var uid = uid_t()
        var gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return
        }
        Self.configure(fd)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        acceptedClients += 1
        let client = Client(fd: fd, source: source, order: acceptedClients)
        source.setEventHandler { [weak self, weak client] in
            if let client { self?.read(client) }
        }
        source.setCancelHandler { close(fd) }
        clients[ObjectIdentifier(client)] = client
        source.resume()
    }

    private func drop(_ client: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        client.output.removeAll()
        client.source.cancel()
    }

    private func read(_ client: Client) {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let count = Darwin.read(client.fd, &chunk, chunk.count)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0 else { return drop(client) }
        client.buffer.append(contentsOf: chunk[0..<count])
        var lines: [Data] = []
        while let newline = client.buffer.firstIndex(of: 0x0A) {
            let line = Data(client.buffer[client.buffer.startIndex..<newline])
            client.buffer = Data(client.buffer[client.buffer.index(after: newline)...])
            if !line.isEmpty { lines.append(line) }
        }
        // RR-617: Relay App's own client may send a 64 KB snippet, which JSON
        // escaping makes longer than a phone's line; it is local and owner-only.
        let lineLimit = client.role == .remote ? RelayRemoteProtocol.maxLineBytes : Self.maxAppLineBytes
        guard client.buffer.count <= lineLimit else { return drop(client) }
        guard !lines.isEmpty else { return }
        var sessionLines: [Data] = []
        var identified = false
        for line in lines {
            let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
            let isAppCommand = object?["type"] as? String == "app_command"
            if client.role == .undecided { client.role = isAppCommand ? .app : .remote }
            if client.role == .remote, let mode = Self.remoteMode(in: object) {
                if mode, client.remoteMode != true, let onRemoteModeOn {
                    DispatchQueue.main.async { onRemoteModeOn() }
                }
                client.remoteMode = mode
            }
            if client.role == .remote, object?["type"] as? String == "identify", object?["command"] == nil,
               let device = object?["device_id"] as? String, !device.isEmpty {
                client.deviceID = device
                identified = true
            }
            if client.role == .remote, object?["type"] as? String == "media_ack" {
                receiveMediaAck(line, from: client)
            } else if client.role == .remote, object?["type"] as? String == "link_preview_request" {
                serveLinkPreview(line, to: client)
            } else if client.role == .remote, object?["type"] as? String == "command_list_request" {
                serveCommandList(line, to: client)
            } else if client.role == .remote, object?["type"] as? String == "prompt_answer" {
                takePromptAnswer(line, from: client)
            } else if isAppCommand {
                perform(object ?? [:], for: client)
            } else if client.role == .remote, object?["type"] as? String == "workspace_command",
                      case .workspaceCommand(let command)? = try? FrameCodec.decode(line) {
                if command.action == .get {
                    serveTicket(command, to: client)
                } else {
                    serveWorkspace(to: client)
                }
            } else if client.role == .remote, object?["type"] as? String == "notes_command",
                      case .notesCommand(let command)? = try? FrameCodec.decode(line) {
                serveNotes(command, to: client)
            } else if client.role == .remote, let type = object?["type"] as? String,
                      type == "recording_offer" || type == "recording_chunk" {
                takeRecording(line, from: client)
            } else {
                sessionLines.append(line)
            }
        }
        lines = sessionLines
        guard !lines.isEmpty else { return }
        let accepting = Self.bridgeAccepting(at: bridgePath)
        DispatchQueue.main.async { [self] in
            control.bridgeAccepting = accepting
            let replies = lines.flatMap { control.handle(line: $0) }.compactMap { try? FrameCodec.encode($0) }
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client else { return }
                write(replies, to: client)
                // RR-588: after the identify's answer, everything waiting for a phone.
                if identified { offerPending(to: client) }
            }
        }
    }

    // MARK: Media (RR-588)

    /// The phones connected now, each a helper that identified a device.
    private var phones: [Client] {
        clients.values.filter { $0.role == .remote && $0.deviceID != nil }
    }

    /// Offers a new item to every connected phone; returns how many.
    private func offer(_ header: Media) -> Int {
        queue.sync {
            guard let line = try? FrameCodec.encode(.media(header)) else { return 0 }
            let phones = phones
            for phone in phones { write([line], to: phone) }
            return phones.count
        }
    }

    private func offerPending(to client: Client) {
        guard client.deviceID != nil else { return }
        // RR-644: the cards waiting for an answer now.
        if let promptCards { write(promptCards.currentLines, to: client) }
        if let agentWork { write(agentWork.currentLines, to: client) }
        // RR-668: the newest rows of every agent's chat.
        if let chatRows { write(chatRows.currentLines, to: client) }
        guard let media else { return }
        let lines = media.outbox.pending().compactMap { try? FrameCodec.encode(.media($0)) }
        write(lines, to: client)
    }

    // MARK: Prompt cards (RR-644)

    /// Sends a card, or its clearing, to every phone connected now.
    private func broadcast(_ frame: Frame) {
        guard let line = try? FrameCodec.encode(frame) else { return }
        queue.async { [self] in
            for phone in phones { write([line], to: phone) }
        }
    }

    /// The phone's answer to a card goes to the chat on the main thread,
    /// which refuses one for a card that is no longer showing; the phone is
    /// told either way.
    private func takePromptAnswer(_ line: Data, from client: Client) {
        guard let promptCards, case .promptAnswer(let answer)? = try? FrameCodec.decode(line) else {
            let reply = try? FrameCodec.encode(.error(ErrorFrame(code: "invalid_field", message: "Frame rejected")))
            return write([reply].compactMap { $0 }, to: client)
        }
        DispatchQueue.main.async { [self] in
            let result = promptCards.answer(answer)
            if !result.accepted {
                NSLog("[RelayRemotePrompt] refused an answer for %@: %@", answer.agent, result.reason ?? "")
            }
            guard let reply = try? FrameCodec.encode(.promptAnswerResult(result)) else { return }
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client else { return }
                write([reply], to: client)
            }
        }
    }

    /// The phone's pull, receipt or refusal for an item. Chunks go out only
    /// as far as the transfer window allows, so the speech the helper copies
    /// from the bridge never waits behind more than a few of them.
    private func receiveMediaAck(_ line: Data, from client: Client) {
        guard case .mediaAck(let ack)? = try? FrameCodec.decode(line) else { return }
        if let row = chatRows?.transfer(ack.mediaId) { return sendChatRow(row, ack: ack, to: client) }
        if client.noteTexts[ack.mediaId] != nil { return sendNoteText(ack, to: client) }
        guard let media, let header = media.outbox.header(ack.mediaId) else { return }
        switch client.media.receive(ack, parts: header.parts) {
        case .send(let parts):
            media.pulled(header.mediaId)
            var lines: [Data] = []
            for part in parts {
                guard let bytes = media.outbox.chunk(header.mediaId, part: part),
                      let line = try? FrameCodec.encode(.mediaChunk(MediaChunk(
                          mediaId: header.mediaId, part: part, parts: header.parts, data: bytes.base64EncodedString(),
                          last: part == header.parts - 1 ? true : nil))) else { break }
                lines.append(line)
            }
            write(lines, to: client)
        case .received:
            media.outbox.remove(header.mediaId)
            for other in clients.values { other.media.forget(header.mediaId) }
            NSLog("[RelayRemoteMedia] delivered %@", header.mediaId)
            media.delivered(header.mediaId)
        case .failed(let reason):
            NSLog("[RelayRemoteMedia] the phone could not take %@: %@", header.mediaId, String(reason.prefix(80)))
        }
    }

    /// RR-668: the parts of a long chat row the phone pulls, in the window
    /// media keeps to, so speech waits behind no more of them.
    private func sendChatRow(_ row: ChatRowTransfer, ack: MediaAck, to client: Client) {
        guard case .send(let parts) = client.media.receive(ack, parts: row.parts) else { return }
        write(parts.compactMap { try? FrameCodec.encode(.chatRow(row.frame(part: $0))) }, to: client)
    }

    // MARK: Link previews (RR-617)

    /// Answers the phone's `link_preview_request` with the page's preview,
    /// fetched here so the phone never contacts the site. A link that is not
    /// previewable, or takes longer than `RelayLinkPreviews.timeout`, comes
    /// back with its URL alone.
    private func serveLinkPreview(_ line: Data, to client: Client) {
        guard case .linkPreviewRequest(let request)? = try? FrameCodec.decode(line) else {
            let reply = try? FrameCodec.encode(.error(ErrorFrame(code: "invalid_field", message: "Frame rejected")))
            return write([reply].compactMap { $0 }, to: client)
        }
        let previews = linkPreviews
        Task { [self] in
            let preview = await previews?.preview(for: request.url) ?? LinkPreview(url: request.url)
            let line = try? FrameCodec.encode(.linkPreview(preview))
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client, let line else { return }
                write([line], to: client)
            }
        }
    }

    /// Answers the phone's `command_list_request` with the agent's commands
    /// and skills, as many as fit one line; none when the Mac cannot list them.
    private func serveCommandList(_ line: Data, to client: Client) {
        guard case .commandListRequest(let request)? = try? FrameCodec.decode(line) else {
            let reply = try? FrameCodec.encode(.error(ErrorFrame(code: "invalid_field", message: "Frame rejected")))
            return write([reply].compactMap { $0 }, to: client)
        }
        let catalog = commandCatalog
        Task { [self] in
            let commands = await catalog?(request.agent) ?? []
            let line = try? FrameCodec.encode(.commandList(.fitting(agent: request.agent, commands)))
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client, let line else { return }
                write([line], to: client)
            }
        }
    }

    /// Runs one Relay App command on the main actor and answers with `app_result`.
    private func perform(_ object: [String: Any], for client: Client) {
        let id = object["id"] as? String ?? ""
        guard client.role == .app, let commands else {
            let reason = commands == nil ? "Relay App commands are not available." : "App commands are not accepted on this connection."
            return write([RelayAppCommands.encode(id: id, .failure(.init(reason)))], to: client)
        }
        Task { @MainActor [self] in
            let reply = RelayAppCommands.encode(id: id, await commands.handle(object))
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client else { return }
                write([reply], to: client)
            }
        }
    }

    /// RR-535: answers a `workspace_command` with the board as it is now, and
    /// subscribes the connection to its changes. A malformed command never
    /// reaches here; it is answered by `RelaySessionControl.handle` instead.
    private func serveWorkspace(to client: Client) {
        client.workspaceSubscribed = true
        Task { [self] in
            let started = Date()
            let state = await workspace?.load() ?? RelayRemoteWorkspaceFeed.unavailable
            // RR-603: how long the phone's ask took to read, to tell a slow board from a slow link.
            NSLog("[RelayRemoteWorkspace] answered in %ld ms%@", Int(Date().timeIntervalSince(started) * 1000),
                  state.error == nil ? (state.stale == true ? " (stale)" : "") : " (error)")
            let line = try? FrameCodec.encode(.workspaceState(state))
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client, let line else { return }
                client.lastWorkspace = state
                write([line], to: client)
            }
        }
    }

    /// RR-551: answers a `workspace_command` `get` with that one ticket's text.
    /// It does not subscribe the connection: a ticket body is never pushed.
    private func serveTicket(_ command: WorkspaceCommand, to client: Client) {
        guard let projectID = command.projectId, let ticketID = command.ticketId else {
            let reply = WorkspaceTicketDetail(projectId: command.projectId ?? "", ticketId: command.ticketId ?? "",
                                              error: RelayRemoteWorkspaceFeed.unidentifiedTicket)
            return write([try? FrameCodec.encode(.workspaceTicket(reply))].compactMap { $0 }, to: client)
        }
        Task { [self] in
            let reply = await workspace?.ticket(projectID: projectID, ticketID: ticketID)
                ?? WorkspaceTicketDetail(projectId: projectID, ticketId: ticketID,
                                         error: RelayRemoteWorkspaceFeed.unavailable.error)
            let line = try? FrameCodec.encode(.workspaceTicket(reply))
            queue.async { [self] in
                guard clients[ObjectIdentifier(client)] === client, let line else { return }
                write([line], to: client)
            }
        }
    }

    /// While a phone is subscribed, reads the board at most every
    /// `workspaceInterval` and pushes a `workspace_state` to each subscriber
    /// whose last one differs.
    private func pollWorkspace() {
        guard let workspace, !workspacePollInFlight,
              clients.values.contains(where: { $0.workspaceSubscribed }),
              Date().timeIntervalSince(lastWorkspacePoll) >= workspaceInterval else { return }
        workspacePollInFlight = true
        lastWorkspacePoll = Date()
        Task { [self] in
            let state = await workspace.load()
            let line = try? FrameCodec.encode(.workspaceState(state))
            queue.async { [self] in
                workspacePollInFlight = false
                guard let line else { return }
                for client in Array(clients.values) where client.workspaceSubscribed && client.lastWorkspace != state {
                    client.lastWorkspace = state
                    write([line], to: client)
                }
            }
        }
    }

    // MARK: Notes (RR-669)

    /// Answers a `notes_command`, each in its own task, so a question that
    /// takes two minutes holds up nothing else. `list` also subscribes the
    /// connection to the library's changes.
    private func serveNotes(_ command: NotesCommand, to client: Client) {
        let id = command.noteId ?? ""
        guard let notes else {
            let error = RelayRemoteNotesFeed.unavailable
            let reply: Frame
            switch command.action {
            case .list: reply = .notesState(NotesState(notes: [], error: error))
            case .get: reply = .noteDetail(NoteDetail(clientId: command.clientId, noteId: id, error: error))
            case .text: reply = .noteText(NoteText(clientId: command.clientId, noteId: id,
                                                   format: command.format ?? .markdown, error: error))
            case .delete: reply = .noteDeleted(NoteDeleted(clientId: command.clientId, noteId: id, deleted: false, error: error))
            case .ask: reply = .noteAnswer(NoteAnswer(clientId: command.clientId, noteId: id, error: error))
            }
            return write([try? FrameCodec.encode(reply)].compactMap { $0 }, to: client)
        }
        if command.action == .list { client.notesSubscribed = true }
        Task { [self] in
            var reply: Frame?
            switch command.action {
            case .list:
                let state = await notes.list()
                return queue.async { [self] in sendNotes(state, to: client) }
            case .get: reply = .noteDetail(await notes.detail(command))
            case .text:
                switch await notes.text(command) {
                case .failed(let failed): reply = .noteText(failed)
                case .transfer(let transfer):
                    return queue.async { [self] in
                        client.noteTexts[command.clientId] = transfer
                        client.media.forget(command.clientId)
                        sendNoteText(MediaAck(mediaId: command.clientId, received: false, nextPart: 0), to: client)
                    }
                }
            case .delete: reply = .noteDeleted(await notes.delete(command))
            case .ask: reply = .noteAnswer(await notes.ask(command))
            }
            let line = reply.flatMap { try? FrameCodec.encode($0) }
            queue.async { [self] in
                write([line].compactMap { $0 }, to: client)
                if case .noteDeleted(let result)? = reply, result.deleted {
                    // The shorter list follows on the next tick.
                    lastNotesPoll = .distantPast
                }
            }
        }
    }

    private func sendNotes(_ state: NotesState, to client: Client) {
        guard let line = try? FrameCodec.encode(.notesState(state)) else { return }
        client.lastNotes = state
        write([line], to: client)
    }

    /// The parts of a note's text the phone's `media_ack` opens the window
    /// for, as media goes, so speech never waits behind a long transcript.
    private func sendNoteText(_ ack: MediaAck, to client: Client) {
        guard let transfer = client.noteTexts[ack.mediaId] else { return }
        guard case .send(let parts) = client.media.receive(ack, parts: transfer.parts) else {
            client.noteTexts[ack.mediaId] = nil
            return
        }
        write(parts.compactMap { try? FrameCodec.encode(.noteText(transfer.frame(part: $0))) }, to: client)
    }

    /// While a phone is subscribed, reads the library every `notesInterval`
    /// and sends it to each subscriber whose last list differs.
    private func pollNotes() {
        guard let notes, !notesPollInFlight, clients.values.contains(where: { $0.notesSubscribed }),
              Date().timeIntervalSince(lastNotesPoll) >= notesInterval else { return }
        notesPollInFlight = true
        lastNotesPoll = Date()
        Task { [self] in
            let state = await notes.list()
            queue.async { [self] in
                notesPollInFlight = false
                // A list still being answered goes out from `serveNotes`.
                for client in Array(clients.values) where client.lastNotes != nil && client.lastNotes != state {
                    sendNotes(state, to: client)
                }
            }
        }
    }

    // MARK: Recordings from the phone (RR-672)

    /// Hands an offer or a part to `recordings`, which writes it on a queue of
    /// its own, so nothing else on this socket waits for the disk.
    private func takeRecording(_ line: Data, from client: Client) {
        switch try? FrameCodec.decode(line) {
        case .recordingOffer(let offer):
            guard let recordings else {
                let refusal = RecordingStatus(recordingId: offer.recordingId, state: .refused,
                                              error: RelayRemoteRecordings.unavailable)
                return write([try? FrameCodec.encode(.recordingStatus(refusal))].compactMap { $0 }, to: client)
            }
            client.recordings.insert(RelayRemoteRecordings.key(offer.recordingId))
            recordings.receive(offer)
        case .recordingChunk(let chunk):
            guard client.recordings.contains(RelayRemoteRecordings.key(chunk.recordingId)) else { return }
            recordings?.receive(chunk)
        default:
            let reply = try? FrameCodec.encode(.error(ErrorFrame(code: "invalid_field", message: "Frame rejected")))
            write([reply].compactMap { $0 }, to: client)
        }
    }

    private func report(_ status: RecordingStatus) {
        guard let line = try? FrameCodec.encode(.recordingStatus(status)) else { return }
        queue.async { [self] in
            for client in Array(clients.values) where client.recordings.contains(status.recordingId) {
                write([line], to: client)
            }
            // The list with the new note follows on the next tick.
            if status.state == .saved { lastNotesPoll = .distantPast }
        }
    }

    private func tick() {
        pollWorkspace()
        pollNotes()
        guard clients.values.contains(where: { $0.role != .app }) else { return }
        let accepting = Self.bridgeAccepting(at: bridgePath)
        DispatchQueue.main.async { [self] in
            control.bridgeAccepting = accepting
            let lines = [control.pushIfChanged().map(Frame.sessionState),
                         control.settingsPushIfChanged().map(Frame.settingsState)]
                .compactMap { $0.flatMap { try? FrameCodec.encode($0) } }
            guard !lines.isEmpty else { return }
            queue.async { [self] in
                for client in Array(clients.values) where client.role != .app { write(lines, to: client) }
            }
        }
    }

    /// RR-534: push a changed `session_state` now instead of on the next
    /// tick, so a phone sees an agent become ready before the bridge delivers
    /// a message held for it. Main thread, like the control it reads.
    func pushChangedState() {
        guard let line = control.pushIfChanged().flatMap({ try? FrameCodec.encode(.sessionState($0)) }) else { return }
        queue.async { [self] in
            for client in Array(clients.values) where client.role != .app { write([line], to: client) }
        }
    }

    /// RR-588: the most a client may leave unread before it is dropped. A
    /// media transfer keeps at most `RelayRemoteProtocol.mediaWindow` chunks
    /// here, so only a helper that stopped reading reaches it.
    static let maxPendingBytes = 1024 * 1024
    /// RR-617: the longest line Relay App's client may send (a 64 KB snippet, escaped).
    static let maxAppLineBytes = 1024 * 1024

    /// Lines go out in order; what the socket cannot take now waits and is
    /// retried shortly. A client that errors, or leaves too much unread, is
    /// gone; the helper reconnects.
    private func write(_ lines: [Data], to client: Client) {
        guard !lines.isEmpty, clients[ObjectIdentifier(client)] === client else { return }
        for line in lines { client.output.append(line) }
        flush(client)
    }

    private func flush(_ client: Client) {
        guard clients[ObjectIdentifier(client)] === client else { return }
        while !client.output.isEmpty {
            let written = client.output.withUnsafeBytes { Darwin.write(client.fd, $0.baseAddress!, $0.count) }
            if written > 0 {
                client.output.removeFirst(written)
            } else if written < 0, errno == EINTR {
                continue
            } else if written < 0, errno == EAGAIN, client.output.count <= Self.maxPendingBytes {
                guard !client.flushScheduled else { return }
                client.flushScheduled = true
                queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self, weak client] in
                    guard let self, let client else { return }
                    client.flushScheduled = false
                    self.flush(client)
                }
                return
            } else {
                return drop(client)
            }
        }
    }

    // MARK: Sockets

    private static func configure(_ fd: Int32) {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    private static func listen(at path: String) throws -> Int32 {
        unlink(path)
        guard var addr = address(path) else { throw POSIXError(.ENAMETOOLONG) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, S_IRUSR | S_IWUSR) == 0, Darwin.listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            unlink(path)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    /// True when the voice bridge's Relay Remote socket answers the helper's
    /// `status` identify with `running`: its loop is consuming commands, so a
    /// phone that reconnects now attaches and can send a request at once.
    static func bridgeAccepting(at path: String) -> Bool {
        guard var addr = address(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        configure(fd)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0,
              writeAll(fd, Data(#"{"command":"status","device_id":"relay-runner-app","type":"identify"}"#.utf8 + [0x0A]))
        else { return false }
        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while !reply.contains(0x0A), reply.count < 4096 {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            reply.append(contentsOf: chunk[0..<count])
        }
        guard let newline = reply.firstIndex(of: 0x0A),
              case .status(let status)? = try? FrameCodec.decode(reply[..<newline]) else { return false }
        return status.text == "running"
    }
}
