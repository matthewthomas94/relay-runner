import Foundation

/// What shows on the right of an agent's chat (user, 2026-12-15): the browser,
/// or the terminal while the agent waits on something only it can answer.
/// The terminal stays mounted and running either way.
enum WorkspaceTerminalMode: Equatable {
    case terminal
    case browser
}
