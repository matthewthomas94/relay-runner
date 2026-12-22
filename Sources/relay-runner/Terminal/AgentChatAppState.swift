import Foundation

/// RR-556: what the Workspace chat needs from the app: which agent's panel
/// shows, each live session's state, and where keyboard focus goes.
extension AppState {
    /// The agent whose panel the Workspace terminal shows.
    var terminalPanelAgent: SessionAgent { SessionAgent(context: activeContext) }

    /// Settings > Interface: the Agents page shows the terminal where the
    /// chat would be (user, 2026-12-15).
    var terminalInsteadOfChat: Bool { config.awareness.terminal_instead_of_chat }

    /// The selected agent's session is on its way: from the click that starts
    /// it, before its process exists, until it takes messages.
    var panelSessionStarting: Bool {
        switch embeddedTerminal.phase {
        case .preparing, .starting: return true
        case .running, .external: return false
        case .idle, .ended, .exited, .failed: return isLaunchingSession
        }
    }

    /// What the selected agent's start is doing now, for the line under its orb.
    var panelStartStatus: String? {
        guard panelSessionStarting else { return nil }
        let session = embeddedTerminal
        let step = session.phase.isActive ? session.startStep ?? .settingUp : .settingUp
        return step.text(agent: terminalPanelAgent.name, provider: config.general.provider.displayName,
                         resumes: resumingContextIDs.contains(activeContext.id))
    }

    /// The chat's text box keeps the keyboard while a session runs; clicking
    /// the browser still focuses it. With no session, or with the terminal in
    /// the chat's place, the terminal takes it.
    func focusTerminalPanel() {
        if sessionRegistry.hasLiveSessions, !terminalInsteadOfChat {
            agentChatFocusRequest += 1
        } else {
            embeddedTerminal.focus()
        }
    }

    /// RR-632: Command-L puts keyboard focus in the chat box. False, leaving
    /// the key alone, while no session shows a chat box.
    func focusChatBox() -> Bool {
        guard sessionRegistry.hasLiveSessions, !terminalInsteadOfChat else { return false }
        agentChatFocusRequest += 1
        return true
    }

    /// A web page or HTML file opens in `agent`'s browser, by default the
    /// agent whose panel shows, and that agent's right side turns to it.
    @MainActor func openInAgentBrowser(_ url: URL, agent: SessionAgent? = nil) {
        let agent = agent ?? terminalPanelAgent
        AgentBrowser.of(agent).open(url)
        AgentPaneChoices.shared.choose(agent, terminal: false)
    }

    /// RR-651: how `agent`'s orb in the browser pane moves, by its Settings
    /// card's rules; the chat's cues refine it on every frame.
    func agentOrbActivity(_ agent: SessionAgent, now: Date) -> ParticleFieldRenderer.OrbActivity {
        if agent == terminalPanelAgent, panelSessionStarting { return .starting }
        guard let status = agentStatuses.first(where: { $0.agent == agent }) else { return .stopped }
        return SettingsAgentPresentation.activity(
            status, state: stateMachine.state,
            hasWorkingProgress: stateMachine.currentWorkingProgress(now: now) != nil
        )
    }

    /// The agent waits on its terminal, which shows on the right until it is
    /// answered: give it the keys.
    func showTerminalForAnswer() {
        embeddedTerminal.focus()
    }

    /// Starts the chat's refresh of the live sessions; called once with the overlay.
    func startAgentChat() {
        agentChat.activeAgent = { [weak self] in
            guard let self, self.sessionRegistry.isLive(self.activeContext.id) else { return nil }
            return self.terminalPanelAgent
        }
        // RR-634: the agents' states and the Mac's voice, for the status
        // line, the tab glyphs and the playback control.
        agentChat.agentStateSource = { [weak self] in self?.agentChatAgentStates ?? AgentChatAgentStates() }
        agentChat.promptTerminal = { [weak self] agent in self?.liveSession(of: agent) }
        agentChat.start { [weak self] in self?.agentChatSessions ?? [] }
        // RR-633: the text box's mic dictates through the session's own
        // speech engine, which writes nothing to the voice pipe meanwhile.
        agentChat.dictationSource = { [weak self] in
            guard let self else { return (nil, "Speech-to-text is not running.") }
            return Self.chatDictationSource(microphoneGranted: self.permissions.microphone == .granted,
                                            engine: self.sttEngine)
        }
    }

    /// The engine the chat dictates with, or why there is none.
    static func chatDictationSource(microphoneGranted: Bool, engine: STTEngine?)
        -> (source: AgentChatDictationSource?, reason: String?) {
        guard microphoneGranted else {
            return (nil, "Relay Runner needs microphone access. Turn it on in System Settings, Privacy & Security, Microphone.")
        }
        guard let engine else { return (nil, "Speech-to-text is not running.") }
        return (engine, nil)
    }

    /// RR-636: the agent's live session, whose terminal its cards answer through.
    func liveSession(of agent: SessionAgent) -> EmbeddedTerminalSession? {
        sessionRegistry.sessions.first {
            SessionAgent(contextID: $0.key) == agent && sessionRegistry.isLive($0.key)
        }?.value
    }

    /// One snapshot per agent with a tab or a live session. An agent has one
    /// session at a time; a live one wins over a finished one of another context.
    var agentChatSessions: [AgentChatSessionSnapshot] {
        var snapshots: [SessionAgent: AgentChatSessionSnapshot] = [:]
        var liveAgents: Set<SessionAgent> = []
        for (contextID, session) in sessionRegistry.sessions {
            let live = sessionRegistry.isLive(contextID)
            guard live || pmTabIDs.contains(contextID), let agent = SessionAgent(contextID: contextID),
                  !liveAgents.contains(agent) else { continue }
            if live { liveAgents.insert(agent) }
            let spool = live ? sessionRegistry.spool(for: contextID) : nil
            let signals = AgentTerminalNeed.Signals(session: session)
            // RR-636: the screen is read while something replaces the input
            // box, and while a card waits, to see how the terminal answered.
            let readsScreen = live && (signals.promptOnScreen != true || agentChat.promptCards[agent] != nil)
            // Claude Code's mode line is under its input box, so its screen
            // is read while the box shows too.
            let readsMode = live && session.promptStyle == .claude
            let screen = readsScreen || readsMode ? session.readPromptScreen() : nil
            snapshots[agent] = AgentChatSessionSnapshot(
                agent: agent,
                journalPath: spool?.chatJournal,
                statusPath: live && session.promptStyle == .claude ? spool?.providerStatus : nil,
                turnActive: spool.map { ProcessManager.providerTurnActive(forSpoolFile: $0.providerSessionID) } ?? false,
                signals: signals,
                promptStyle: live ? session.promptStyle : nil,
                screen: readsScreen ? screen : nil,
                permissionMode: readsMode ? screen.flatMap(AgentChatPermissionMode.parse) : nil,
                bindingPath: spool.flatMap { nativeBindingPath(spoolFile: $0.providerSessionID) }
            )
        }
        return SessionAgent.allCases.compactMap { snapshots[$0] }
    }
}

extension AppState {
    /// The native binding of the session whose transport id the spool file holds.
    func nativeBindingPath(spoolFile: String) -> String? {
        guard let id = (try? String(contentsOfFile: spoolFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        return nativeBindingPath(transportSessionID: id)
    }
}

/// RR-636: a session's terminal is where its prompt cards are answered.
extension EmbeddedTerminalSession: AgentPromptTerminal {}
