import Foundation
import RelayAgentOrb
import RelayRemoteProtocol

/// RR-648: what drives each agent's orb, from the chat and the Mac's voice.
/// The chat model posts here as it files events; every orb of that agent
/// (its Settings card, the chat's working row) reads its cue each frame.
/// Main thread only, and not observable, so a cue never redraws SwiftUI.
final class AgentOrbCues {
    static let shared = AgentOrbCues()

    private(set) var cues: [SessionAgent: AgentOrbCue] = [:]
    /// RR-649: a cue changed, so the phone's orbs hear of it at once rather
    /// than on the next once-a-second `session_state`.
    var onChange: (() -> Void)?

    func cue(_ agent: SessionAgent) -> AgentOrbCue { cues[agent] ?? AgentOrbCue() }

    func post(_ moment: AgentOrbMoment, to agent: SessionAgent) {
        cues[agent, default: AgentOrbCue()].post(moment)
        onChange?()
    }

    func set(state: AgentOrbState?, hold: AgentOrbMoment?, for agent: SessionAgent) {
        var cue = cues[agent] ?? AgentOrbCue()
        guard cue.state != state || cue.hold != hold else { return }
        cue.state = state
        cue.hold = hold
        cues[agent] = cue
        onChange?()
    }

    /// RR-649: each agent's cue as `session_state.agents` carries it to the phone.
    func remoteStatuses() -> [SessionAgent: AgentOrbStatus] {
        cues.compactMapValues(\.remoteStatus)
    }
}

extension AgentOrbCue {
    /// RR-649: the cue for the phone: its state, held moment and newest
    /// pulse. Nil until the chat has given it a state.
    var remoteStatus: AgentOrbStatus? {
        guard let state else { return nil }
        return AgentOrbStatus(state: state.rawValue, hold: hold?.rawValue,
                              moment: pulses.last?.moment.rawValue, pulse: pulses.last?.serial)
    }
}

/// RR-648: the rules from chat and voice events to the orb's states and moments.
enum AgentOrbEvents {
    /// The one-shot moment a chat event plays, if any. A tool's moment is
    /// posted when it starts, so a quick tool still shows; it holds while the
    /// tool runs (`hold`).
    static func moment(for event: AgentChatEvent) -> AgentOrbMoment? {
        switch event {
        case .userTurn, .acknowledgement:
            return .heard
        case .question:
            return .question
        case .finalMessage(let text, _, _):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .done
        case .toolStarted(let step, _):
            return AgentOrbMoment.tool(verb: step.verb)
        case .toolFinished(_, let failed, _):
            return failed ? .failed : nil
        case .status(let text, let kind, _):
            switch kind {
            case .compaction: return text == AgentChatEvent.compacting ? .compact : nil
            case .ticket: return .ticket
            case .worker: return .dispatch
            default: return nil
            }
        case .spoken, .media, .commandOutput:
            return nil
        }
    }

    /// The state an agent holds. Its voice wins; then a turn in progress is
    /// working once a tool has run in it, thinking before.
    static func state(running: Bool, starting: Bool = false, listening: Bool, speaking: Bool, working: Bool,
                      toolsThisTurn: Bool) -> AgentOrbState {
        guard running else { return .stopped }
        if starting { return .starting }
        if listening { return .listening }
        if speaking { return .responding }
        if working { return toolsThisTurn ? .working : .thinking }
        return .idle
    }

    /// What the orb holds while something lasts: a waiting permission or
    /// question card, else the newest running tool's moment.
    static func hold(card: AgentPromptCard?, messages: [AgentChatMessage]) -> AgentOrbMoment? {
        if let prompt = card?.prompt {
            if prompt.question != nil { return .question }
            if prompt.permission != nil || (prompt.picker != nil && prompt.panel == nil) { return .permission }
        }
        guard let step = runningTool(messages) else { return nil }
        return AgentOrbMoment.tool(verb: step.verb)
    }

    static func runningTool(_ messages: [AgentChatMessage]) -> AgentChatToolStep? {
        messages.last?.tools?.last { $0.state == .running }
    }

    /// Whether a tool has run since the user's newest turn.
    static func toolsThisTurn(_ messages: [AgentChatMessage]) -> Bool {
        let start = messages.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0
        return messages[start...].contains { $0.tools?.isEmpty == false }
    }

    /// The card's state: a stopped agent is stopped; its voice, read from
    /// the overlay at once, comes first; then the chat's view of its turn.
    static func cardState(activity: ParticleFieldRenderer.OrbActivity, cue: AgentOrbState?) -> AgentOrbState {
        switch activity {
        case .stopped: return .stopped
        case .starting: return .starting
        case .listening: return .listening
        case .responding: return .responding
        case .thinking:
            if let cue, cue != .idle, cue != .stopped { return cue }
            return .thinking
        case .standingBy:
            if let cue, cue != .stopped { return cue }
            return .idle
        }
    }
}

extension ParticleFieldRenderer.OrbActivity {
    /// The orb state an activity alone implies.
    var orbState: AgentOrbState {
        switch self {
        case .stopped: return .stopped
        case .starting: return .starting
        case .standingBy: return .idle
        case .listening: return .listening
        case .thinking: return .thinking
        case .responding: return .responding
        }
    }
}

extension DotMatrixStyle.Palette {
    init(_ palette: AgentOrbPalette) {
        switch palette {
        case .grey: self = .grey
        case .warm: self = .warm
        case .blue: self = .blue
        }
    }
}
