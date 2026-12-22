import SwiftUI

/// What an agent's session is doing while it starts, for the line under its
/// orb: read from the session's phase and the events its launcher records.
enum AgentStartStep: Hashable {
    /// Asked for; an earlier process may still be closing.
    case settingUp
    /// The provider's CLI is checked for an update.
    case updating
    /// The launcher checks the sign-in and the agent's Relay tools.
    case tools
    /// The provider waits for the person to sign in, in the terminal.
    case signIn
    /// The voice bridge starts and loads its models.
    case voice
    /// The provider's own process is opening.
    case provider
    /// The provider is up and loads its conversation.
    case conversation

    /// The step the launcher's events have reached; nil before its first.
    init?(events: String) {
        var step: AgentStartStep?
        for line in events.split(separator: "\n") {
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) else { continue }
            switch (event.stage, event.outcome) {
            case ("launcher_start", _): step = .tools
            case ("provider_login", "started"): step = .signIn
            case ("provider_login", _): step = .tools
            case ("launchd_bridge_submission", _): step = .voice
            case ("provider_spawn", _): step = .provider
            case ("provider_session_start", _): step = .conversation
            default: break
            }
        }
        guard let step else { return nil }
        self = step
    }

    private struct Event: Decodable {
        var stage: String
        var outcome: String
    }

    /// What is happening and what is being loaded, in a line.
    func text(agent: String, provider: String, resumes: Bool) -> String {
        switch self {
        case .settingUp: return "Getting \(agent)'s session ready"
        case .updating: return "Making sure \(provider) is up to date"
        case .tools: return "Connecting screen control and tickets"
        case .signIn: return "Finish signing in to \(provider) in the terminal"
        case .voice: return "Loading \(agent)'s voice"
        case .provider: return "Opening \(agent)'s session in \(provider)"
        case .conversation: return resumes ? "Picking up where you left off" : "Opening a new conversation"
        }
    }
}

/// The line under a starting agent's orb. Each step replaces the one before
/// in place.
struct AgentStartStatusLabel: View {
    let status: String

    var body: some View {
        RelaySwap(status, style: .text, alignment: .top) { status in
            Text(status)
                .font(AppTypography.font(.supporting))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityAddTraits(.updatesFrequently)
    }
}
