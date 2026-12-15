import Foundation

/// RR-556: what the Workspace chat needs from the app: which agent's panel
/// shows, each live session's state, and where keyboard focus goes.
extension AppState {
    /// The agent whose panel the Workspace terminal shows.
    var terminalPanelAgent: SessionAgent { SessionAgent(context: activeContext) }

    /// The selected agent's panel mode. Without a running session the panel
    /// is the terminal's empty state, which has the Start control.
    var terminalPanelMode: WorkspaceTerminalMode {
        sessionRegistry.hasLiveSessions ? agentChat.mode(for: terminalPanelAgent) : .terminal
    }

    func setTerminalPanelMode(_ mode: WorkspaceTerminalMode) {
        guard sessionRegistry.hasLiveSessions else { return }
        agentChat.setMode(mode, for: terminalPanelAgent)
        focusTerminalPanel()
    }

    /// Command-J: the browser beside the chat instead of the terminal, or the reverse.
    func toggleTerminalMode() {
        setTerminalPanelMode(terminalPanelMode.toggled)
    }

    /// The chat's text box keeps the keyboard while a session runs, whichever
    /// pane is beside it; clicking the terminal or the browser still focuses
    /// it. With no session the terminal's empty state takes it.
    func focusTerminalPanel() {
        if sessionRegistry.hasLiveSessions {
            agentChatFocusRequest += 1
        } else {
            embeddedTerminal.focus()
        }
    }

    /// RR-632: Command-L puts keyboard focus in the chat box. False, leaving
    /// the key alone, while no session shows a chat box.
    func focusChatBox() -> Bool {
        guard sessionRegistry.hasLiveSessions else { return false }
        agentChatFocusRequest += 1
        return true
    }

    /// A web page or HTML file from the chat opens in the browser beside it.
    @MainActor func openInAgentBrowser(_ url: URL) {
        AgentBrowser.shared.open(url)
        setTerminalPanelMode(.browser)
    }

    /// The agent waits on its terminal: show it, with its input, and give it the keys.
    func showTerminalForAnswer() {
        setTerminalPanelMode(.terminal)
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
