import Foundation
import Observation

/// RR-659: gets the lip-reading model when the user chooses True Whisper's
/// sentences mode, and turns the mode on once every file is in place. The
/// choice is remembered until then, so a download the app's quit or a failure
/// cut short goes on at the next launch. Use from the main thread.
@Observable
final class LipReadingModelInstall {
    /// What the user chose while the files were missing.
    enum Choice: String {
        /// Sentences mode, with True Whisper left on or off as it is.
        case sentences
        /// Sentences mode, and True Whisper on.
        case sentencesOn
    }

    struct Environment {
        var currentConfig: () -> SttConfig
        var apply: (SttConfig) -> Void
        /// Stops the lip-reading service, which holds the files open.
        var stopService: () -> Void
        /// False while voice input must stay the microphone: during onboarding,
        /// whose tutorial teaches speaking, and without camera access, when True
        /// Whisper could hear nothing. The choice waits for `resumeIfChosen`.
        var canTurnOn: () -> Bool = { true }
        var defaults: UserDefaults = .standard
    }

    static let choiceKey = "trueWhisperSentencesChoice"

    let download: VoiceModelDownload
    /// Non-nil until the files the choice needs are in place.
    private(set) var choice: Choice? {
        didSet { environment.defaults.set(choice?.rawValue, forKey: Self.choiceKey) }
    }
    private(set) var isInstalled = false
    /// What a stopped download left on disk, or the whole model.
    private(set) var bytesOnDisk: Int64 = 0

    @ObservationIgnored private let environment: Environment

    init(environment: Environment, download: VoiceModelDownload = VoiceModelDownload(files: LipReadingModel.files())) {
        self.environment = environment
        self.download = download
        choice = environment.defaults.string(forKey: Self.choiceKey).flatMap(Choice.init)
        refresh()
    }

    func refresh() {
        isInstalled = LipReadingModel.isInstalled(download.files)
        bytesOnDisk = RelayDownloader.bytesOnDisk(download.files)
    }

    /// Downloads the files and then turns on sentences mode, and True Whisper
    /// itself when `turningOn`. Voice input stays as it is until then.
    func choose(turningOn: Bool) {
        choice = turningOn ? .sentencesOn : .sentences
        start()
    }

    /// RR-661: not now, in onboarding. True Whisper is off and nothing for it
    /// is fetched, now or at a later launch.
    func turnOff() {
        cancel()
        var config = environment.currentConfig()
        config.true_whisper = false
        if !isInstalled { config.true_whisper_mode = .commands }
        if config != environment.currentConfig() { environment.apply(config) }
    }

    /// The user turned True Whisper off while the files download.
    func leaveOff() {
        if choice != nil { choice = .sentences }
    }

    /// Continues a download that failed.
    func retry() { start() }

    /// The user went back to another mode: the mode will not change, and what
    /// was downloaded stays.
    func cancel() {
        choice = nil
        download.cancel()
        refresh()
    }

    /// At launch and when Settings opens: goes on with what the user chose.
    /// Nothing happens for a user who never chose the mode.
    func resumeIfChosen() {
        refresh()
        // A failure stays on screen until Retry or the next launch.
        if case .failed = download.state, !isInstalled { return }
        let modeLacksFiles = environment.currentConfig().true_whisper_mode == .sentences && !isInstalled
        if choice != nil || modeLacksFiles { start() }
    }

    /// Turns sentences mode off, stops the service and deletes the files.
    func remove() {
        choice = nil
        var config = environment.currentConfig()
        if config.true_whisper_mode == .sentences {
            config.true_whisper_mode = .commands
            environment.apply(config)
        }
        environment.stopService()
        download.remove()
        refresh()
    }

    private func start() {
        if case .downloading = download.state { return }
        refresh()
        guard !isInstalled else {
            finished(.success(()))
            return
        }
        download.ensure { [weak self] result in self?.finished(result) }
    }

    private func finished(_ result: Result<Void, Error>) {
        refresh()
        guard case .success = result, let choice else { return }
        guard choice == .sentences || environment.canTurnOn() else { return }
        self.choice = nil
        var config = environment.currentConfig()
        config.true_whisper_mode = .sentences
        if choice == .sentencesOn { config.true_whisper = true }
        environment.apply(config)
    }
}
