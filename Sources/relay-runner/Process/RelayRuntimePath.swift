import Darwin
import Foundation

/// RR-574: Relay's fixed sockets and the daemon's port file carry the account's
/// uid (`/tmp/relay_actions-501.sock`), so two accounts on one Mac never bind,
/// connect to or read each other's. Every Relay component, in Swift, Rust and
/// the shell scripts, derives the same names.
enum RelayRuntimePath {
    static func perUser(_ name: String, uid: uid_t = getuid()) -> String {
        let stem = (name as NSString).deletingPathExtension
        let pathExtension = (name as NSString).pathExtension
        return "/tmp/\(stem)-\(uid).\(pathExtension)"
    }

    static let actionsSocket = perUser("relay_actions.sock")
    static let sessionControlSocket = perUser("relay_session_control.sock")
    static let remoteSocket = perUser("relay_remote.sock")
    static let remotePairSocket = perUser("relay_remote_pair.sock")
    static let bridgeSocket = perUser("voice_bridge.sock")
    static let voiceStateSocket = perUser("voice_state.sock")
    static let ttsControlSocket = perUser("tts_control.sock")
    static let tutorialTTSControlSocket = perUser("relay_tutorial_tts_control.sock")
    static let orchestratorPortFile = perUser("relay_orchestrator.port")
}
