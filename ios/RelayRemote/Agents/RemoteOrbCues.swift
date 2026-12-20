import RelayAgentOrb
import RelayRemoteProtocol

/// RR-649: each agent's orb cue on the phone. The Mac's chat maps its
/// events to the orb's states and moments (RR-648's `AgentOrbEvents`) and
/// sends the result in `session_state.agents[].orb`; the phone plays that
/// cue as it is, so both apps' orbs follow the same rules. Only the phone's
/// own voice is added on top (`state(_:talking:playing:)`).
struct RemoteOrbCues: Equatable {
    private(set) var cues: [String: AgentOrbCue] = [:]
    /// The Mac's newest pulse serial per agent, so each moment plays once.
    private var macPulses: [String: Int] = [:]

    func cue(_ slug: String) -> AgentOrbCue { cues[slug] ?? AgentOrbCue(state: .idle) }

    /// Takes one agent's entry from the Mac's report. A moment plays when
    /// the Mac's serial changes, never the one first seen (it may be long
    /// past), and a lower serial after a Mac restart counts as a change. A
    /// Mac without `orb` gives only the state its activity implies.
    mutating func update(_ slug: String, orb: AgentOrbStatus?, activity: AgentActivity) {
        var cue = cues[slug] ?? AgentOrbCue()
        cue.state = orb.flatMap { AgentOrbState(rawValue: $0.state) } ?? Self.state(activity)
        cue.hold = orb?.hold.flatMap(AgentOrbMoment.init(rawValue:))
        if let pulse = orb?.pulse {
            if let seen = macPulses[slug], seen != pulse,
               let moment = orb?.moment.flatMap(AgentOrbMoment.init(rawValue:)) {
                cue.post(moment)
            }
            macPulses[slug] = pulse
        }
        cues[slug] = cue
    }

    /// An older Mac's per-agent activity as an orb state.
    static func state(_ activity: AgentActivity) -> AgentOrbState {
        switch activity {
        case .off: return .stopped
        case .starting, .ready: return .idle
        case .working: return .thinking
        case .listening: return .listening
        case .playing: return .responding
        }
    }

    /// The cue an orb shows: the phone's own voice wins, as the Mac's voice
    /// does on the Mac (`AgentOrbEvents.state`).
    static func shown(_ cue: AgentOrbCue, talking: Bool, playing: Bool) -> AgentOrbCue {
        var cue = cue
        if talking {
            cue.state = .listening
        } else if playing {
            cue.state = .responding
        }
        return cue
    }
}
