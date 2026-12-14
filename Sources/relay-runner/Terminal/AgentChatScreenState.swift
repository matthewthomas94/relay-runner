import Foundation
import RelayRemoteProtocol

/// RR-634: an agent tab's status glyph, the iPhone's `StatusGlyphState` drawn
/// with the desktop notch's dots (`AgentChatStatusGlyph`).
enum AgentChatGlyph: String, CaseIterable, Equatable {
    /// Not running: one grey dot.
    case off
    /// Ready: four still white dots.
    case ready
    /// Working or starting: the four dots spin.
    case working
    /// The Mac's microphone is taking a message for this agent.
    case listening
    /// Its reply plays, or waits for Play in Queue mode.
    case playing

    static func glyph(_ activity: AgentActivity) -> AgentChatGlyph {
        switch activity {
        case .off: return .off
        case .starting, .working: return .working
        case .ready: return .ready
        case .listening: return .listening
        case .playing: return .playing
        }
    }

    /// What VoiceOver reads for the glyph, as the iPhone's tabs do.
    var accessibilityLabel: String {
        switch self {
        case .off: return "not running"
        case .ready: return "ready"
        case .working: return "working"
        case .listening: return "listening"
        case .playing: return "playing a reply"
        }
    }
}

/// RR-634: the playback control in the text box, the iPhone's
/// `AgentDock.ReplayFace`. One button whose face swaps; hidden when none applies.
enum AgentChatReplayFace: Equatable {
    /// A message is being spoken to this agent on the Mac: Cancel drops it.
    case cancel
    /// A reply's audio is on its way; tapping stops it.
    case preparing
    /// A reply plays, any agent's.
    case stop
    /// A reply waits for Play in Queue mode.
    case play
    /// The agent's last reply can be heard again.
    case replay

    /// Cancel while talking, Preparing until a reply starts, Stop while one
    /// plays, Play while a reply waits, then Replay; nil when none applies.
    static func resolve(isTalking: Bool, isPreparing: Bool, isPlaying: Bool, canPlay: Bool,
                        canReplay: Bool) -> AgentChatReplayFace? {
        if isTalking { return .cancel }
        if isPreparing { return .preparing }
        if isPlaying { return .stop }
        if canPlay { return .play }
        return canReplay ? .replay : nil
    }

    /// The iPhone's labels, as the button's tooltip.
    var label: String {
        switch self {
        case .cancel: return "Cancel message"
        case .preparing: return "Preparing message"
        case .stop: return "Stop message"
        case .play: return "Play new message"
        case .replay: return "Replay message"
        }
    }

    /// Preparing draws its own spinner.
    var icon: LucideIcon? {
        switch self {
        case .cancel: return .x
        case .preparing: return nil
        case .stop: return .square
        case .play: return .play
        case .replay: return .rotateCcw
        }
    }
}

/// RR-634: the Mac's voice layer as the chat reads it, the counterpart of the
/// iPhone's `VoiceSnapshot`. The Mac speaks the replies itself, so this comes
/// from its own speech state rather than a phone's player.
struct AgentChatVoiceSnapshot: Equatable {
    /// The agent the Mac's microphone is recording a message for.
    var talking: SessionAgent?
    /// The agent whose reply plays now, and that reply's Relay command.
    var playing: SessionAgent?
    var playingCommandSeq: Int?
    /// The agent whose reply's audio is on its way, and its command.
    var preparing: SessionAgent?
    var preparingCommandSeq: Int?
    /// What each agent's playback control offers, from the speech queue:
    /// `play` while a reply waits, `stop` while one plays, `replay` after.
    var playback: [SessionAgent: SessionVoicePlayback] = [:]
}

/// RR-634: everything the Agents chat draws for the selected agent and the
/// tab strip, derived from the chat model, the agents' states and the voice
/// layer. The Mac's `AgentsScreenState`: the same status and playback rules.
struct AgentChatScreenState: Equatable {
    struct Tab: Equatable {
        let agent: SessionAgent
        let glyph: AgentChatGlyph
        /// The tab's status line, as under the iPhone's agent name.
        let status: String
    }

    /// The selected agent's newest reply waiting for Play: its bubble carries
    /// the playback beam. Play plays it and skips the agent's older ones.
    struct WaitingReply: Equatable {
        let id: AgentChatMessage.ID
        /// That agent's older waiting replies, skipped when this one plays.
        let skipping: [AgentChatMessage.ID]
    }

    var agent: SessionAgent
    var tabs: [SessionAgent: Tab]
    /// The line under the agent's name: what it is doing right now.
    var status: String
    /// The reply in the chat that is playing now, and the one preparing.
    var speakingID: AgentChatMessage.ID?
    var preparingID: AgentChatMessage.ID?
    var waiting: WaitingReply?
    /// A reply is playing, any agent's: the control reads Stop.
    var isPlaying: Bool
    var isPreparing: Bool
    /// The Mac is recording a message for the selected agent.
    var isTalking: Bool
    var isStarting: Bool
    var notRunning: Bool
    var face: AgentChatReplayFace?
    /// The agent whose speech Stop acts on: the one playing or preparing.
    var stopTarget: SessionAgent?

    /// `unheard` holds each agent's replies the Mac has not played yet, oldest
    /// first; `activities` and `workingOn` are what the phone is told
    /// (`RelayRemoteAgents.states`).
    init(agent: SessionAgent, messages: [AgentChatMessage], unheard: [SessionAgent: [AgentChatMessage.ID]],
         activities: [SessionAgent: AgentActivity], workingOn: [SessionAgent: String],
         voice: AgentChatVoiceSnapshot) {
        self.agent = agent
        let waitingAgents = Set(SessionAgent.allCases.filter { voice.playback[$0] == .play && voice.playing != $0 })
        var tabs: [SessionAgent: Tab] = [:]
        for each in SessionAgent.allCases {
            let activity = activities[each] ?? .off
            // As on the iPhone, the tab shows a waiting reply's purple glyph
            // while the status line reads the agent's own state.
            let glyph = Self.glyph(for: each, activity: activity, voice: voice, waiting: waitingAgents)
            let own = Self.glyph(for: each, activity: activity, voice: voice, waiting: [])
            tabs[each] = Tab(agent: each, glyph: glyph,
                             status: Self.status(glyph: own, workingOn: workingOn[each],
                                                 replyWaiting: waitingAgents.contains(each),
                                                 starting: activity == .starting))
        }
        self.tabs = tabs
        status = tabs[agent]?.status ?? "Not running"

        let speaking = voice.playing == agent ? Self.reply(for: voice.playingCommandSeq, in: messages) : nil
        let preparing = voice.preparing == agent && speaking == nil
            ? Self.reply(for: voice.preparingCommandSeq, in: messages) : nil
        speakingID = speaking
        preparingID = preparing
        let present = Set(messages.map(\.id))
        let mine = (unheard[agent] ?? []).filter { present.contains($0) && $0 != speaking && $0 != preparing }
        waiting = waitingAgents.contains(agent)
            ? mine.last.map { WaitingReply(id: $0, skipping: Array(mine.dropLast())) } : nil
        isPlaying = voice.playing != nil || activities.values.contains(.playing)
        isPreparing = voice.preparing != nil
        isTalking = voice.talking == agent
        let activity = activities[agent] ?? .off
        isStarting = activity == .starting
        // Unknown before the first refresh: no Start bar flashes in.
        notRunning = activities[agent] == .off && !isTalking
        let canPlay = waitingAgents.contains(agent)
        let canReplay = voice.playback[agent] == .replay
        face = notRunning ? nil : AgentChatReplayFace.resolve(isTalking: isTalking, isPreparing: isPreparing,
                                                              isPlaying: isPlaying, canPlay: canPlay,
                                                              canReplay: canReplay)
        stopTarget = voice.playing ?? voice.preparing
            ?? activities.first(where: { $0.value == .playing })?.key
    }

    /// The Mac's own talking and playback win over the agent's state, and a
    /// reply waiting for Play shows the purple playing glyph, as the notch's
    /// `.messageWaiting` does.
    static func glyph(for agent: SessionAgent, activity: AgentActivity, voice: AgentChatVoiceSnapshot,
                      waiting: Set<SessionAgent>) -> AgentChatGlyph {
        if voice.talking == agent { return .listening }
        if voice.playing == agent || voice.preparing == agent || waiting.contains(agent) { return .playing }
        return .glyph(activity)
    }

    /// The iPhone's order (`AgentsScreenState.status`): talking and playback
    /// first, then an agent still starting up, then what its agent card says
    /// it is working on, then its state.
    static func status(glyph: AgentChatGlyph, workingOn: String?, replyWaiting: Bool,
                       starting: Bool = false) -> String {
        switch glyph {
        case .listening: return "Listening"
        case .playing: return "Playing reply"
        case .off: return "Not running"
        case .working, .ready:
            if starting { return "Starting up" }
            if let workingOn, !workingOn.isEmpty { return workingOn }
            if replyWaiting { return "New reply" }
            return glyph == .working ? "Working" : "Ready"
        }
    }

    /// The newest reply for command `seq`; the newest reply when the speech
    /// names no command. An older reply may share a seq from before a restart.
    static func reply(for seq: Int?, in messages: [AgentChatMessage]) -> AgentChatMessage.ID? {
        let replies = messages.filter { $0.role == .agent && $0.media == nil }
        if let seq { return replies.last(where: { $0.commandSeq == seq })?.id }
        return replies.last?.id
    }
}
