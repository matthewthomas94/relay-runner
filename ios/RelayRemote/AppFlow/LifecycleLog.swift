import os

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
}
