import Foundation
import RelayRemoteKit

/// RR-557: what one press of "Talk to Relay" does (the Action button, the Talk
/// control, the App Shortcut). It always toggles, whatever the talk mode: a
/// hardware press cannot be held through an intent.
enum TalkAction {
    /// What the app knows at the press.
    struct Context: Equatable {
        var isTalking: Bool
        var isPaired: Bool
        var remoteMode: Bool
        /// The Mac's link as far as the app knows it (`reachability(phase:sessionIdle:)`).
        var reachability: AgentsModel.Reachability
        /// The agent tab on screen.
        var selected: String
        /// The Action Button Agent.
        var trigger: String
        var triggerStopped: Bool
        var triggerStarting: Bool
        /// A reply is playing on the phone.
        var isPlaying: Bool
        var talkMode: TalkMode
        /// RR-671: this phone is recording a note, which has the microphone.
        var isRecordingNote = false
    }

    enum Refusal: Equatable {
        case notPaired
        case takingNotes
        /// The Mac owns the microphone (Remote mode off).
        case remoteModeOff
        case unreachable
        case appNotRunning
    }

    struct Start: Equatable {
        let agent: String
        /// Another agent's tab was on screen.
        var switchesTab = false
        /// The agent is stopped: ask the Mac to start it. Listening starts at
        /// once and the message waits until the agent is running.
        var startsAgent = false
        /// A reply is playing: stop it, as tapping Talk does.
        var stopsPlayback = false
    }

    enum Plan: Equatable {
        case start(Start)
        /// Talking already, including a press still starting: stop and send
        /// whatever was captured (an empty capture sends nothing).
        case stopAndSend
        /// Opens the app on its connection message with an error haptic, without listening.
        case refuse(Refusal)
    }

    static func decide(_ context: Context) -> Plan {
        // Talk mode does not matter: the action always toggles.
        if context.isTalking { return .stopAndSend }
        guard context.isPaired else { return .refuse(.notPaired) }
        guard !context.isRecordingNote else { return .refuse(.takingNotes) }
        guard context.remoteMode else { return .refuse(.remoteModeOff) }
        switch context.reachability {
        case .unreachable: return .refuse(.unreachable)
        case .appNotRunning: return .refuse(.appNotRunning)
        case .reachable: break
        }
        return .start(Start(agent: context.trigger,
                            switchesTab: context.selected != context.trigger,
                            startsAgent: context.triggerStopped && !context.triggerStarting,
                            stopsPlayback: context.isPlaying))
    }

    /// The link as the press sees it. A session not tried yet (a cold launch,
    /// or back from the background) or still connecting counts as reachable:
    /// the phone listens and the message waits for the connection. Only a
    /// failed attempt refuses.
    static func reachability(phase: MacSessionStatus.Phase, sessionIdle: Bool) -> AgentsModel.Reachability {
        switch phase {
        case .unreachable: return sessionIdle ? .reachable : .unreachable
        case .appNotRunning: return .appNotRunning
        case .connecting, .noSession, .starting, .ready, .failed: return .reachable
        }
    }
}
