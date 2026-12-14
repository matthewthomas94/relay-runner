import AppKit

/// RR-472: Command-T and Command-W on the Workspace Terminal tab. Routing is
/// pure so the rules are testable; the board overlay's key monitor applies it
/// before SwiftTerm sees the key, so neither shortcut reaches the PTY.
/// RR-556: Command-J switches the selected agent's panel between the chat
/// and the terminal. It is free in the terminal's own key commands and is
/// not Command-T or an agent-switch shortcut (Shift-Option, Shift-Control).
/// RR-632: Command-L puts keyboard focus in the chat box.
enum PMTabShortcut: Equatable {
    case open, close, toggleMode, focusChat

    enum Action: Equatable {
        /// Not ours: the key behaves as it does today.
        case passThrough
        /// RR-523: opens the "+" agent menu and starts nothing itself; with
        /// all four running it shows the limit message.
        case openAgentMenu
        case closeTab
        /// Stopping the last live agent ends the session, so ask first.
        case confirmEndSession
        /// RR-556: show the chat instead of the terminal, or the reverse.
        case toggleMode
        /// RR-632: keyboard focus to the chat box.
        case focusChat
    }

    /// Plain Command-T / Command-W / Command-J / Command-L only.
    init?(event: NSEvent) {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              !event.isARepeat else { return nil }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "t": self = .open
        case "w": self = .close
        case "j": self = .toggleMode
        case "l": self = .focusChat
        default: return nil
        }
    }

    static func route(
        _ shortcut: PMTabShortcut,
        terminalTabShowing: Bool,
        sessionRunning: Bool,
        liveTabCount: Int
    ) -> Action {
        guard terminalTabShowing, sessionRunning else { return .passThrough }
        switch shortcut {
        case .open: return .openAgentMenu
        case .close: return liveTabCount <= 1 ? .confirmEndSession : .closeTab
        case .toggleMode: return .toggleMode
        case .focusChat: return .focusChat
        }
    }
}

extension AppState {
    /// Apply a routed shortcut; true when the key was consumed.
    @MainActor
    func performPMTabShortcut(_ shortcut: PMTabShortcut, terminalTabShowing: Bool) -> Bool {
        let action = PMTabShortcut.route(
            shortcut,
            terminalTabShowing: terminalTabShowing,
            sessionRunning: sessionRegistry.hasLiveSessions,
            liveTabCount: sessionRegistry.liveContextIDs.count
        )
        switch action {
        case .passThrough:
            return false
        case .openAgentMenu:
            requestAgentAddMenu()
        case .closeTab:
            stopPMTab(activeContext.id)
        case .toggleMode:
            toggleTerminalMode()
        case .focusChat:
            return focusChatBox()
        case .confirmEndSession:
            // Not inside the key monitor: a modal alert needs a clean event turn.
            DispatchQueue.main.async { [weak self] in
                let alert = NSAlert()
                alert.messageText = "End the session?"
                alert.informativeText = "Stopping the last agent ends the session. Its conversation is kept."
                alert.addButton(withTitle: "End Session")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn, let self {
                    self.stopPMTab(self.activeContext.id)
                }
            }
        }
        return true
    }
}
