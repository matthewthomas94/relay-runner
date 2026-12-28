import Foundation
import RelayAgentOrb
import RelayRemoteKit
import RelayRemoteProtocol

/// The Agents tab's per-agent state (RR-540): which agent is selected, each
/// agent's chat, the Mac's per-agent state, and which agents have a reply the
/// user has not seen. Replies are filed under the agent they are for whichever
/// tab is selected.
@MainActor
@Observable
final class AgentsModel {
    static let slugs = RelayRemoteProtocol.agents
    static let selectionKey = "selectedAgent"

    /// The Mac's link as the Agents tab shows it.
    enum Reachability: Equatable {
        case reachable
        /// SSH did not get through: the "Mac unreachable" banner.
        case unreachable
        /// The Mac answered but Relay Runner is not running there.
        case appNotRunning
    }

    private(set) var selected: String
    private(set) var chats: [String: [ChatMessage]] = [:]
    /// Agents with a reply that arrived while another tab was selected.
    private(set) var marked: Set<String> = []
    /// What the Mac last reported for each agent while it was reachable.
    private(set) var activities: [String: AgentActivity] = [:]
    /// Each running agent's "Currently working on", as its Mac agent card shows it.
    private(set) var workingOn: [String: String] = [:]
    /// Each agent's work style as the Mac reports it (`auto`, `direct` or
    /// `orchestrated`); none from a Mac that does not send it.
    private(set) var workStyles: [String: String] = [:]
    /// A work style the phone just chose, shown until the Mac reports it, so
    /// the switch answers at once; dropped after a few seconds if it never does.
    private(set) var requestedWorkStyles: [String: (style: String, at: Date)] = [:]
    /// Agents the phone asked to start, until the Mac reports them running.
    private(set) var starting: Set<String> = []
    private(set) var reachability = Reachability.reachable
    /// RR-555: unreachable because no address answered, so Tailscale may help.
    private(set) var noRoute = false
    /// The Mac's active agent, which owns a reply that names no agent.
    private(set) var activeAgent: String?
    /// RR-557: spoken messages waiting for the connection or their agent.
    private(set) var outbox = SpokenOutbox()
    /// RR-649: each agent's orb cue, as the Mac's chat maps its events.
    private(set) var orbCues = RemoteOrbCues()
    /// Each agent's work as the Mac's chat shows it (`agent_work`): the
    /// working row, its to-do list, context and the 5-hour limit.
    private(set) var work: [String: AgentWork] = [:]

    /// The session messages and starts go through; nil before pairing.
    @ObservationIgnored weak var session: RemoteSession? {
        didSet { session?.holdsChatRow = { [weak self] in self?.holds($0) ?? false } }
    }
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored private let store: ChatStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Which agent each reply's seq was filed under, for playback.
    @ObservationIgnored private var seqOwners: [Int: String] = [:]
    /// Agents whose newest reply the user asked to hear again. The Mac sends
    /// a replay as a new `speech` frame; it plays but is not a new message.
    @ObservationIgnored private var replaying: Set<String> = []
    /// RR-557: waiting spoken messages that already started their agent. A
    /// stopped agent is started once per message, never again after the Mac
    /// refuses; the message stays pending until the agent runs.
    @ObservationIgnored private var startRequested: Set<UUID> = []
    /// RR-668: rows of the Mac's chats not filed yet.
    @ObservationIgnored private var queuedRows: [ChatRowFrame] = []

    init(store: ChatStore = .standard, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        let saved = defaults.string(forKey: Self.selectionKey)
        selected = saved.flatMap { Self.slugs.contains($0) ? $0 : nil } ?? Self.slugs[0]
        RelayPerf.measure("ChatsLoad") {
            for slug in Self.slugs { chats[slug] = store.load(slug) }
        }
    }

    static func name(_ slug: String) -> String {
        slug.prefix(1).uppercased() + slug.dropFirst()
    }

    func chat(_ slug: String) -> [ChatMessage] { chats[slug] ?? [] }

    /// RR-557: the chat with the spoken messages still waiting to be sent after it.
    func feed(_ slug: String) -> [ChatMessage] {
        chat(slug) + outbox.pending(for: slug).map {
            ChatMessage(id: $0.id, role: .user, text: $0.text, date: $0.date, pending: true)
        }
    }

    /// Switches the whole chat to `slug` and remembers it across launches.
    /// Also how a notification opens an agent's chat (RR-545).
    func select(_ slug: String) {
        guard Self.slugs.contains(slug) else { return }
        selected = slug
        marked.remove(slug)
        defaults.set(slug, forKey: Self.selectionKey)
    }

    // MARK: - Replies

    /// Files every inbound `speech` and `status` frame under its agent and
    /// follows the Mac's active agent.
    func receive(_ frame: Frame) {
        if case .chatRow(let row) = frame { return queue(row) }
        // Frames are filed in the order they came.
        fileQueuedRows()
        switch frame {
        case .speech(let speech):
            let agent = owner(of: speech.agent)
            if replaying.contains(agent),
               chats[agent]?.suffix(10).contains(where: { $0.role == .agent && $0.says(speech.text) }) == true {
                replaying.remove(agent)
                seqOwners[speech.seq] = agent
                return
            }
            if join(speech, to: agent) { return }
            file(reply(speech), to: owner(of: speech.agent))
        case .accepted(let accepted):
            guard let id = UUID(uuidString: accepted.clientId),
                  let agent = Self.slugs.first(where: { chats[$0]?.contains { $0.id == id } == true }) else { return }
            change(agent) { ChatCopy.accepted(id, seq: accepted.relayCommandSeq, in: &$0) }
        case .status(let status):
            file(ChatMessage(role: .status, text: status.text, date: now(), seq: status.seq), to: owner(of: status.agent))
        case .media(let header):
            // RR-588: shown in order with the agent's replies; the Mac offers
            // an item again on every connection until the phone has it.
            let agent = owner(of: header.agent)
            if let index = chats[agent]?.lastIndex(where: { $0.media?.id == header.mediaId }) {
                // RR-668: its row in the Mac's chat came first.
                guard chats[agent]?[index].media?.offered == nil else { return }
                change(agent) { $0[index].media = ChatMedia(header) }
                if agent != selected { marked.insert(agent) }
                return
            }
            file(ChatMessage(role: .media, text: header.caption ?? "", date: now(), media: ChatMedia(header)), to: agent)
        case .sessionState(let state):
            activeAgent = state.session == .ready || state.session == .starting ? state.activeAgent : nil
        case .agentWork(let work):
            let agent = owner(of: work.agent)
            if self.work[agent] != work { self.work[agent] = work }
            fileWork(work, to: agent)
        default:
            break
        }
    }

    // MARK: The Mac's rows (RR-668)

    /// A phone that connects gets a chat's rows at once: they are filed
    /// together, so the chat is laid out and saved once.
    private func queue(_ frame: ChatRowFrame) {
        guard Self.slugs.contains(frame.agent) else { return }
        queuedRows.append(frame)
        guard queuedRows.count == 1 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            self?.fileQueuedRows()
        }
    }

    /// Files the rows in the agents' chats. They are shown and nothing more:
    /// no notification, no sound, and the agent is not marked unread.
    func fileQueuedRows() {
        guard !queuedRows.isEmpty else { return }
        let rows = Dictionary(grouping: queuedRows, by: \.agent)
        queuedRows = []
        for (agent, frames) in rows {
            change(agent) { chat in
                for frame in frames { ChatCopy.file(frame, in: &chat) }
            }
        }
    }

    /// Whether the chat has the content of the long row `frame` offers.
    private func holds(_ frame: ChatRowFrame) -> Bool {
        guard let version = frame.transferId else { return false }
        return queuedRows.contains { $0.transferId == version }
            || chats[frame.agent]?.contains { $0.macRowId == frame.rowId && $0.macVersion == version } == true
    }

    private func change(_ agent: String, _ edit: (inout [ChatMessage]) -> Void) {
        let before = chats[agent] ?? []
        var chat = before
        edit(&chat)
        chat = ChatStore.capped(chat)
        guard chat != before else { return }
        chats[agent] = chat
        store.save(chat, for: agent)
    }

    /// A spoken text in a chat that copies the Mac's: it belongs to a row the
    /// chat has, or is one the Mac's chat shows another way. False when it is
    /// filed as in a chat of the phone's own.
    private func join(_ speech: Speech, to agent: String) -> Bool {
        let chat = chats[agent] ?? []
        guard chat.contains(where: { $0.rowKind != nil }) else { return false }
        if let index = ChatCopy.row(heard: speech, in: chat) {
            // An acknowledgement gives way to the reply, as it does below.
            if chat[index].isAcknowledgement == true, reply(speech).isAcknowledgement != true { return false }
            let isNew = chat[index].seq != speech.seq
            seqOwners[speech.seq] = agent
            // An acknowledgement that comes after its reply was heard changes nothing.
            if reply(speech).isAcknowledgement == true, chat[index].seq != nil { return true }
            change(agent) {
                $0[index].seq = speech.seq
                $0[index].spoken = speech.text
            }
            if isNew, agent != selected, reply(speech).isAcknowledgement != true { marked.insert(agent) }
            return true
        }
        switch speech.kind {
        case .handoff, .final, .fallback:
            return false
        case .clarification:
            // A row of its own on the Mac, never the reply in progress.
            var question = reply(speech)
            question.rowKind = .question
            question.commandSeq = nil
            file(question, to: agent)
            return true
        case .progress, .control:
            // The Mac's chat shows the progress itself as a quiet row.
            seqOwners[speech.seq] = agent
            if agent != selected { marked.insert(agent) }
            return true
        }
    }

    /// The Mac chat's rows of tool calls and its compaction rows, in the
    /// phone's chat: a row the chat has is brought up to date; a new one
    /// joins at the bottom only while the agent works (or compacts), so a
    /// connection that brings an old turn's row never adds it under newer
    /// messages.
    func fileWork(_ work: AgentWork, to agent: String) {
        var chat = chats[agent] ?? []
        var changed = false
        if let rowId = work.rowId, !work.steps.isEmpty {
            if let index = chat.lastIndex(where: { $0.macRowId == rowId }) {
                // RR-668: a row the Mac sent itself is kept up by it.
                if chat[index].rowKind == nil, chat[index].tools != work.steps {
                    chat[index].tools = work.steps
                    changed = true
                }
            } else if work.working {
                // The row before it never heard its last calls end.
                if let index = chat.lastIndex(where: { $0.tools != nil && $0.rowKind == nil }) {
                    changed = Self.finish(&chat[index]) || changed
                }
                chat.append(ChatMessage(role: .status, text: "", date: now(), tools: work.steps, macRowId: rowId))
                changed = true
            }
        }
        // The turn ended: no call of its is running any more.
        if !work.working, let index = chat.lastIndex(where: { $0.tools != nil && $0.rowKind == nil }) {
            changed = Self.finish(&chat[index]) || changed
        }
        if let id = work.compactionId, let text = work.compaction {
            if let index = chat.lastIndex(where: { $0.macRowId == id }) {
                if chat[index].rowKind == nil, chat[index].text != text {
                    chat[index].text = text
                    changed = true
                }
            } else if work.working || text.hasSuffix("…") {
                chat.append(ChatMessage(role: .status, text: text, date: now(), macRowId: id))
                changed = true
            }
        }
        guard changed else { return }
        chat = ChatStore.capped(chat)
        chats[agent] = chat
        store.save(chat, for: agent)
    }

    /// Marks a row's running calls done; true when one was.
    private static func finish(_ message: inout ChatMessage) -> Bool {
        guard let tools = message.tools, tools.contains(where: { $0.state == .running }) else { return false }
        message.tools = tools.map {
            var step = $0
            if step.state == .running { step.state = .done }
            return step
        }
        return true
    }

    /// The agent a frame is filed under: the one it names; one that names
    /// none (a Mac before RR-534) belongs to the Mac's active agent, or to the
    /// selected agent when the Mac reports none.
    func owner(of tag: String?) -> String {
        if let tag, Self.slugs.contains(tag) { return tag }
        if let activeAgent, Self.slugs.contains(activeAgent) { return activeAgent }
        return selected
    }

    /// Replay was pressed for `agent`: its replayed reply plays without
    /// being filed again.
    func replayRequested(for agent: String) {
        replaying.insert(agent)
    }

    /// The agent whose chat holds the reply `seq`.
    func agent(ofSeq seq: Int?) -> String? {
        seq.flatMap { seqOwners[$0] }
    }

    /// RR-638: the messenger's acknowledgement, and an answer of its own
    /// that no final has followed, are the reply in progress. The turn's
    /// final takes the place of either in the same message.
    private func reply(_ speech: Speech) -> ChatMessage {
        var message = ChatMessage(role: .agent, text: speech.text, date: now(), seq: speech.seq,
                                  commandSeq: speech.relayCommandSeq)
        if speech.relayCommandSeq != nil, speech.source == .messenger,
           speech.kind == .handoff || speech.kind == .final || speech.kind == .fallback {
            message.isAcknowledgement = true
        }
        return message
    }

    /// RR-638: a voice turn is one reply. The final replaces the
    /// acknowledgement in its message and keeps it above as a muted line.
    /// True when `message` joined one already shown.
    private func merge(_ message: ChatMessage, into chat: inout [ChatMessage]) -> Bool {
        guard message.role == .agent, message.media == nil, let command = message.commandSeq,
              let index = chat.indices.suffix(20).last(where: {
                  chat[$0].role == .agent && chat[$0].commandSeq == command && chat[$0].rowKind != .question
              })
        else { return false }
        // A replayed acknowledgement is not a second message; one that comes
        // after the reply joins it above the reply.
        if message.isAcknowledgement == true {
            if chat[index].isAcknowledgement != true, chat[index].acknowledgement == nil,
               chat[index].text != message.text {
                chat[index].acknowledgement = message.text
            }
            return true
        }
        guard chat[index].isAcknowledgement == true else { return false }
        chat[index].acknowledgement = chat[index].text
        chat[index].text = message.text
        chat[index].spoken = nil
        chat[index].isAcknowledgement = nil
        chat[index].seq = message.seq
        return true
    }

    private func file(_ message: ChatMessage, to agent: String) {
        var chat = chats[agent] ?? []
        // A reconnect after a relaunch can replay a reply already filed.
        if let seq = message.seq,
           chat.suffix(20).contains(where: { $0.seq == seq && $0.role == message.role && $0.says(message.text) }) {
            seqOwners[seq] = agent
            return
        }
        if merge(message, into: &chat) {
            chats[agent] = chat
            store.save(chat, for: agent)
            if let seq = message.seq { seqOwners[seq] = agent }
            if agent != selected, message.isAcknowledgement != true { marked.insert(agent) }
            return
        }
        RelayPerf.untilFrame("ChatAppend")
        chat.append(message)
        chat = ChatStore.capped(chat)
        chats[agent] = chat
        store.save(chat, for: agent)
        if let seq = message.seq { seqOwners[seq] = agent }
        if message.role == .agent || message.role == .media, agent != selected { marked.insert(agent) }
    }

    // MARK: - Sending

    /// Sends `text` and any uploaded `files` to `agent` (the selected one by
    /// default) and files it in that agent's chat. A message to a stopped
    /// agent starts it first.
    @discardableResult
    func send(_ text: String, files: [SentFile] = [], to agent: String? = nil) -> Bool {
        let agent = agent ?? selected
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // An agent starting up takes nothing until it is ready (user, 2026-11-28).
        guard !trimmed.isEmpty || !files.isEmpty, !isStarting(agent), let session else { return false }
        if isStopped(agent) { start(agent) }
        let id = UUID()
        guard session.send(text: Self.messageText(trimmed, files: files), agent: agent,
                           clientID: id.uuidString.lowercased()) else { return false }
        file(ChatMessage(id: id, role: .user, text: trimmed, date: now(), files: files.isEmpty ? nil : files.map(\.name)),
             to: agent)
        return true
    }

    /// RR-557: a spoken request for `agent`. It is sent at once when the
    /// connection is up and the agent can take it; otherwise it waits, shown
    /// as pending, and goes as soon as both are true. A stopped agent is started.
    func sendSpoken(_ text: String, to agent: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Self.slugs.contains(agent) else { return }
        outbox.add(SpokenOutbox.Item(id: UUID(), agent: agent, text: trimmed, date: now()))
        deliverPending()
    }

    /// The channel is up and the Mac reports `agent` running and not starting.
    func canReceive(_ agent: String) -> Bool {
        guard let session, session.state == .connected || session.state == .connectedToApp,
              let activity = activities[agent] else { return false }
        return activity != .off && activity != .starting && !starting.contains(agent)
    }

    /// Sends the waiting spoken messages that can go now, and starts a
    /// stopped agent once for the messages waiting for it.
    func deliverPending() {
        guard !outbox.items.isEmpty else { return }
        for agent in outbox.agents where isStopped(agent) {
            let waiting = outbox.pending(for: agent).map(\.id)
            guard waiting.contains(where: { !startRequested.contains($0) }), start(agent) else { continue }
            startRequested.formUnion(waiting)
        }
        outbox.deliver(canReceive: canReceive) { item in
            guard let session, session.send(text: item.text, agent: item.agent,
                                                      clientID: item.id.uuidString.lowercased()) else { return false }
            file(ChatMessage(id: item.id, role: .user, text: item.text, date: item.date), to: item.agent)
            return true
        }
        startRequested.formIntersection(outbox.items.map(\.id))
    }

    /// What the agent reads: the message, then where the Mac saved each file
    /// (user, 2026-11-28). The chat shows only the message and the names.
    static func messageText(_ text: String, files: [SentFile]) -> String {
        guard !files.isEmpty else { return text }
        let intro = files.count == 1
            ? "I sent a file from my phone. It is saved on this Mac at:"
            : "I sent files from my phone. They are saved on this Mac at:"
        let list = files.map { "- \($0.path)" }.joined(separator: "\n")
        return text.isEmpty ? "\(intro)\n\(list)" : "\(text)\n\n\(intro)\n\(list)"
    }

    /// Uploads a picked file to the Mac and returns where it was saved.
    func upload(_ data: Data, name: String, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        guard let session else { throw UploadFailure.offline }
        return try await session.upload(data, name: name, progress: progress)
    }

    static let workStyleWait: TimeInterval = 5

    /// The work style the header shows for `slug`: the one just chosen, else the Mac's.
    func workStyle(_ slug: String) -> String? {
        if let request = requestedWorkStyles[slug], now().timeIntervalSince(request.at) < Self.workStyleWait {
            return request.style
        }
        return workStyles[slug]
    }

    /// Changes `agent`'s work style on the Mac; it applies from its next request.
    func setWorkStyle(_ style: String, for agent: String) {
        guard workStyle(agent) != style, let session, session.updateWorkStyle(style, agent: agent) else { return }
        requestedWorkStyles[agent] = (style, now())
    }

    /// Starts `agent` on the Mac with no project (its general-tasks project).
    @discardableResult
    func start(_ agent: String) -> Bool {
        guard let session, session.send(sessionCommand: .start, agent: agent) else { return false }
        starting.insert(agent)
        return true
    }

    // MARK: - The Mac's state

    /// Takes the Mac's latest state. While it is unreachable the last known
    /// agent states stay, under the banner.
    func update(_ status: MacSessionStatus) {
        switch status.phase {
        case .unreachable:
            reachability = .unreachable
            noRoute = status.noRoute
            return
        case .appNotRunning:
            reachability = .appNotRunning
            noRoute = false
            return
        case .connecting:
            return
        case .noSession, .starting, .ready, .failed:
            reachability = .reachable
            noRoute = false
        }
        var next: [String: AgentActivity] = [:]
        for slug in Self.slugs { next[slug] = Self.activity(of: slug, in: status) }
        activities = next
        var cues = orbCues
        for slug in Self.slugs { cues.update(slug, orb: status.agent(slug)?.orb, activity: next[slug] ?? .off) }
        if cues != orbCues { orbCues = cues }
        workingOn = Dictionary(uniqueKeysWithValues: Self.slugs.compactMap { slug in
            status.agent(slug)?.workingOn.map { (slug, $0) }
        })
        workStyles = Dictionary(uniqueKeysWithValues: Self.slugs.compactMap { slug in
            status.agent(slug)?.workStyle.map { (slug, $0) }
        })
        requestedWorkStyles = requestedWorkStyles.filter { slug, request in
            workStyles[slug] != request.style && now().timeIntervalSince(request.at) < Self.workStyleWait
        }
        // A start the phone asked for ends once the Mac reports the agent, or refuses.
        let refused = status.phase == .failed || status.error != nil
        starting = starting.filter { !refused && next[$0] == .off }
        deliverPending()
    }

    /// One agent's state from the Mac's report: its own `agents` entry when the
    /// Mac sends one (RR-532), otherwise the running agents (RR-523).
    static func activity(of slug: String, in status: MacSessionStatus) -> AgentActivity {
        if let agent = status.agent(slug) {
            if !agent.running { return agent.state == .starting ? .starting : .off }
            return agent.state == .off ? .ready : agent.state
        }
        switch status.phase {
        case .ready, .starting:
            let running: [String]? = status.runningAgents.isEmpty ? status.activeAgent.map { [$0] } : status.runningAgents
            guard let running else {
                // A Mac that names no agents: every one is reachable through it.
                return status.phase == .ready ? .ready : .starting
            }
            guard running.contains(slug) else { return .off }
            return status.phase == .starting && slug == status.activeAgent ? .starting : .ready
        default:
            return .off
        }
    }

    /// The phone asked to start `slug`, or the Mac reports it starting: not
    /// ready for a message yet.
    func isStarting(_ slug: String) -> Bool {
        starting.contains(slug) || activities[slug] == .starting
    }

    /// The Mac reports `slug` stopped and the phone has not asked to start it.
    func isStopped(_ slug: String) -> Bool {
        activities[slug] == .off && !starting.contains(slug)
    }

    /// RR-649: the agent's orb cue with the phone's own voice on top.
    func orbCue(for slug: String, talking: String?, playing: String?) -> AgentOrbCue {
        RemoteOrbCues.shown(orbCues.cue(slug), talking: slug == talking, playing: slug == playing)
    }

    /// RR-649: where an agent's orb starts in its cycle, as on its Mac card
    /// (`agent.order * 2.3`), so each agent looks its own way.
    static func orbPhase(_ slug: String) -> Double {
        Double((slugs.firstIndex(of: slug) ?? 0) + 1) * 2.3
    }

    /// The tab glyph. The phone's own talking and playback win over the Mac's
    /// report; a start shows as the spinning glyph, as the desktop's starting
    /// notch does, and the grey dot splits into four when it begins.
    /// `waiting` holds the agents with a reply waiting for Play in Queue mode.
    /// Like the desktop notch (`NotchSessionStatus.resolve` maps
    /// `.messageWaiting` to `.playing`), a waiting reply shows the purple
    /// playing glyph so it reads at a glance.
    func glyph(for slug: String, talking: String?, playing: String?,
               waiting: Set<String> = []) -> StatusGlyphState {
        if slug == talking { return .listening }
        if slug == playing || waiting.contains(slug) { return .playing }
        if starting.contains(slug) { return .working }
        return Self.glyph(activities[slug] ?? .off)
    }

    static func glyph(_ activity: AgentActivity) -> StatusGlyphState {
        switch activity {
        case .off: return .off
        case .starting, .working: return .working
        case .ready: return .ready
        case .listening: return .listening
        case .playing: return .playing
        }
    }

    #if DEBUG
    /// Sample screens: set every field the screen reads.
    func setSample(activities: [String: AgentActivity], marked: Set<String>, reachability: Reachability,
                   chats: [String: [ChatMessage]], work: [String: AgentWork] = [:]) {
        self.work = work
        self.activities = activities
        for (slug, activity) in activities { orbCues.update(slug, orb: nil, activity: activity) }
        self.marked = marked
        self.reachability = reachability
        noRoute = reachability == .unreachable
        workStyles = ["puck": "direct", "isabella": "auto", "george": "auto", "sky": "orchestrated"]
        for (slug, chat) in chats {
            self.chats[slug] = chat
            for message in chat { if let seq = message.seq { seqOwners[seq] = slug } }
        }
    }
    #endif
}

/// A file uploaded to the Mac for a message: its name and where it was saved.
struct SentFile: Equatable {
    let name: String
    let path: String
}
