import Foundation

/// What shows beside an agent's chat (user, 2026-12-15; it was GUI | TUI):
/// its live terminal or the browser. The terminal stays mounted and running
/// either way, so switching never restarts it or loses its scrollback. A
/// GUI or TUI choice saved before reads as the terminal.
enum WorkspaceTerminalMode: String, CaseIterable, Equatable {
    case terminal
    case browser

    var title: String {
        switch self {
        case .terminal: return "Terminal"
        case .browser: return "Browser"
        }
    }

    var toggled: WorkspaceTerminalMode { self == .terminal ? .browser : .terminal }
}

/// Each agent's mode, remembered across relaunches. An agent that never chose
/// one shows its terminal.
struct WorkspaceTerminalModeStore {
    static let keyPrefix = "workspaceTerminalMode."

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func mode(for agent: SessionAgent) -> WorkspaceTerminalMode {
        defaults.string(forKey: Self.keyPrefix + agent.slug).flatMap(WorkspaceTerminalMode.init(rawValue:)) ?? .terminal
    }

    func set(_ mode: WorkspaceTerminalMode, for agent: SessionAgent) {
        defaults.set(mode.rawValue, forKey: Self.keyPrefix + agent.slug)
    }

    func all() -> [SessionAgent: WorkspaceTerminalMode] {
        Dictionary(uniqueKeysWithValues: SessionAgent.allCases.map { ($0, mode(for: $0)) })
    }
}
