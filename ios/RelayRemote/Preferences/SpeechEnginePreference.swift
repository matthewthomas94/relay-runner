import Foundation

/// RR-558: which recognizer turns speech into text on this iPhone
/// (Settings › Voice › Speech Recognition).
enum SpeechEngine: String, CaseIterable {
    /// Phonon 2 through FluidAudio, the Mac's default. Recommended.
    case phonon
    /// Apple's on-device `SpeechAnalyzer` (RR-421), and the fallback.
    case apple

    /// Phonon only when it was chosen and is ready; Apple otherwise, so
    /// talking always works while Phonon downloads, prepares or has failed.
    /// An explicit Apple choice is never overridden.
    static func active(preference: SpeechEngine, phononReady: Bool) -> SpeechEngine {
        preference == .phonon && phononReady ? .phonon : .apple
    }
}

/// The engine as stored in `UserDefaults`, following `TalkModePreference`.
/// Phonon 2 unless the user chose Apple. Falling back while Phonon is not
/// ready never writes here, so only the user's own choice is stored.
struct SpeechEnginePreference {
    static let key = "speechEngine"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var engine: SpeechEngine {
        get { defaults.string(forKey: Self.key).flatMap(SpeechEngine.init(rawValue:)) ?? .phonon }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}
