import os
import UIKit

/// RR-578: what the app does about the background (scene phases, the audio
/// hold, interruptions and closing the channel), in the unified log under
/// `com.relayrunner.remote`, category `lifecycle`, next to the transport's
/// connection events. Like `RemoteLogger`, callers pass fixed event names and
/// non-sensitive values (flags, states, error codes) only, never reply text.
enum LifecycleLog {
    private static let logger = Logger(subsystem: "com.relayrunner.remote", category: "lifecycle")

    static func note(_ event: String) {
        logger.notice("\(event, privacy: .public)")
    }

    /// RR-616: UIKit's application state, which also covers a launch iOS
    /// made in the background (no scene phase change).
    @MainActor
    static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }
}
