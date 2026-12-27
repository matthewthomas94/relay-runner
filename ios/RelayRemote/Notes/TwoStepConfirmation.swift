import Foundation

/// The arming rule behind Delete, a copy of the desktop's (RR-593,
/// Sources/relay-runner/Board/ConfirmDeleteButton.swift). The first press arms
/// and deletes nothing; only a second press within `armedDuration` performs.
/// A press after the window lapses arms again.
struct TwoStepConfirmation: Equatable {
    /// How long the armed "Confirm?" waits for the second press.
    static let armedDuration: TimeInterval = 4

    private(set) var armedAt: Date?

    var isArmed: Bool { armedAt != nil }

    /// Whether this press should perform the action.
    mutating func press(at now: Date = Date()) -> Bool {
        if let armedAt, now.timeIntervalSince(armedAt) < Self.armedDuration {
            self.armedAt = nil
            return true
        }
        armedAt = now
        return false
    }

    mutating func disarm() {
        armedAt = nil
    }
}
