import Foundation

/// Whether replies are spoken while the app is in the background or the phone
/// is locked (Settings › Voice › Background playback, RR-568), stored in
/// `UserDefaults`. Off unless the user turned it on.
struct BackgroundPlaybackPreference {
    static let key = "backgroundPlayback"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isOn: Bool {
        get { defaults.bool(forKey: Self.key) }
        nonmutating set { defaults.set(newValue, forKey: Self.key) }
    }
}
