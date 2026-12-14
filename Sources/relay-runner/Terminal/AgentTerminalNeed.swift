import Foundation

/// RR-556: when only the terminal can answer. The chat cannot press a key in
/// an approval prompt, pick an option, sign in or restart a provider, so it
/// shows a banner that sends the person to the terminal. Every input is a
/// signal Relay already had: the session's phase, its delivery blockers, and
/// the terminal's own prompt reader and output clock.
struct AgentTerminalNeed: Equatable {
    enum Reason: Equatable {
        /// The provider exited or failed to start.
        case stopped
        /// The provider's own screens came up before it was ready: sign-in,
        /// folder trust or another first-run step.
        case setup
        /// A message was written to the terminal and never acknowledged.
        case deliveryBlocked
        /// Something has replaced the provider's prompt box and is waiting:
        /// an approval prompt, a question or a picker.
        case prompt
    }

    enum Phase: Equatable {
        /// No session, or one the person ended: nothing to answer.
        case inactive
        case starting
        case running
        case stopped
    }

    struct Signals: Equatable {
        var phase: Phase
        /// The provider's interface is on screen while it is still starting.
        var interfaceShown = false
        var deliveryBlocked = false
        /// Whether the provider's prompt box is on screen; nil when unknown.
        var promptOnScreen: Bool?
        /// When the provider last wrote to the terminal.
        var lastOutputAt: Date?
    }

    /// A screen that is still being drawn is not waiting for anyone.
    static let quietInterval: TimeInterval = 1.5
    /// How long the prompt box must stay away before the banner shows, so a
    /// redraw between two frames never raises it.
    static let promptHold: TimeInterval = 2
    /// First-run screens usually pass on their own; the banner waits this long.
    static let setupHold: TimeInterval = 4

    private(set) var reason: Reason?
    private var promptMissingSince: Date?
    private var setupSince: Date?

    /// Takes the latest signals and returns why the terminal is needed, or nil.
    @discardableResult
    mutating func update(_ signals: Signals, now: Date) -> Reason? {
        if signals.phase != .starting || !signals.interfaceShown { setupSince = nil }
        let quiet = signals.lastOutputAt.map { now.timeIntervalSince($0) >= Self.quietInterval } ?? true
        let promptMissing = signals.phase == .running && signals.promptOnScreen == false && quiet
        if !promptMissing { promptMissingSince = nil }

        switch signals.phase {
        case .inactive:
            reason = nil
        case .stopped:
            reason = .stopped
        case .starting:
            if signals.interfaceShown {
                let since = setupSince ?? now
                setupSince = since
                reason = now.timeIntervalSince(since) >= Self.setupHold ? .setup : nil
            } else {
                reason = nil
            }
        case .running:
            if signals.deliveryBlocked {
                reason = .deliveryBlocked
            } else if promptMissing {
                let since = promptMissingSince ?? now
                promptMissingSince = since
                reason = now.timeIntervalSince(since) >= Self.promptHold ? .prompt : nil
            } else {
                reason = nil
            }
        }
        return reason
    }

    static func title(_ reason: Reason, agent: String) -> String {
        switch reason {
        case .stopped: return "\(agent) has stopped"
        case .setup, .deliveryBlocked, .prompt: return "\(agent) needs you in the terminal"
        }
    }

    static func detail(_ reason: Reason) -> String {
        switch reason {
        case .stopped: return "Its provider is not running. Start it again from the terminal."
        case .setup: return "It is waiting on a sign-in or first-run step before it can take messages."
        case .deliveryBlocked: return "A message could not be delivered. Review it in the terminal."
        case .prompt: return "It is waiting for an answer the chat cannot give, such as an approval or a choice."
        }
    }
}

extension AgentTerminalNeed.Signals {
    /// The signals of one embedded session.
    init(session: EmbeddedTerminalSession) {
        let phase: AgentTerminalNeed.Phase
        switch session.phase {
        case .idle, .ended, .external: phase = .inactive
        case .preparing, .starting: phase = .starting
        case .running: phase = .running
        case .exited, .failed: phase = .stopped
        }
        let terminal = session.terminalSignals
        self.init(
            phase: phase,
            interfaceShown: session.providerInterfaceShown,
            deliveryBlocked: session.deliveryBlocked || session.inboxRecoveryBlocker != nil,
            promptOnScreen: terminal.promptOnScreen,
            lastOutputAt: terminal.lastOutputAt
        )
    }
}
