import Foundation

/// RR-556: what an agent's Workspace terminal panel shows. `gui` is the chat;
/// `tui` is the embedded terminal, which stays mounted and running under the
/// chat, so switching never restarts it or loses its scrollback.
enum WorkspaceTerminalMode: String, CaseIterable, Equatable {
    case gui
    case tui

    var title: String {
        switch self {
        case .gui: return "GUI"
        case .tui: return "TUI"
        }
    }

    var accessibilityName: String {
        switch self {
        case .gui: return "Chat"
        case .tui: return "Terminal"
        }
    }

    var toggled: WorkspaceTerminalMode { self == .gui ? .tui : .gui }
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
        defaults.string(forKey: Self.keyPrefix + agent.slug).flatMap(WorkspaceTerminalMode.init(rawValue:)) ?? .gui
    }

    func set(_ mode: WorkspaceTerminalMode, for agent: SessionAgent) {
        defaults.set(mode.rawValue, forKey: Self.keyPrefix + agent.slug)
    }

    func all() -> [SessionAgent: WorkspaceTerminalMode] {
        Dictionary(uniqueKeysWithValues: SessionAgent.allCases.map { ($0, mode(for: $0)) })
    }
}
