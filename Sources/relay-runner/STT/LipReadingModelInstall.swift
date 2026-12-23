import Foundation
import Observation

/// RR-659: gets the lip-reading model when the user chooses voice input that
/// reads sentences from the lips, and turns it on once every file is in place.
/// The choice is remembered until then, so a download the app's quit or a
/// failure cut short goes on at the next launch. `VoiceInputSwitch` is where
/// the user's choices are made. Use from the main thread.
@Observable
final class LipReadingModelInstall {
    /// What the user chose while the files were missing.
    enum Choice: String {
        /// Sentences mode, with True Whisper left on or off as it is. Only
        /// saved by versions before RR-663.
        case sentences
        /// Sentences mode, and True Whisper on.
        case sentencesOn
        /// The microphone and sentences from the lips.
        case both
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
        /// RR-662: the download the user's choice waits for has failed.
        var downloadFailed: () -> Void = {}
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

    var canTurnOn: Bool { environment.canTurnOn() }

    /// Downloads the files and then turns the choice on. Voice input stays as
    /// it is until then.
    func choose(_ choice: Choice) {
        self.choice = choice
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
        let modeLacksFiles = environment.currentConfig().true_whisper_mode != .commands && !isInstalled
        if choice != nil || modeLacksFiles { start() }
    }

    /// Goes back to the microphone when the files were in use, stops the
    /// service and deletes them.
    func remove() {
        choice = nil
        var config = environment.currentConfig()
        if config.true_whisper_mode != .commands {
            config.true_whisper_mode = .commands
            config.true_whisper = false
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
        guard let choice else { return }
        guard case .success = result else {
            environment.downloadFailed()
            return
        }
        guard choice == .sentences || environment.canTurnOn() else { return }
        self.choice = nil
        var config = environment.currentConfig()
        config.true_whisper_mode = choice == .both ? .both : .sentences
        if choice != .sentences { config.true_whisper = true }
        environment.apply(config)
    }
}
