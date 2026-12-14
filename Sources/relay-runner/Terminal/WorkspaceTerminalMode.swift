import Foundation

/// RR-556: what an agent's Workspace terminal panel shows. RR-632: `chat` is
/// the chat beside the live terminal (layout B); `terminal` is the terminal
/// alone, full width. The terminal stays mounted and running in both, so
/// switching never restarts it or loses its scrollback. The raw values are
/// the RR-556 GUI | TUI ones, so each agent's saved choice carries over.
enum WorkspaceTerminalMode: String, CaseIterable, Equatable {
    case chat = "gui"
    case terminal = "tui"

    var title: String {
        switch self {
        case .chat: return "Chat"
        case .terminal: return "Terminal"
        }
    }

    var toggled: WorkspaceTerminalMode { self == .chat ? .terminal : .chat }
}

/// Each agent's mode, remembered across relaunches. An agent that never chose
/// one shows the chat.
struct WorkspaceTerminalModeStore {
    static let keyPrefix = "workspaceTerminalMode."

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func mode(for agent: SessionAgent) -> WorkspaceTerminalMode {
        defaults.string(forKey: Self.keyPrefix + agent.slug).flatMap(WorkspaceTerminalMode.init(rawValue:)) ?? .chat
    }

    func set(_ mode: WorkspaceTerminalMode, for agent: SessionAgent) {
        defaults.set(mode.rawValue, forKey: Self.keyPrefix + agent.slug)
    }

    func all() -> [SessionAgent: WorkspaceTerminalMode] {
        Dictionary(uniqueKeysWithValues: SessionAgent.allCases.map { ($0, mode(for: $0)) })
    }
}
