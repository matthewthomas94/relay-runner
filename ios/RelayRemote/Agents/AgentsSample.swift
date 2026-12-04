#if DEBUG
import Foundation
import RelayRemoteProtocol

/// Debug-only sample screens for the Agents tab, opened with
/// `--stage=app --agents-sample=<name>` for simulator screenshots. Each one is
/// a reference image's state: 21 ready, 22 holding, 23 playing, 24 not-running,
/// 25 unreachable, and long-draft for the dock at five lines.
enum AgentsSample: String, CaseIterable {
    case ready, holding, playing
    case notRunning = "not-running"
    case unreachable
    case longDraft = "long-draft"

    @MainActor
    var state: AgentsScreenState {
        AgentsScreenState(agents: agents, voice: voice, talkMode: .hold)
    }

    @MainActor
    var agents: AgentsModel {
        let defaults = UserDefaults(suiteName: "relay-remote.samples") ?? .standard
        let agents = AgentsModel(store: ChatStore(directory: nil), defaults: defaults)
        agents.select(self == .notRunning ? "puck" : "george")
        let today = Calendar.current.startOfDay(for: .now)
        func at(_ hour: Int, _ minute: Int) -> Date { today.addingTimeInterval(Double(hour * 3600 + minute * 60)) }
        var george = [
            ChatMessage(role: .user, text: "Show each trail’s distance and climb on one line in the list.",
                        date: at(9, 31)),
            ChatMessage(role: .agent, text: "Done. Each row now shows distance and climb together, and long trail names wrap onto a second line.",
                        date: at(9, 33), seq: 11),
            ChatMessage(role: .status, text: "Created TJ-43 in trail-journal", date: at(9, 33), seq: 12),
            ChatMessage(role: .user, text: "Great. Run the tests once both are done.", date: at(9, 35)),
        ]
        if self == .ready || self == .playing {
            george.append(ChatMessage(role: .agent,
                                      text: "Both are merged and every test passes. I’ll start on the GPX export next.",
                                      date: at(9, 38), seq: 13))
        }
        agents.setSample(activities: ["puck": .off, "isabella": .off, "george": .ready, "sky": .working],
                         marked: [], reachability: self == .unreachable ? .unreachable : .reachable,
                         chats: ["george": george])
        return agents
    }

    var voice: VoiceSnapshot {
        var voice = VoiceSnapshot()
        switch self {
        case .ready: voice.waitingSeqs = [13]
        case .holding:
            voice.isTalking = true
            voice.transcript = "Could you add a dark mode preview to the trail card as well"
        case .playing: voice.playingSeq = 13
        case .notRunning, .unreachable, .longDraft: break
        }
        return voice
    }

    var draft: String {
        guard self == .longDraft else { return "" }
        return "Could you add a dark mode preview to the trail card as well, then check that the list, the map and the trip summary all line up with the designs before you run the tests again"
    }
}

import SwiftUI

/// `--agents-sample=play-demo`: presses Play on its own every few seconds,
/// with the playback glow behind, so the dock's Play and Replay swap and the
/// glow can be recorded in the simulator.
struct AgentsPlayDemo: View {
    @State private var playing = false
    /// One model for both states, so the messages keep their identities.
    @State private var agents = AgentsSample.ready.agents

    var body: some View {
        ZStack {
            StateGlowLayer(target: playing ? .playing : .none)
            AgentsScreen(state: AgentsScreenState(agents: agents,
                                                  voice: (playing ? AgentsSample.playing : .ready).voice,
                                                  talkMode: .hold))
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                playing = true
                try? await Task.sleep(for: .seconds(2.5))
                playing = false
            }
        }
    }
}
#endif
