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
    }

    struct Environment {
        var currentConfig: () -> SttConfig
        var apply: (SttConfig) -> Void
        var camera: () -> PermissionStatus
        var requestCamera: () -> Void
        /// Enough words are enrolled for the four-word mode.
        var hasEnrolledWords: () -> Bool
    }

    let model: LipReadingModelInstall
    private let environment: Environment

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
        if input == .both || !keepsCommands(environment.currentConfig()), !model.isInstalled {
            switch model.download.state {
            case .downloading: return .downloading
            case .failed(let reason): return .downloadFailed(reason)
            case .idle, .finished: return .needsDownload
            }
        }
        switch environment.camera() {
        case .granted: return .ready
        case .notDetermined: return .needsCamera
        default: return .cameraDenied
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
        if environment.camera() != .granted { environment.requestCamera() }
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
