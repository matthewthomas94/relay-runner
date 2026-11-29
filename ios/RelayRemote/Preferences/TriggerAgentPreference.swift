import Foundation

/// RR-557: the agent the Action button, the Talk control and the "Talk to
/// Relay" shortcut talk to (Settings › Voice › Action Button Agent), stored in
/// `UserDefaults` like `TalkModePreference`. Puck unless the user chose another.
struct TriggerAgentPreference {
    static let key = "triggerAgent"
    static let defaultAgent = "puck"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var agent: String {
        get {
            defaults.string(forKey: Self.key).flatMap { AgentsModel.slugs.contains($0) ? $0 : nil } ?? Self.defaultAgent
        }
        nonmutating set {
            guard AgentsModel.slugs.contains(newValue) else { return }
            defaults.set(newValue, forKey: Self.key)
        }
    }
}
