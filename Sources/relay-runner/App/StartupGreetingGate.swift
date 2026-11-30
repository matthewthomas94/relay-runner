import Foundation

/// RR-565: no greeting without a session. An embedded session's bridge starts
/// with its greeting held, and the app asks for it with `__GREET__` only once
/// the provider has passed the launch gate (the terminal reports it ready).
/// RR-563's Remote mode routing still applies: with a phone in Remote mode
/// the greeting also waits for the phone's first mode report.
struct StartupGreetingGate: Equatable {
    struct Pending: Equatable {
        let key: String
        var providerReady = false
        var remoteDeviceSettled: Bool

        var isOpen: Bool { providerReady && remoteDeviceSettled }
    }

    private(set) var pending: [String: Pending] = [:]

    /// Whether a launch's greeting waits for its provider. An external
    /// Terminal session's bridge is started by the provider itself, and a
    /// recovery that keeps its bridge has no greeting of its own to hold.
    static func waitsForProvider(
        route: AppState.StartupGreetingRoute,
        startsVoiceBridge: Bool,
        embedded: Bool
    ) -> Bool {
        guard embedded else { return false }
        switch route {
        case .none: return false
        case .bridge: return startsVoiceBridge
        case .joinedBridge, .afterRemoteDevice: return true
        }
    }

    mutating func hold(contextID: String, key: String, waitsForRemoteDevice: Bool) {
        pending[contextID] = Pending(key: key, remoteDeviceSettled: !waitsForRemoteDevice)
    }

    /// The provider passed its gate. Returns the session key to greet with
    /// when nothing else holds the greeting.
    mutating func providerReady(contextID: String) -> String? {
        guard var entry = pending[contextID] else { return nil }
        entry.providerReady = true
        return release(contextID: contextID, entry)
    }

    /// The phone's first mode report from the new bridge. Returns the
    /// greetings it releases.
    mutating func remoteDeviceSettled() -> [(contextID: String, key: String)] {
        pending.keys.sorted().compactMap { contextID in
            guard var entry = pending[contextID] else { return nil }
            entry.remoteDeviceSettled = true
            return release(contextID: contextID, entry).map { (contextID, $0) }
        }
    }

    /// The session ended or failed before its provider was ready: it never greets.
    mutating func drop(contextID: String) {
        pending[contextID] = nil
    }

    private mutating func release(contextID: String, _ entry: Pending) -> String? {
        guard entry.isOpen else {
            pending[contextID] = entry
            return nil
        }
        pending[contextID] = nil
        return entry.key
    }
}
