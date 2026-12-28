import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// Agents (21–25): the selected agent's chat, the agent tabs and the dock,
/// over the paired Mac's session (RR-540). The screen itself is
/// `AgentsScreen`; this view feeds it from the app model and routes its
/// controls to the session and the voice layer.
struct AgentsTabView: View {
    let model: AppModel
    var launch = LaunchOptions.current

    var body: some View {
        #if DEBUG
        if launch.agentsSample == "play-demo" {
            AgentsPlayDemo()
        } else if launch.agentsSample == "capped-demo" || launch.agentsSample == "queued-demo" {
            AgentsEntranceDemo(queued: launch.agentsSample == "queued-demo")
        } else if launch.agentsSample == "talk-demo" {
            AgentsTalkDemo(state: AgentsSample.ready.state)
        } else if let sample = launch.agentsSample.flatMap(AgentsSample.init(rawValue:)) {
            if let every = launch.cycleAgentsEvery {
                AgentsCycleDemo(state: sample.state, every: every)
            } else {
                AgentsScreen(state: sample.state, draft: sample.draft)
                    .environment(\.mediaSource, sample.mediaSource)
                    .environment(\.linkPreviewSource, sample.linkPreviewSource)
                    .environment(\.commandSource, sample.commandSource)
                    .environment(\.promptCardSource, sample.promptCardSource)
                    .environment(\.snippetsStartExpanded, sample == .snippetExpanded)
            }
        } else {
            live
        }
        #else
        live
        #endif
    }

    @ViewBuilder
    private var live: some View {
        if let session = model.session, let voice = model.voice {
            LiveAgentsScreen(model: model, agents: model.agents, session: session, voice: voice)
        } else {
            TabPlaceholder(title: "Agents", detail: "Pair with your Mac to talk to its agents.")
        }
    }
}

private struct LiveAgentsScreen: View {
    let model: AppModel
    let agents: AgentsModel
    let session: RemoteSession
    let voice: VoiceController

    var body: some View {
        let talkMode = TalkModePreference().mode
        let snapshot = VoiceSnapshot(isTalking: voice.isListening, transcript: voice.transcript,
                                     playingSeq: voice.isSpeaking ? voice.currentSeq : nil,
                                     waitingSeqs: voice.waitingSeqs, isPreparing: voice.isPreparing,
                                     isPlayRefused: voice.isPlayRefused, isTalkRefused: voice.isTalkRefused,
                                     microphoneNotice: voice.microphoneNotice)
        AgentsScreen(state: AgentsScreenState(agents: agents, voice: snapshot, talkMode: talkMode),
                     actions: actions(playing: agents.agent(ofSeq: snapshot.playingSeq)
                                        ?? agents.activities.first { $0.value == .playing }?.key))
            .onChange(of: MacSessionStatus(session), initial: true) { _, status in agents.update(status) }
            // RR-588: the chat's images, GIFs and videos come from the session's cache.
            .environment(\.mediaSource, MediaSource(item: { session.media[$0] }, retry: { session.retryMedia($0) },
                                                     text: { SnippetFiles.text(of: session.media[$0]) }))
            // RR-617: link cards' previews, which the Mac fetches.
            .environment(\.linkPreviewSource, LinkPreviewSource(state: { session.linkPreviews[$0] },
                                                                 imageURL: { session.linkPreviewImageURL($0) },
                                                                 request: { session.requestLinkPreview($0) }))
            // The `/` and `$` menu lists the commands and skills the Mac reports.
            .environment(\.commandSource, CommandSource(commands: { session.commandLists[$0] },
                                                         request: { session.requestCommands(agent: $0) }))
            // RR-644: the Mac chat's question, approval, picker and panel cards.
            .environment(\.promptCardSource, PromptCardSource(card: { slug in
                session.promptCards[slug].map {
                    PromptCardModel(card: $0, answering: session.promptAnswering[slug] == $0.cardId,
                                    refusal: session.promptRefusals[slug])
                }
            }, answer: { session.answerPrompt($0) }))
            // RR-559: this screen is where the user talks, so the speech model
            // loads when it comes up, and again when the composer takes focus.
            .onAppear { model.isVoiceSurfaceShown = true }
            .onDisappear { model.isVoiceSurfaceShown = false }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                model.speechLikely()
            }
    }

    private func actions(playing: String?) -> AgentsScreenActions {
        AgentsScreenActions(
            select: {
                RelayPerf.untilFrame("AgentSwitch")
                agents.select($0)
            },
            setWorkStyle: { agents.setWorkStyle($0, for: agents.selected) },
            send: { agents.send($0, files: $1) },
            upload: { try await agents.upload($0, name: $1, progress: $2) },
            talk: { command in
                switch command {
                case .start:
                    // The talk button is disabled until the agent is running; this backs it up.
                    guard !agents.isStarting(agents.selected), !agents.isStopped(agents.selected) else { return }
                    voice.pressToTalkBegan(agent: agents.selected)
                case .send: voice.pressToTalkEnded()
                case .none: break
                }
            },
            cancelTalk: { voice.cancelTalking() },
            play: { voice.play(seq: $0.seq, skipping: $0.skipping) },
            stop: {
                // Silence the phone, and stop the selected agent and the one playing.
                var targets = [agents.selected]
                if let playing, playing != agents.selected { targets.append(playing) }
                voice.stop(agents: targets)
            },
            replay: {
                if voice.replay(agent: agents.selected) { agents.replayRequested(for: agents.selected) }
            },
            start: { agents.start(agents.selected) },
            retry: {
                if case .waiting = session.state { session.retryNow() } else { session.start() }
            }
        )
    }
}

/// A tab's placeholder body: its name and one line under it.
struct TabPlaceholder: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(spacing: 8) {
            Text(title).relayTextStyle(.titleL).foregroundStyle(RelayColor.neutral10)
            if let detail {
                Text(detail).relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if DEBUG
/// Debug (`--agents-sample=talk-demo`): talks a message, releases and sends
/// it as the live voice layer does, on a loop, so the dock can be recorded.
private struct AgentsTalkDemo: View {
    @State var state: AgentsScreenState

    var body: some View {
        AgentsScreen(state: state)
            .task {
                let words = "Could you put the latest build in my Applications as well and then check the tabs".split(separator: " ")
                let base = state.feed
                while !Task.isCancelled {
                    state.feed = base
                    try? await Task.sleep(for: .seconds(1))
                    state.isTalking = true
                    for count in 1...words.count {
                        try? await Task.sleep(for: .seconds(0.08))
                        state.transcript = words.prefix(count).joined(separator: " ")
                    }
                    try? await Task.sleep(for: .seconds(0.4))
                    // Released: listening ends at once; the transcript clears
                    // and the message files once the recogniser finishes.
                    state.isTalking = false
                    try? await Task.sleep(for: .seconds(0.5))
                    state.feed.append(ChatMessage(role: .user, text: state.transcript, date: .now))
                    state.transcript = ""
                    state.isPreparing = true
                    try? await Task.sleep(for: .seconds(1.5))
                    state.isPreparing = false
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}

/// Debug (`--agents-sample=capped-demo` or `queued-demo`, RR-589): a full
/// chat, `ChatStore.limit` rows, taking new rows on a loop so their entrance
/// can be recorded. capped-demo takes a typed message and its reply;
/// queued-demo takes replies in Queue mode, each arriving while the one
/// before waits for Play.
private struct AgentsEntranceDemo: View {
    @State private var state: AgentsScreenState
    let queued: Bool

    init(queued: Bool) {
        self.queued = queued
        var state = AgentsSample.ready.state
        state.waiting = nil
        let start = Date.now.addingTimeInterval(-3600)
        state.feed = (0..<ChatStore.limit).map { index in
            index.isMultiple(of: 2)
                ? ChatMessage(role: .user, text: "Earlier request \(index / 2 + 1).", date: start)
                : ChatMessage(role: .agent, text: "Done. That one is merged and the build is in Applications.",
                              date: start, seq: index)
        }
        _state = State(initialValue: state)
    }

    var body: some View {
        AgentsScreen(state: state)
            .task {
                var seq = 1000
                var waiting: [Int] = []
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.5))
                    if !queued {
                        append(ChatMessage(role: .user, text: "Cut a release once that is merged.", date: .now))
                        try? await Task.sleep(for: .seconds(1.5))
                    }
                    seq += 1
                    append(ChatMessage(role: .agent, text: queued
                                           ? "Reply \(seq - 1000) is waiting for Play."
                                           : "Merged. 0.8.2 is building and goes in Applications when it’s done.",
                                       date: .now, seq: seq))
                    if queued {
                        waiting = Array((waiting + [seq]).suffix(3))
                        state.waiting = .init(seq: seq, skipping: Set(waiting.dropLast()))
                    }
                }
            }
    }

    private func append(_ message: ChatMessage) {
        state.feed = ChatStore.capped(state.feed + [message])
    }
}

/// Debug: the sample screen switching agents on a timer (`--cycle-agents`).
private struct AgentsCycleDemo: View {
    @State var state: AgentsScreenState
    let every: Double

    var body: some View {
        AgentsScreen(state: state)
            .task {
                let order = ["puck", "sky", "isabella", "george"]
                while !Task.isCancelled {
                    for slug in order {
                        try? await Task.sleep(for: .seconds(every))
                        withAnimation(RelayMotion.move) {
                            state.selected = slug
                            state.name = state.tabs.first { $0.slug == slug }?.name ?? slug
                        }
                    }
                }
            }
    }
}
#endif
