import Foundation
import Observation
import RelayAgentOrb
import RelayRemoteProtocol

/// RR-556: one agent's chat rows and the rules that file an event into them.
/// Pure, so the mapping from session events to rows is tested without a
/// session.
struct AgentChatTranscript: Equatable {
    private(set) var messages: [AgentChatMessage]

    init(_ messages: [AgentChatMessage] = []) {
        self.messages = AgentChatStore.capped(messages)
    }

    /// A message the user just sent from the chat, shown at once. Its Relay
    /// command is bound when the bridge accepts it.
    @discardableResult
    mutating func appendSent(text: String, files: [String], images: [AgentChatMedia] = [],
                             date: Date) -> AgentChatMessage.ID {
        var message = AgentChatMessage(role: .user, text: text, date: date, source: .chat,
                                       files: files.isEmpty ? nil : files)
        message.sentImages = images.isEmpty ? nil : images
        append(message)
        return message.id
    }

    /// The bridge accepted a sent message as Relay command `seq`.
    mutating func bind(_ id: AgentChatMessage.ID, commandSeq seq: Int) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].commandSeq = seq
    }

    /// Files one event. Returns false when it changed nothing.
    @discardableResult
    mutating func apply(_ event: AgentChatEvent) -> Bool {
        switch event {
        case .userTurn(let text, let source, let seq, let date):
            if let seq, let index = messages.lastIndex(where: { $0.role == .user && $0.commandSeq == seq }) {
                // Already shown: sent from this chat, or the journal read twice.
                if messages[index].text.contains(text) || source != .voice || messages[index].source != .voice {
                    return false
                }
                // A later part of the same spoken message joins its bubble;
                // it was dropped (user, 2026-12-15: "parts of my chat are
                // getting dropped").
                messages[index].text += " " + text
                return true
            }
            let user = AgentChatMessage(role: .user, text: text, date: date, source: source, commandSeq: seq)
            // The acknowledgement can be spoken before the provider takes the
            // turn: the turn's message goes above it.
            if let seq, let ack = messages.firstIndex(where: {
                $0.role == .agent && $0.commandSeq == seq && $0.isAcknowledgement == true
            }) {
                messages.insert(user, at: ack)
                messages = AgentChatStore.capped(messages)
            } else {
                append(user)
            }
        case .finalMessage(let text, let date, _):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let turn = currentTurn
            if let index = turn.reply {
                // The spoken text came first; the full message replaces it.
                // A second Stop for the same turn repeats the same message.
                guard messages[index].isFullMessage != true || messages[index].text != text else { return false }
                if messages[index].isFullMessage == true {
                    append(AgentChatMessage(role: .agent, text: text, date: date, commandSeq: turn.seq,
                                            isFullMessage: true))
                } else {
                    take(text, at: index)
                    messages[index].isFullMessage = true
                }
            } else {
                append(AgentChatMessage(role: .agent, text: text, date: date, commandSeq: turn.seq,
                                        isFullMessage: true))
            }
        case .spoken(let text, let seq, let date):
            // The full final message is preferred over the spoken text, and
            // a replay speaks a reply that is already shown.
            if let seq, let index = messages.lastIndex(where: { $0.role == .agent && $0.commandSeq == seq }) {
                // The acknowledgement is the reply in progress: the spoken
                // reply takes its place.
                guard messages[index].isAcknowledgement == true else { return false }
                take(text, at: index)
                return true
            }
            if currentTurn.reply != nil { return false }
            append(AgentChatMessage(role: .agent, text: text, date: date, commandSeq: seq, isFullMessage: false))
        case .acknowledgement(let text, let seq, let date):
            // One bubble per voice turn: a replay of the acknowledgement is
            // not a second message, and one that comes after the reply joins
            // it above the reply.
            if let seq, let index = messages.lastIndex(where: { $0.role == .agent && $0.commandSeq == seq }) {
                guard messages[index].isAcknowledgement != true, messages[index].acknowledgement == nil,
                      messages[index].text != text else { return false }
                messages[index].acknowledgement = text
                return true
            }
            var message = AgentChatMessage(role: .agent, text: text, date: date, commandSeq: seq,
                                           isFullMessage: false)
            message.isAcknowledgement = true
            append(message)
        case .commandOutput(let text, let date):
            // RR-642: drawn as its parts when the chat knows the output;
            // otherwise as the terminal shows it, in fixed-width type.
            let block = "```\n\(text)\n```"
            guard messages.last?.text != block else { return false }
            var message = AgentChatMessage(role: .agent, text: block, date: date)
            message.report = AgentChatCommandReport.parse(text)
            append(message)
        case .question(let text, let date):
            // Not a reply: it has no `isFullMessage`, so the turn's final
            // message is filed after it and never over it.
            guard messages.last?.text != text else { return false }
            append(AgentChatMessage(role: .agent, text: text, date: date))
        case .status(let text, let kind, let date):
            // The same line twice in a row is one row.
            if let last = messages.last, last.role == .status, last.text == text { return false }
            // A compaction that finished turns its "Compacting" row into "Compacted".
            if kind == .compaction, text == AgentChatEvent.compacted,
               let index = messages.indices.reversed().prefix(Self.toolSearchRows).first(where: {
                   messages[$0].status == .compaction && messages[$0].text == AgentChatEvent.compacting
               }) {
                messages[index].text = text
                return true
            }
            append(AgentChatMessage(role: .status, text: text, date: date, status: kind))
        case .media(let media, let text, let date):
            // The same item twice is one row.
            guard !messages.contains(where: { $0.media?.id == media.id }) else { return false }
            append(AgentChatMessage(role: .agent, text: text ?? "", date: date, media: media))
        case .toolStarted(let step, let date):
            // Calls in a row share one row; anything else between them starts another.
            if messages.suffix(2).contains(where: { $0.tools?.contains { $0.id == step.id } == true }) { return false }
            if let index = messages.indices.last, let tools = messages[index].tools, tools.count < Self.toolsPerRow {
                messages[index].tools = tools + [step]
            } else {
                var message = AgentChatMessage(role: .status, text: "", date: date)
                message.tools = [step]
                append(message)
            }
        case .toolFinished(let id, let failed, _):
            // A result finds its call among the last few rows.
            guard let index = messages.indices.reversed().prefix(Self.toolSearchRows)
                .first(where: { messages[$0].tools?.contains { $0.id == id } == true }),
                  let step = messages[index].tools?.firstIndex(where: { $0.id == id }),
                  messages[index].tools?[step].state == .running else { return false }
            messages[index].tools?[step].state = failed ? .failed : .done
        }
        return true
    }

    /// RR-638: a reply takes the place of the row's acknowledgement, which
    /// stays above it in the same bubble: the messenger's answer, then the
    /// agent's.
    private mutating func take(_ text: String, at index: Int) {
        if messages[index].isAcknowledgement == true {
            messages[index].acknowledgement = messages[index].text
            messages[index].isAcknowledgement = nil
        }
        messages[index].text = text
    }

    static let toolsPerRow = 200
    static let toolSearchRows = 12

    /// A turn that ended leaves no call running: a result the session file
    /// never got, such as an interrupted call, ends with the turn.
    mutating func endRunningTools() -> Bool {
        var changed = false
        for index in messages.indices.reversed().prefix(Self.toolSearchRows) {
            guard var tools = messages[index].tools, tools.contains(where: { $0.state == .running }) else { continue }
            for step in tools.indices where tools[step].state == .running { tools[step].state = .done }
            messages[index].tools = tools
            changed = true
        }
        return changed
    }

    /// The newest turn: its command, and the reply already shown for it.
    private var currentTurn: (seq: Int?, reply: Int?) {
        let lastUser = messages.lastIndex { $0.role == .user }
        let start = lastUser.map { $0 + 1 } ?? 0
        let reply = messages[start...].lastIndex { $0.role == .agent && $0.isFullMessage != nil }
        return (lastUser.flatMap { messages[$0].commandSeq }, reply)
    }

    private mutating func append(_ message: AgentChatMessage) {
        messages.append(message)
        messages = AgentChatStore.capped(messages)
    }
}

/// A file picked to send with the next chat message. It is already on this
/// Mac, so unlike the iPhone's it needs no upload: the message names its path.
struct AgentChatAttachment: Identifiable, Equatable {
    let id = UUID()
    let url: URL

    var name: String { url.lastPathComponent }
    var path: String { url.path }
}

/// RR-634: what the chat reads of the agents and the Mac's voice on each
/// refresh: each agent's state and agent-card line, as the phone is told
/// them, and the Mac's recording and playback.
struct AgentChatAgentStates: Equatable {
    var activities: [SessionAgent: AgentActivity] = [:]
    var workingOn: [SessionAgent: String] = [:]
    var voice = AgentChatVoiceSnapshot()
}

/// What the chat reads of one agent's session on each refresh.
struct AgentChatSessionSnapshot: Equatable {
    let agent: SessionAgent
    /// The session's chat journal, written by the completion hook.
    var journalPath: String?
    /// Claude Code's saved status line input: its window and 5-hour limit.
    var statusPath: String? = nil
    /// Its provider is running a turn.
    var turnActive = false
    var signals: AgentTerminalNeed.Signals
    /// RR-636: the provider whose screen this is, and the screen itself;
    /// nil when it cannot be read now.
    var promptStyle: RelayPromptLayout.Style?
    var screen: AgentPromptScreen?
    /// Claude Code's permission mode, such as "Plan mode"; nil in the default.
    var permissionMode: String?
    /// The session's native binding, which names the provider's session file.
    var bindingPath: String?
}

/// RR-556: the Workspace chat's state for the four agents: each agent's chat, whether it is working, and whether only its terminal can
/// answer. It is used on the main thread, like the rest of the app's models.
@Observable
final class AgentChatModel {
    private(set) var transcripts: [SessionAgent: AgentChatTranscript] = [:]
    /// Agents whose provider is running a turn, or was just sent a message.
    private(set) var working: Set<SessionAgent> = []
    private(set) var terminalNeeds: [SessionAgent: AgentTerminalNeed.Reason] = [:]
    /// Each Claude Code agent's permission mode while it is not the default.
    private(set) var permissionModes: [SessionAgent: String] = [:]
    /// Each agent's to-do list, from its provider's session file.
    private(set) var todos: [SessionAgent: AgentChatTodoList] = [:]
    /// How much context each agent's conversation fills.
    private(set) var contextUse: [SessionAgent: AgentChatContextUse] = [:]
    /// Each Claude Code agent's status line: its window and 5-hour limit.
    private(set) var providerStatus: [SessionAgent: AgentChatProviderStatus] = [:]
    @ObservationIgnored private var statusReaders: [SessionAgent: AgentChatProviderStatusReader] = [:]
    /// RR-634: when each working agent started its turn, for "· 1m 12s".
    private(set) var workingSince: [SessionAgent: Date] = [:]
    /// RR-634: the agents' states and the Mac's voice, as of the last refresh.
    private(set) var agentStates = AgentChatAgentStates()
    /// RR-634: replies the Mac has not played yet, oldest first. Only the
    /// ones the speech queue still holds show as waiting (`AgentChatScreenState`).
    private(set) var unheard: [SessionAgent: [AgentChatMessage.ID]] = [:]
    /// RR-634: messages spoken to an agent on the Mac that its provider has
    /// not taken yet, shown after the chat as "Waiting to send". Not saved.
    private(set) var pending: [SessionAgent: [AgentChatMessage]] = [:]
    /// Sends what a command from the phone printed back to the phone, as a
    /// snippet titled with the command (`AppState`).
    @ObservationIgnored var sendToPhone: ((SessionAgent, _ command: String, _ output: String) -> Void)?
    /// RR-636: each agent's prompt waiting on an answer, shown as a card.
    private(set) var promptCards: [SessionAgent: AgentPromptCard] = [:] {
        didSet {
            guard let onPromptCardChange else { return }
            for agent in SessionAgent.allCases where oldValue[agent] != promptCards[agent] {
                onPromptCardChange(agent, promptCards[agent])
            }
        }
    }
    /// `/work-style` typed in the chat: the app's own list of work styles,
    /// answered here rather than by the provider, since the style is the
    /// app's setting (user, 2026-12-20).
    private(set) var workStyleMenus: [SessionAgent: AgentPickerPrompt] = [:]
    /// The agent's work style as Settings has it (`AppState`).
    @ObservationIgnored var currentWorkStyle: (SessionAgent) -> ProjectWorkStyle = { _ in .auto }
    /// Saves an agent's work style as its Settings card does (`AppState`).
    @ObservationIgnored var changeWorkStyle: (ProjectWorkStyle, SessionAgent) -> Void = { _, _ in }
    /// RR-644: told each time an agent's card shows, changes or goes, so the
    /// Relay Remote phone shows the same card (`AgentPromptRemotePublisher`).
    @ObservationIgnored var onPromptCardChange: ((SessionAgent, AgentPromptCard?) -> Void)?
    /// After each refresh, for the phone's view of each agent's work (`agent_work`).
    @ObservationIgnored var onRefresh: (() -> Void)?
    /// Each agent's text box, kept while another agent or the terminal shows.
    var drafts: [SessionAgent: String] = [:]
    var attachments: [SessionAgent: [AgentChatAttachment]] = [:]
    /// RR-633: tap to talk in the text box (`AgentChatDictation.swift`).
    var dictation = AgentChatDictation()
    var dictationAvailability: AgentChatDictationAvailability = .unavailable("Speech-to-text is not running.")
    /// The microphone's level while dictating, 0 to 1.
    var dictationLevel: Float = 0
    /// RR-639: text boxes outside the agents' chats that dictate with this mic, by id.
    @ObservationIgnored var dictationBoxes: [String: AgentChatDictationBox] = [:]
    /// The speech engine, or why there is none to dictate with.
    @ObservationIgnored var dictationSource: () -> (source: AgentChatDictationSource?, reason: String?) = {
        (nil, "Speech-to-text is not running.")
    }

    @ObservationIgnored private let store: AgentChatStore
    @ObservationIgnored private let link: AgentChatLinking
    @ObservationIgnored let mediaLibrary: AgentChatMediaLibrary
    @ObservationIgnored var now: () -> Date = Date.init
    /// The agent a frame or trace that names none belongs to.
    @ObservationIgnored var activeAgent: () -> SessionAgent? = { nil }
    /// RR-634: the agents' states and the Mac's voice, read on each refresh.
    @ObservationIgnored var agentStateSource: () -> AgentChatAgentStates = { AgentChatAgentStates() }
    /// When each unheard reply was filed: one the speech queue has not
    /// reported yet is kept for `unheardGrace`.
    @ObservationIgnored private var unheardSince: [AgentChatMessage.ID: Date] = [:]
    @ObservationIgnored private var needs: [SessionAgent: AgentTerminalNeed] = [:]
    @ObservationIgnored private var journals: [SessionAgent: AgentChatJournalReader] = [:]
    @ObservationIgnored private var providerLogs: [SessionAgent: AgentChatProviderLogReader] = [:]
    /// Sent messages the bridge has not accepted yet, by `client_id`.
    @ObservationIgnored private var unaccepted: [String: (agent: SessionAgent, message: AgentChatMessage.ID)] = [:]
    /// Sent messages the provider has not taken yet, and when each was sent.
    @ObservationIgnored private var awaiting: [SessionAgent: Date] = [:]
    /// Agents whose journal has a turn of the user's and no final message
    /// yet: the turn is not over until the agent has answered it (user,
    /// 2026-12-15: "working" went before the agent had finished).
    @ObservationIgnored private var openTurns: Set<SessionAgent> = []
    @ObservationIgnored private var turnActive: Set<SessionAgent> = []
    /// Which agent each Relay command went to, for traces that name one.
    @ObservationIgnored private var commandAgents: [Int: SessionAgent] = [:]
    /// The commands typed here. Their replies are shown, never spoken, so
    /// they are never waiting to be heard.
    @ObservationIgnored private var typedCommands: Set<Int> = []
    @ObservationIgnored private var timer: Timer?
    /// The live sessions, for the quick re-reads between refreshes.
    @ObservationIgnored private var sessionSource: (() -> [AgentChatSessionSnapshot])?
    /// When each agent was last sent a slash command.
    @ObservationIgnored private var commandSentAt: [SessionAgent: Date] = [:]
    @ObservationIgnored private var quickPromptReadScheduled = false
    /// RR-636: the terminal each agent's cards answer through.
    @ObservationIgnored var promptTerminal: (SessionAgent) -> AgentPromptTerminal? = { _ in nil }
    /// RR-636: makes the responder that sends one answer; tests pass their own clock.
    @ObservationIgnored var makeResponder: (AgentPromptTerminal, String, AgentPromptAction) -> AgentPromptResponder = {
        AgentPromptResponder(terminal: $0, fingerprint: $1, action: $2)
    }
    @ObservationIgnored private var promptTrackers: [SessionAgent: AgentPromptTracker] = [:]
    @ObservationIgnored private var responders: [SessionAgent: AgentPromptResponder] = [:]
    /// RR-641: makes the driver that sends one panel action; tests pass their own clock.
    @ObservationIgnored var makePanelDriver: (AgentPromptTerminal, AgentPanelAction) -> AgentPanelDriver = {
        AgentPanelDriver(terminal: $0, action: $1)
    }
    /// RR-641: runs work after a delay, for the quick re-reads that redraw a
    /// panel card after a key; tests run it themselves.
    @ObservationIgnored var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    @ObservationIgnored private var panelDrivers: [SessionAgent: AgentPanelDriver] = [:]
    /// RR-648: where the agents' orbs read what they are doing.
    @ObservationIgnored var orbCues = AgentOrbCues.shared

    /// How long a sent message shows as working before its provider takes it.
    static let awaitingLimit: TimeInterval = 120
    /// How long a provider with an open turn writes nothing to its terminal
    /// before the chat takes the turn as over. Claude Code and Codex redraw
    /// their working line every second while they work.
    static let openTurnQuiet: TimeInterval = 8
    static let refreshInterval: TimeInterval = 0.5
    /// Between refreshes, the screen is read this often while a menu is
    /// expected or half read, so its card opens without waiting on the
    /// refresh (user, 2026-12-20: "takes too long to bring up the menus").
    static let quickPromptRead: TimeInterval = 0.1
    /// How long after a slash command the quick reads look for its menu.
    static let commandMenuWindow: TimeInterval = 3
    /// How long a reply waits for the speech queue to report it before it no
    /// longer counts as unheard (the queue's state is published about twice
    /// a second).
    static let unheardGrace: TimeInterval = 3
    /// How long a spoken message shows as waiting before the chat gives up on
    /// seeing its provider take it.
    static let pendingLimit: TimeInterval = 600

    init(store: AgentChatStore = .standard,
         link: AgentChatLinking = AgentChatLink(), mediaLibrary: AgentChatMediaLibrary = .standard) {
        self.store = store
        self.mediaLibrary = mediaLibrary
        self.link = link
        for agent in SessionAgent.allCases { transcripts[agent] = AgentChatTranscript(store.load(agent)) }
        link.onFrame = { [weak self] frame in self?.receive(frame) }
        // Media the chats no longer show (older than the last 200 rows) goes.
        mediaLibrary.prune(keeping: Set(transcripts.values.flatMap { $0.messages.compactMap { $0.media?.id } }))
    }

    deinit { timer?.invalidate() }

    /// Follows the live sessions `sessions` returns until the model goes away.
    func start(sessions: @escaping () -> [AgentChatSessionSnapshot]) {
        timer?.invalidate()
        sessionSource = sessions
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh(sessions())
        }
    }

    // MARK: Chat

    func messages(_ agent: SessionAgent) -> [AgentChatMessage] { transcripts[agent]?.messages ?? [] }

    /// What a working agent is doing now: its newest running tool call's
    /// activity, or "thinking" between calls.
    func activity(_ agent: SessionAgent) -> String {
        messages(agent).last?.tools?.last { $0.state == .running }?.activity ?? "thinking"
    }

    /// RR-634: the chat with the spoken messages still waiting to be sent after it.
    func feed(_ agent: SessionAgent) -> [AgentChatMessage] { messages(agent) + (pending[agent] ?? []) }

    /// RR-634: everything the chat draws for `agent`, from the last refresh.
    func screen(_ agent: SessionAgent) -> AgentChatScreenState {
        AgentChatScreenState(agent: agent, messages: messages(agent), unheard: unheard,
                             activities: agentStates.activities, workingOn: agentStates.workingOn,
                             voice: agentStates.voice)
    }

    func isWorking(_ agent: SessionAgent) -> Bool { working.contains(agent) }

    /// What the agent reads: the message, then where each attached file is.
    /// The chat shows only the message and the file names.
    static func messageText(_ text: String, files: [AgentChatAttachment]) -> String {
        guard !files.isEmpty else { return text }
        let intro = files.count == 1 ? "I attached a file. It is on this Mac at:" : "I attached files. They are on this Mac at:"
        let list = files.map { "- \($0.path)" }.joined(separator: "\n")
        return text.isEmpty ? "\(intro)\n\(list)" : "\(text)\n\n\(intro)\n\(list)"
    }

    /// Sends the agent's text box and attachments as one message, through the
    /// path a Relay Remote typed message takes. False leaves them in place.
    @discardableResult
    func send(to agent: SessionAgent) -> Bool {
        let text = (drafts[agent] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments[agent] ?? []
        guard !text.isEmpty || !files.isEmpty else { return false }
        // What was dictated is in the text; nothing heard later is added.
        if dictation.agent == agent { cancelDictation() }
        // RR-636: while a card waits, the text box answers it: "No, and tell
        // it what to do differently" then the message, or the question's own
        // free-text answer.
        if let card = promptCards[agent], files.isEmpty {
            guard !card.isSending else { return false }
            // RR-641: the box has been typing into the panel's field; Return
            // presses Enter there. A panel without a field takes no message.
            if card.prompt.panel != nil {
                return submitPanel(for: agent)
            }
            // A picker takes typing only as its search; a message waits until it closes.
            if let picker = card.prompt.picker, !picker.searchable {
                promptCards[agent]?.notice = "Pick from the list or close it first."
                return false
            }
            drafts[agent] = ""
            if card.prompt.permission != nil {
                answerPrompt(.deny, for: agent, insteadMessage: text)
            } else {
                answerPrompt(.other(text), for: agent)
            }
            return true
        }
        if files.isEmpty, let request = AgentChatWorkStyleCommand(text) {
            drafts[agent] = ""
            switch request {
            case .menu: openWorkStyleMenu(for: agent)
            case .set(let style): setWorkStyle(style, for: agent)
            }
            return true
        }
        workStyleMenus[agent] = nil
        guard deliver(text: text, files: files, to: agent) else { return false }
        drafts[agent] = ""
        attachments[agent] = []
        return true
    }

    // MARK: Work style menu

    func openWorkStyleMenu(for agent: SessionAgent) {
        let current = currentWorkStyle(agent)
        workStyleMenus[agent] = AgentChatWorkStyleCommand.menu(agent: agent, current: current, highlighted: current)
    }

    /// Up or Down in the menu.
    func moveWorkStyleHighlight(by step: Int, for agent: SessionAgent) {
        guard let menu = workStyleMenus[agent] else { return }
        let styles = ProjectWorkStyle.allCases
        let at = (menu.highlighted - 1 + step + styles.count) % styles.count
        workStyleMenus[agent] = AgentChatWorkStyleCommand.menu(agent: agent, current: currentWorkStyle(agent),
                                                               highlighted: styles[at])
    }

    /// Picks the style at `position`, from 1, and closes the menu.
    func chooseWorkStyle(_ position: Int, for agent: SessionAgent) {
        let styles = ProjectWorkStyle.allCases
        guard workStyleMenus[agent] != nil, styles.indices.contains(position - 1) else { return }
        workStyleMenus[agent] = nil
        setWorkStyle(styles[position - 1], for: agent)
    }

    func closeWorkStyleMenu(for agent: SessionAgent) {
        workStyleMenus[agent] = nil
    }

    private func setWorkStyle(_ style: ProjectWorkStyle, for agent: SessionAgent) {
        changeWorkStyle(style, agent)
        apply(.status(text: "Work style · \(style.title)", kind: .answered, date: now()), to: agent)
    }

    /// Sends a message through the path a Relay Remote typed message takes.
    @discardableResult
    private func deliver(text: String, files: [AgentChatAttachment], to agent: SessionAgent) -> Bool {
        let payload = Self.messageText(text, files: files)
        let clientID = UUID().uuidString.lowercased()
        let frame = Frame.utterance(Utterance(
            clientId: clientID, text: payload,
            capturedAt: ISO8601DateFormatter().string(from: now()), agent: agent.slug
        ))
        guard link.send(frame) else {
            report("Couldn't reach \(agent.name)'s session. The message was not sent.", to: agent)
            return false
        }
        var transcript = transcripts[agent] ?? AgentChatTranscript()
        let id = transcript.appendSent(text: text, files: files.map(\.name),
                                       images: files.compactMap { AgentChatMedia.sentImage($0.url) }, date: now())
        commit(transcript, for: agent)
        unaccepted[clientID] = (agent, id)
        awaiting[agent] = now()
        updateWorking()
        return true
    }

    /// Stops the agent's turn through the bridge's interrupt control.
    func stop(_ agent: SessionAgent) {
        let control = Control(clientId: UUID().uuidString.lowercased(), action: .interrupt, agent: agent.slug)
        if link.send(.control(control)) {
            awaiting[agent] = nil
            updateWorking()
        } else {
            report("Couldn't reach \(agent.name)'s session to stop it.", to: agent)
        }
    }

    /// Shift-Tab to the agent's terminal: Claude Code's next permission mode.
    func cycleMode(_ agent: SessionAgent) {
        guard let terminal = promptTerminal(agent), terminal.sendPromptKeys(AgentChatPermissionMode.cycleKeys) else {
            report("Couldn't reach \(agent.name)'s terminal to change its mode.", to: agent)
            return
        }
    }

    // MARK: Playback (RR-634)

    /// Plays the agent's waiting reply on the Mac. As on the iPhone, the
    /// agent's older waiting replies are skipped: they stop counting as
    /// waiting, so the beam and Play never come back for them.
    func play(_ agent: SessionAgent, skipping older: [AgentChatMessage.ID] = []) {
        guard sendPlayback(.play, agent: agent, failure: "Couldn't reach \(agent.name)'s session to play the reply.")
        else { return }
        forgetUnheard(Set(older), of: agent)
    }

    /// Plays the agent's last reply again.
    func replay(_ agent: SessionAgent) {
        sendPlayback(.replay, agent: agent, failure: "Couldn't reach \(agent.name)'s session to replay the reply.")
    }

    /// Stops the reply playing, or preparing, for `agent`.
    func stopPlayback(_ agent: SessionAgent) {
        sendPlayback(.stop, agent: agent, failure: "Couldn't reach \(agent.name)'s session to stop the reply.")
    }

    @discardableResult
    private func sendPlayback(_ action: ControlAction, agent: SessionAgent, failure: String) -> Bool {
        let control = Control(clientId: UUID().uuidString.lowercased(), action: action, agent: agent.slug)
        guard link.send(.control(control)) else {
            report(failure, to: agent)
            return false
        }
        return true
    }

    /// RR-634: a message the Mac's microphone just sent to `agent`. It shows
    /// as waiting until the agent's provider takes it.
    func noteSpoken(_ text: String, to agent: SessionAgent) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pending[agent, default: []].append(AgentChatMessage(role: .user, text: text, date: now(), source: .voice,
                                                            pending: true))
    }

    private func forgetUnheard(_ ids: Set<AgentChatMessage.ID>, of agent: SessionAgent) {
        guard !ids.isEmpty, let list = unheard[agent] else { return }
        let kept = list.filter { !ids.contains($0) }
        if kept != list { unheard[agent] = kept.isEmpty ? nil : kept }
        for id in ids { unheardSince[id] = nil }
    }

    func attach(_ urls: [URL], to agent: SessionAgent) {
        var current = attachments[agent] ?? []
        for url in urls where url.isFileURL && !current.contains(where: { $0.url == url }) {
            current.append(AgentChatAttachment(url: url))
        }
        attachments[agent] = current
    }

    func removeAttachment(_ id: AgentChatAttachment.ID, from agent: SessionAgent) {
        attachments[agent]?.removeAll { $0.id == id }
    }

    // MARK: Session events

    /// A frame from the bridge: the receipt for a sent message, a refusal, or
    /// what Relay spoke for an agent.
    func receive(_ frame: Frame) {
        switch frame {
        case .accepted(let accepted):
            guard let sent = unaccepted.removeValue(forKey: accepted.clientId) else { return }
            commandAgents[accepted.relayCommandSeq] = sent.agent
            typedCommands.insert(accepted.relayCommandSeq)
            var transcript = transcripts[sent.agent] ?? AgentChatTranscript()
            transcript.bind(sent.message, commandSeq: accepted.relayCommandSeq)
            commit(transcript, for: sent.agent)
        case .speech(let speech):
            guard let agent = speech.agent.flatMap(SessionAgent.init(rawValue:)) ?? activeAgent(),
                  let event = AgentChatEvent.speech(speech, date: now()) else { return }
            apply(event, to: agent)
            // RR-634: a spoken reply is unheard until the Mac plays it. A
            // reply to a typed message is only shown.
            if case .spoken(_, let seq, _) = event, !(seq.map(typedCommands.contains) ?? false),
               let id = AgentChatScreenState.reply(for: seq, in: messages(agent)) {
                noteUnheard(id, of: agent)
            }
        case .error(let error):
            // A refusal names no message: it belongs to the newest one waiting.
            guard let agent = awaiting.max(by: { $0.value < $1.value })?.key else { return }
            awaiting[agent] = nil
            report(error.message.isEmpty ? "The message was not delivered." : error.message, to: agent)
            updateWorking()
        default:
            break
        }
    }

    /// RR-635: an image, GIF, video or snippet an agent sent, as a row in the
    /// chat of the agent it names, else the active agent. Fed from the same
    /// item the phone receives, once it is filed in the library.
    func receiveMedia(_ media: AgentChatMedia, text: String?, agentSlug: String?) {
        guard let agent = agentSlug.flatMap(SessionAgent.init(rawValue:)) ?? activeAgent() else { return }
        apply(.media(media, text: text, date: now()), to: agent)
    }

    /// A public trace from the state socket, filed under the agent whose
    /// command it names, or the active agent when it names none.
    func receive(_ trace: AgentChatTrace) {
        guard let agent = trace.commandSeq.flatMap({ commandAgents[$0] }) ?? activeAgent(),
              let event = trace.event(date: now()) else { return }
        apply(event, to: agent)
    }

    /// Takes the latest state of every live session: new journal lines,
    /// whether each provider is working, and whether its terminal is needed.
    func refresh(_ sessions: [AgentChatSessionSnapshot]) {
        if !sessions.isEmpty { link.connectIfNeeded() }
        let live = Set(sessions.map(\.agent))
        for session in sessions {
            let agent = session.agent
            var reader = journals[agent] ?? AgentChatJournalReader()
            // A journal seen for the first time may hold turns already filed
            // before a relaunch: only what is newer than the chat is new.
            let known = reader.path == session.journalPath ? nil : messages(agent).last?.date
            var events = reader.read(session.journalPath).compactMap { AgentChatEvent.journalLine($0) }
                .filter { event in known.map { event.date > $0 } ?? true }
            events = merged(events, providerEvents(session), for: agent)
            for event in events {
                if case .userTurn(_, _, let seq?, _) = event { commandAgents[seq] = agent }
                if case .userTurn = event { awaiting[agent] = nil; openTurns.insert(agent) }
                if case .finalMessage = event { openTurns.remove(agent) }
                // A built-in command's output is its whole answer: no turn follows.
                if case .commandOutput(let text, _) = event {
                    awaiting[agent] = nil
                    openTurns.remove(agent)
                    // Sent from the phone: the phone gets it as a snippet,
                    // which comes back here as the command's row. The menu it
                    // was picked from may have left its own row since.
                    if let sendToPhone, let asked = messages(agent).last(where: { $0.status != .notice }),
                       asked.role == .user,
                       asked.source == .phone, asked.text.hasPrefix("/") {
                        sendToPhone(agent, asked.text, text)
                        continue
                    }
                }
                // RR-634: the provider took a spoken message: its waiting row
                // goes, with every one spoken before it. Taking only the
                // oldest left the newest rows waiting after their turns had
                // arrived (user, 2026-12-15: each voice message showed twice).
                // A slash command sent from the chat, the phone or by voice
                // opens its menu again, however recently it closed.
                if case .userTurn(let text, _, _, let date) = event,
                   text.trimmingCharacters(in: .whitespaces).hasPrefix("/") {
                    promptTrackers[agent]?.forgetClosed()
                    commandSentAt[agent] = date
                }
                if case .userTurn(let text, .voice, _, let date) = event, let rows = pending[agent] {
                    let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let kept = rows.filter { $0.date > date.addingTimeInterval(1) && $0.text != spoken }
                    if kept.count != rows.count { pending[agent] = kept.isEmpty ? nil : kept }
                }
                apply(event, to: agent)
            }
            journals[agent] = reader

            if responders[agent] == nil, panelDrivers[agent] == nil {
                trackPrompt(session, for: agent)
            }
            if permissionModes[agent] != session.permissionMode { permissionModes[agent] = session.permissionMode }
            var signals = session.signals
            signals.promptAnswerable = promptCards[agent] != nil || promptTrackers[agent]?.isTracking == true
            var need = needs[agent] ?? AgentTerminalNeed()
            let reason = need.update(signals, now: now())
            needs[agent] = need
            if terminalNeeds[agent] != reason { terminalNeeds[agent] = reason }
        }
        for agent in SessionAgent.allCases where !live.contains(agent) {
            journals[agent] = nil
            providerLogs[agent] = nil
            if todos[agent] != nil { todos[agent] = nil }
            if contextUse[agent] != nil { contextUse[agent] = nil }
            if providerStatus[agent] != nil { providerStatus[agent] = nil }
            statusReaders[agent] = nil
            needs[agent] = nil
            promptTrackers[agent] = nil
            commandSentAt[agent] = nil
            responders[agent] = nil
            panelDrivers[agent] = nil
            if promptCards[agent] != nil { promptCards[agent] = nil }
            awaiting[agent] = nil
            if terminalNeeds[agent] != nil { terminalNeeds[agent] = nil }
            if permissionModes[agent] != nil { permissionModes[agent] = nil }
        }
        // A turn left open by an interrupt has no final message: a provider
        // that is quiet and holds no active turn has finished.
        for session in sessions where openTurns.contains(session.agent) {
            let quiet = session.signals.lastOutputAt.map { now().timeIntervalSince($0) >= Self.openTurnQuiet } ?? true
            if session.signals.phase != .running || (!session.turnActive && quiet) {
                openTurns.remove(session.agent)
            }
        }
        openTurns.formIntersection(live)
        // A provider that stopped mid-turn is not working, whatever its last turn says.
        let active = Set(sessions.filter {
            ($0.turnActive || openTurns.contains($0.agent)) && $0.signals.phase == .running
        }.map(\.agent))
        for agent in turnActive.subtracting(active) {
            var transcript = transcripts[agent] ?? AgentChatTranscript()
            if transcript.endRunningTools() { commit(transcript, for: agent) }
        }
        turnActive = active
        for (agent, since) in awaiting
        where turnActive.contains(agent) || now().timeIntervalSince(since) > Self.awaitingLimit {
            awaiting[agent] = nil
        }
        scheduleQuickPromptRead()
        updateWorking()
        updateAgentStates(agentStateSource())
        updateOrbCues(live: live, starting: Set(sessions.filter { $0.signals.phase == .starting }.map(\.agent)))
        if commandAgents.count > 400 {
            let keep = Set(commandAgents.keys.sorted().suffix(200))
            commandAgents = commandAgents.filter { keep.contains($0.key) }
        }
        if typedCommands.count > 400 {
            typedCommands = Set(typedCommands.sorted().suffix(200))
        }
        onRefresh?()
    }

    // MARK: Provider session file

    /// The tool calls in the agent's session file that are new to the chat;
    /// its to-do list and context use are taken on the way.
    private func providerEvents(_ session: AgentChatSessionSnapshot) -> [AgentChatEvent] {
        let agent = session.agent
        var reader = providerLogs[agent] ?? AgentChatProviderLogReader()
        let lines = reader.read(bindingPath: session.bindingPath, now: now())
        // A file first read after a relaunch holds calls the chat already has.
        let known = reader.isNewFile ? messages(agent).last?.date : nil
        var list = todos[agent] ?? AgentChatTodoList()
        var context = contextUse[agent]
        var statusReader = statusReaders[agent] ?? AgentChatProviderStatusReader()
        let status = statusReader.read(session.statusPath)
        statusReaders[agent] = statusReader
        if providerStatus[agent] != status { providerStatus[agent] = status }
        var events: [AgentChatEvent] = []
        for event in reader.events(lines) {
            switch event {
            case .toolStarted(let step, let date):
                if known.map({ date > $0 }) ?? true { events.append(.toolStarted(step, date: date)) }
            case .toolFinished(let id, let failed, let date):
                events.append(.toolFinished(id: id, failed: failed, date: date))
            case .commandOutput(let text, let date):
                if known.map({ date > $0 }) ?? true { events.append(.commandOutput(text: text, date: date)) }
            case .context(let use):
                context = use
            default:
                list.apply(event)
            }
        }
        providerLogs[agent] = reader
        // Claude Code's transcript has no window: its status line names it.
        if let window = status?.contextWindow, context != nil { context?.window = window }
        if todos[agent] != list { todos[agent] = list }
        if contextUse[agent] != context { contextUse[agent] = context }
        return events
    }

    /// The journal's events and the session file's, in the order they happened.
    private func merged(_ journal: [AgentChatEvent], _ provider: [AgentChatEvent],
                        for agent: SessionAgent) -> [AgentChatEvent] {
        guard !provider.isEmpty else { return journal }
        return (journal + provider).enumerated().sorted {
            $0.element.date != $1.element.date ? $0.element.date < $1.element.date : $0.offset < $1.offset
        }.map(\.element)
    }

    // MARK: Prompt cards (RR-636)

    /// Agents whose menu card is expected or half read: a slash command went
    /// out moments ago with no card yet, or a screen was read once and waits
    /// for the second read that opens its card.
    private func agentsAwaitingPrompt() -> [SessionAgent] {
        SessionAgent.allCases.filter { agent in
            guard promptCards[agent] == nil, responders[agent] == nil, panelDrivers[agent] == nil else { return false }
            if promptTrackers[agent]?.isConfirming == true { return true }
            return commandSentAt[agent].map { now().timeIntervalSince($0) < Self.commandMenuWindow } ?? false
        }
    }

    private func scheduleQuickPromptRead() {
        guard !quickPromptReadScheduled, sessionSource != nil, !agentsAwaitingPrompt().isEmpty else { return }
        quickPromptReadScheduled = true
        schedule(Self.quickPromptRead) { [weak self] in
            guard let self else { return }
            self.quickPromptReadScheduled = false
            let waiting = Set(self.agentsAwaitingPrompt())
            guard !waiting.isEmpty, let sessions = self.sessionSource?() else { return }
            for session in sessions where waiting.contains(session.agent) {
                self.trackPrompt(session, for: session.agent)
            }
            self.scheduleQuickPromptRead()
        }
    }

    /// Files one read of the agent's screen: a prompt card opens, follows
    /// the screen, or closes and records how the terminal answered it.
    private func trackPrompt(_ session: AgentChatSessionSnapshot, for agent: SessionAgent) {
        let prompt = session.promptStyle.flatMap { style in session.screen.flatMap { AgentPrompt.parse($0, style: style) } }
        var tracker = promptTrackers[agent] ?? AgentPromptTracker()
        // The provider's own input box on screen is a reading too: no prompt.
        let inputBoxShown = session.signals.promptOnScreen == true
        let changes = tracker.update(prompt, readable: session.screen != nil || inputBoxShown,
                                     inputBoxShown: inputBoxShown, now: now())
        promptTrackers[agent] = tracker
        for change in changes {
            switch change {
            case .opened(let prompt):
                var card = AgentPromptCard(prompt: prompt)
                card.panelTitle = prompt.panel?.title
                promptCards[agent] = card
            case .updated(let prompt):
                promptCards[agent]?.prompt = prompt
            case .closed(let prompt):
                let card = promptCards[agent]
                promptCards[agent] = nil
                // RR-641: a panel's card collapses to one row in the chat.
                if let panel = prompt.panel {
                    let record = AgentPromptRecord.panelClosed(title: card?.panelTitle ?? panel.title,
                                                               choice: card?.panelChoice)
                    apply(.status(text: record.text, kind: record.kind, date: now()), to: agent)
                    continue
                }
                // A list closed in the terminal, such as the folder check left with Escape, leaves no row.
                if case .picker = prompt.kind { continue }
                let record = AgentPromptRecord.terminalAnswer(prompt, screen: session.screen)
                apply(.status(text: record.text, kind: record.kind, date: now()), to: agent)
            }
        }
    }

    /// Answers the agent's card through its terminal. `insteadMessage`
    /// follows a denial as the person's next message.
    func answerPrompt(_ action: AgentPromptAction, for agent: SessionAgent, insteadMessage: String? = nil) {
        guard var card = promptCards[agent], !card.isSending else { return }
        guard let terminal = promptTerminal(agent) else {
            card.notice = "Couldn't reach \(agent.name)'s terminal. Answer it there."
            promptCards[agent] = card
            return
        }
        let prompt = card.prompt
        let closes = AgentPromptPlan.steps(action, for: prompt)?.last?.expect == .closed
        let otherText = card.otherDraft
        card.isSending = true
        card.notice = nil
        promptCards[agent] = card
        let responder = makeResponder(terminal, prompt.fingerprint, action)
        responders[agent] = responder
        responder.start { [weak self] outcome in
            self?.answered(agent, prompt: prompt, action: action, closes: closes, outcome: outcome,
                           otherText: otherText, insteadMessage: insteadMessage)
        }
    }

    private func answered(_ agent: SessionAgent, prompt: AgentPrompt, action: AgentPromptAction, closes: Bool,
                          outcome: AgentPromptResponder.Outcome, otherText: String, insteadMessage: String?) {
        responders[agent] = nil
        switch outcome {
        case .done where closes:
            promptCards[agent] = nil
            promptTrackers[agent]?.reset(now: now())
            if action == .cancel, prompt.question != nil { promptTerminal(agent)?.noteQuestionSkipped() }
            if let record = AgentPromptRecord.chatAnswer(action, on: prompt) {
                apply(.status(text: record.text, kind: record.kind, date: now()), to: agent)
            }
            if let insteadMessage, !deliver(text: insteadMessage, files: [], to: agent) {
                drafts[agent] = insteadMessage
            }
        case .done:
            promptCards[agent]?.isSending = false
            if case .other = action { promptCards[agent]?.otherDraft = "" }
            // Show the screen's new state at once rather than at the next refresh.
            if let terminal = promptTerminal(agent), let style = terminal.promptStyle,
               let screen = terminal.readPromptScreen(), let now = AgentPrompt.parse(screen, style: style),
               now.fingerprint == prompt.fingerprint {
                promptCards[agent]?.prompt = now
            }
        case .stale, .failed:
            promptCards[agent]?.isSending = false
            promptCards[agent]?.notice = outcome == .stale
                ? "This changed in the terminal, so nothing was sent."
                : "Couldn't answer from the chat. Answer it in the terminal."
            if let insteadMessage { drafts[agent] = insteadMessage }
            if case .other(let text) = action {
                if promptCards[agent] != nil { promptCards[agent]?.otherDraft = otherText }
                // Words typed in the text box rather than the card go back there.
                if text != otherText { drafts[agent] = text }
            }
        }
    }

    // MARK: Panel cards (RR-641)

    /// Does what the person asked on a panel card: picks a row, shows a tab,
    /// slides a chooser or presses a footer key, through the terminal, and
    /// redraws the card from each screen on the way.
    func actOnPanel(_ action: AgentPanelAction, for agent: SessionAgent) {
        guard var card = promptCards[agent], let panel = card.prompt.panel, !card.isSending else { return }
        guard let terminal = promptTerminal(agent) else {
            card.notice = "Couldn't reach \(agent.name)'s terminal. Use the panel there."
            promptCards[agent] = card
            return
        }
        // A row is picked with Enter or Space; a slider only moves until Save.
        if case .row(let index) = action, panel.rows.indices.contains(index) {
            card.panelChoice = panel.rows[index].label
        }
        card.isSending = true
        card.notice = nil
        promptCards[agent] = card
        let driver = makePanelDriver(terminal, action)
        panelDrivers[agent] = driver
        driver.start(onChange: { [weak self] prompt in
            guard let self, let prompt, prompt.panel != nil, self.promptCards[agent] != nil else { return }
            self.promptCards[agent]?.prompt = prompt
        }, completion: { [weak self] outcome in
            guard let self else { return }
            self.panelDrivers[agent] = nil
            guard self.promptCards[agent] != nil else { return }
            self.promptCards[agent]?.isSending = false
            switch outcome {
            case .done, .closed:
                // A closed panel's card goes at the next read, which sees the prompt back.
                self.forwardPanelDraft(for: agent)
            case .stale:
                self.promptCards[agent]?.notice = "This changed in the terminal, so nothing was sent."
            case .failed:
                self.promptCards[agent]?.notice = "Couldn't do that from the chat. Use the panel in the terminal."
            }
        })
    }

    /// Keys from the keyboard while a panel card shows: arrows, Tab, Esc,
    /// sent at once; the card redraws as the screen changes.
    func pressPanelKeys(_ keys: [UInt8], for agent: SessionAgent) {
        guard let card = promptCards[agent], card.prompt.panel != nil, !card.isSending,
              let terminal = promptTerminal(agent) else { return }
        guard terminal.sendPromptKeys(keys) else {
            promptCards[agent]?.notice = "Couldn't reach \(agent.name)'s terminal. Use the panel there."
            return
        }
        // Esc clears a search in the panel, so the box empties with it.
        if keys == [27] {
            drafts[agent] = ""
            promptCards[agent]?.panelTyped = ""
        }
        followPanel(agent)
    }

    /// The text box: while a panel shows a field, what is typed there is
    /// typed into the field, a key at a time.
    func editDraft(_ text: String, for agent: SessionAgent) {
        guard drafts[agent] != text else { return }
        drafts[agent] = text
        forwardPanelDraft(for: agent)
    }

    /// Return in the box: whatever is still to type, then Enter.
    private func submitPanel(for agent: SessionAgent) -> Bool {
        guard let panel = promptCards[agent]?.prompt.panel else { return false }
        guard panel.field != nil else {
            promptCards[agent]?.notice = "Use the panel above, or close it first."
            return false
        }
        forwardPanelDraft(for: agent)
        drafts[agent] = ""
        promptCards[agent]?.panelTyped = ""
        actOnPanel(.keys(AgentPromptPlan.enter), for: agent)
        return true
    }

    /// Sends the field what the box has that it has not: Backspace for each
    /// character the box no longer has, then the new ones.
    private func forwardPanelDraft(for agent: SessionAgent) {
        guard let card = promptCards[agent], card.prompt.panel?.field != nil, !card.isSending,
              let terminal = promptTerminal(agent) else { return }
        let draft = (drafts[agent] ?? "").replacingOccurrences(of: "\n", with: " ")
        let typed = card.panelTyped
        guard draft != typed else { return }
        let kept = typed.commonPrefix(with: draft)
        let keys = Array(repeating: UInt8(127), count: typed.count - kept.count) + Array(draft.dropFirst(kept.count).utf8)
        guard terminal.sendPromptKeys(keys) else {
            promptCards[agent]?.notice = "Couldn't reach \(agent.name)'s terminal. Type in the panel there."
            return
        }
        promptCards[agent]?.panelTyped = draft
        followPanel(agent)
    }

    /// Reads the screen again a few times soon after a key, so the card
    /// shows the panel's new state within a frame or two.
    private func followPanel(_ agent: SessionAgent) {
        for delay in [0.03, 0.1, 0.25, 0.5] {
            schedule(delay) { [weak self] in
                guard let self, self.panelDrivers[agent] == nil, self.promptCards[agent]?.prompt.panel != nil,
                      let terminal = self.promptTerminal(agent), let style = terminal.promptStyle,
                      let screen = terminal.readPromptScreen(),
                      let prompt = AgentPrompt.parse(screen, style: style), prompt.panel != nil,
                      self.promptCards[agent]?.prompt != prompt else { return }
                self.promptCards[agent]?.prompt = prompt
            }
        }
    }

    /// RR-644: an answer from the Relay Remote phone, through the handler
    /// the same answer on this card takes: its buttons, its "Something else"
    /// field, or the text box typing into a panel's field then Return.
    func answerFromPhone(_ resolution: AgentPromptRemote.Resolution, for agent: SessionAgent) {
        switch resolution {
        case .prompt(let action, let insteadMessage):
            answerPrompt(action, for: agent, insteadMessage: insteadMessage)
        case .other(let text):
            setOtherDraft(text, for: agent)
            answerPrompt(.other(text), for: agent)
        case .panel(let action):
            actOnPanel(action, for: agent)
        case .panelText(let text):
            editDraft(text, for: agent)
            _ = submitPanel(for: agent)
        }
    }

    /// The card's "Something else" field.
    func setOtherDraft(_ text: String, for agent: SessionAgent) {
        guard promptCards[agent] != nil, promptCards[agent]?.otherDraft != text else { return }
        promptCards[agent]?.otherDraft = text
    }

    func apply(_ event: AgentChatEvent, to agent: SessionAgent) {
        var transcript = transcripts[agent] ?? AgentChatTranscript()
        guard transcript.apply(event) else { return }
        commit(transcript, for: agent)
        if let moment = AgentOrbEvents.moment(for: event) { orbCues.post(moment, to: agent) }
    }

    /// RR-648: each agent's orb state and held moment, from its session,
    /// its turn, its prompt card and the Mac's voice.
    private func updateOrbCues(live: Set<SessionAgent>, starting: Set<SessionAgent>) {
        let voice = agentStates.voice
        for agent in SessionAgent.allCases {
            let messages = messages(agent)
            let state = AgentOrbEvents.state(
                running: live.contains(agent),
                starting: starting.contains(agent),
                listening: voice.talking == agent,
                speaking: voice.playing == agent || voice.preparing == agent,
                working: working.contains(agent),
                toolsThisTurn: AgentOrbEvents.toolsThisTurn(messages)
            )
            let hold = live.contains(agent) ? AgentOrbEvents.hold(card: promptCards[agent], messages: messages) : nil
            orbCues.set(state: state, hold: hold, for: agent)
        }
    }

    private func report(_ text: String, to agent: SessionAgent) {
        apply(.status(text: text, kind: .notice, date: now()), to: agent)
    }

    private func commit(_ transcript: AgentChatTranscript, for agent: SessionAgent) {
        transcripts[agent] = transcript
        store.save(transcript.messages, for: agent)
    }

    private func updateWorking() {
        let next = turnActive.union(awaiting.keys)
        if next != working { working = next }
        var since = workingSince.filter { next.contains($0.key) }
        for agent in next where since[agent] == nil { since[agent] = now() }
        if since != workingSince { workingSince = since }
    }

    /// RR-634: takes the agents' states and the Mac's voice. A reply leaves
    /// the unheard list once it plays, or once the speech queue no longer
    /// holds a reply waiting for its agent; a spoken message that waited too
    /// long stops showing as waiting.
    func updateAgentStates(_ states: AgentChatAgentStates) {
        if states != agentStates { agentStates = states }
        let voice = states.voice
        for (agent, ids) in unheard {
            var heard: Set<AgentChatMessage.ID> = []
            if voice.playing == agent, let id = AgentChatScreenState.reply(for: voice.playingCommandSeq, in: messages(agent)) {
                heard.insert(id)
            }
            if voice.preparing == agent,
               let id = AgentChatScreenState.reply(for: voice.preparingCommandSeq, in: messages(agent)) {
                heard.insert(id)
            }
            if voice.playback[agent] != .play {
                for id in ids where now().timeIntervalSince(unheardSince[id] ?? .distantPast) > Self.unheardGrace {
                    heard.insert(id)
                }
            }
            let present = Set(messages(agent).map(\.id))
            heard.formUnion(ids.filter { !present.contains($0) })
            forgetUnheard(heard, of: agent)
        }
        for (agent, rows) in pending {
            let kept = rows.filter { now().timeIntervalSince($0.date) < Self.pendingLimit }
            if kept.count != rows.count { pending[agent] = kept.isEmpty ? nil : kept }
        }
    }

    private func noteUnheard(_ id: AgentChatMessage.ID, of agent: SessionAgent) {
        guard unheard[agent]?.contains(id) != true else { return }
        unheard[agent, default: []].append(id)
        unheardSince[id] = now()
    }

    /// RR-634: "12s", "1m 12s", "1h 5m": how long a turn has run.
    static func elapsed(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
    }
}

extension AgentChatEvent {
    var date: Date {
        switch self {
        case .userTurn(_, _, _, let date), .finalMessage(_, let date, _), .spoken(_, _, let date),
             .acknowledgement(_, _, let date),
             .question(_, let date), .status(_, _, let date), .media(_, _, let date),
             .toolStarted(_, let date), .toolFinished(_, _, let date), .commandOutput(_, let date):
            return date
        }
    }
}
