import Foundation
import Observation

/// RR-663: what voice input listens to.
enum VoiceInput: String, CaseIterable, Hashable {
    /// The microphone.
    case voice
    /// The lips, with the microphone off: whole sentences, or the four-word mode.
    case trueWhisper
    /// The microphone and sentences from the lips at once.
    case both

    var title: String {
        switch self {
        case .voice: return "Voice"
        case .trueWhisper: return "True Whisper"
        case .both: return "Both"
        }
    }
}

extension SttConfig {
    var voiceInput: VoiceInput {
        guard true_whisper else { return .voice }
        return true_whisper_mode == .both ? .both : .trueWhisper
    }
}

/// The one place to read and change what voice input listens to, so that
/// everything that shows the choice agrees. A choice that needs the lip-reading
/// model or the camera first is `pending` until it can take over; voice input
/// stays as it was meanwhile. Use from the main thread.
final class VoiceInputSwitch {
    enum Availability: Equatable {
        case ready
        /// Choosing it downloads the lip-reading model first.
        case needsDownload
        case downloading
        case downloadFailed(String)
        /// macOS has not asked for the camera yet; choosing it does.
        case needsCamera
        /// Only System Settings can allow the camera now.
        case cameraDenied
        /// The four-word mode is on without enough words to choose between, so
        /// the microphone listens until they are enrolled in Settings.
        case needsWords
        /// This Mac cannot hold it.
        case notOffered
    }

    struct Environment {
        var currentConfig: () -> SttConfig
        var apply: (SttConfig) -> Void
        var camera: () -> PermissionStatus
        /// Answers on the main thread with whether the camera is allowed.
        var requestCamera: (@escaping (Bool) -> Void) -> Void
        /// Enough words are enrolled for the four-word mode.
        var hasEnrolledWords: () -> Bool
        /// RR-663 measured that Both fits every Mac Relay Runner runs on, with
        /// `bothMemoryNote` on the smallest, so nothing turns it down yet.
        var offersBoth: () -> Bool = { true }
    }

    let model: LipReadingModelInstall
    private let environment: Environment
    /// Counts the choices, so an answer to the camera prompt that comes after
    /// another choice is dropped.
    private var choices = 0

    init(model: LipReadingModelInstall, environment: Environment) {
        self.model = model
        self.environment = environment
    }

    /// What voice input is in.
    var current: VoiceInput { environment.currentConfig().voiceInput }

    /// What it changes to once the model and the camera are there.
    var pending: VoiceInput? {
        switch model.choice {
        case .sentencesOn: return .trueWhisper
        case .both: return .both
        case .sentences, nil: return nil
        }
    }

    /// What the user chose last, in effect or not.
    func selected(in config: SttConfig) -> VoiceInput { pending ?? config.voiceInput }

    func availability(of input: VoiceInput) -> Availability {
        guard input != .voice else { return .ready }
        if input == .both, !environment.offersBoth() { return .notOffered }
        // The camera comes first: without it there is nothing to download for.
        switch environment.camera() {
        case .granted: break
        case .notDetermined: return .needsCamera
        default: return .cameraDenied
        }
        let config = environment.currentConfig()
        if input == .trueWhisper, pending != .trueWhisper, config.true_whisper_mode == .commands {
            if environment.hasEnrolledWords() { return .ready }
            if config.true_whisper { return .needsWords }
        }
        guard !model.isInstalled else { return .ready }
        switch model.download.state {
        case .downloading: return .downloading
        case .failed(let reason): return .downloadFailed(reason)
        case .idle, .finished: return .needsDownload
        }
    }

    enum Pick: Equatable {
        /// In effect, or waiting for its model or for the capture to end.
        case accepted
        /// macOS is asking. The choice is made when the camera is allowed.
        case askedForCamera
        case refused
    }

    /// RR-662: a click on the session wheel. Unlike `choose`, it changes
    /// nothing while the camera is not allowed, and `cameraDenied` says so,
    /// now or once the user has answered macOS.
    func pick(_ input: VoiceInput, cameraDenied: @escaping () -> Void) -> Pick {
        choices += 1
        switch availability(of: input) {
        case .notOffered, .needsWords:
            return .refused
        case .cameraDenied:
            cameraDenied()
            return .refused
        case .needsCamera:
            let choice = choices
            environment.requestCamera { [weak self] granted in
                guard let self, self.choices == choice else { return }
                if granted { self.choose(input) } else { cameraDenied() }
            }
            return .askedForCamera
        case .needsDownload, .downloadFailed:
            // Chosen already, so only its files are missing.
            if input == selected(in: environment.currentConfig()) { model.retry() } else { choose(input) }
            return .accepted
        case .ready, .downloading:
            choose(input)
            return .accepted
        }
    }

    func choose(_ input: VoiceInput) {
        var config = environment.currentConfig()
        choose(input, in: &config)
        if config != environment.currentConfig() { environment.apply(config) }
    }

    /// Changes `config`, or leaves the change `pending`. Choosing what is
    /// pending again retries a failed download.
    func choose(_ input: VoiceInput, in config: inout SttConfig) {
        choices += 1
        guard input != config.voiceInput else {
            model.cancel()
            return
        }
        switch input {
        case .voice:
            model.cancel()
            config.true_whisper = false
        case .trueWhisper where keepsCommands(config):
            model.cancel()
            config.true_whisper = true
            requestCameraIfNeeded()
        case .trueWhisper:
            chooseSentences(in: &config)
        case .both:
            turnOn(.both, .both, in: &config)
        }
    }

    /// True Whisper with whole sentences, also from the four-word mode.
    func chooseSentences(in config: inout SttConfig) { turnOn(.sentencesOn, .sentences, in: &config) }

    /// True Whisper with the four enrolled words.
    func chooseCommands(in config: inout SttConfig) {
        model.cancel()
        config.true_whisper_mode = .commands
        config.true_whisper = true
    }

    private func turnOn(_ choice: LipReadingModelInstall.Choice, _ mode: SttConfig.TrueWhisperMode, in config: inout SttConfig) {
        model.refresh()
        if model.isInstalled, model.canTurnOn {
            model.cancel()
            config.true_whisper_mode = mode
            config.true_whisper = true
        } else {
            model.choose(choice)
        }
        requestCameraIfNeeded()
    }

    private func requestCameraIfNeeded() {
        if environment.camera() != .granted { environment.requestCamera { _ in } }
    }

    /// Someone who uses the four-word mode gets it back when they turn True
    /// Whisper on again. Without enrolled words it could read nothing.
    private func keepsCommands(_ config: SttConfig) -> Bool {
        config.true_whisper_mode == .commands && environment.hasEnrolledWords()
    }
}

extension VoiceInputSwitch {
    /// What to say beside Both on a Mac with 8 GB. Measured in
    /// docs/specs/voice-input-both.md.
    static func bothMemoryNote(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String? {
        guard memory <= 8 << 30 else { return nil }
        return "Both needs more memory than the other two, up to 2.5 GB. On this Mac other apps may slow down while it is in use."
    }
}
