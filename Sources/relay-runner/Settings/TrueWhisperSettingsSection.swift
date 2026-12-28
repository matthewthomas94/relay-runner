import AppKit
import Observation
import SwiftUI

/// The camera permission calls TrueWhisper settings need, so tests can
/// inject a status instead of touching TCC.
protocol TrueWhisperCameraPermission: AnyObject {
    var camera: PermissionStatus { get }
    func requestCameraPrompt(completion: @escaping (Bool) -> Void)
    func openSettings(for kind: PermissionKind)
}

extension PermissionsManager: TrueWhisperCameraPermission {}

/// The state of the sentence model's files, as its row shows it.
enum TrueWhisperSentenceModelState: Hashable {
    case missing
    /// A download was stopped part way.
    case partial
    case downloading
    case failed(String)
    case installed
}

@MainActor
@Observable
final class TrueWhisperSettingsModel {
    /// Set once this section has asked for camera access, so a denial shows
    /// the inline note even while the toggle is off.
    private(set) var cameraRequested = false

    @ObservationIgnored let voiceInput: VoiceInputSwitch
    /// The sentence model's files, their download and what waits for them.
    var sentences: LipReadingModelInstall { voiceInput.model }
    @ObservationIgnored let permission: TrueWhisperCameraPermission

    init(permission: TrueWhisperCameraPermission, voiceInput: VoiceInputSwitch) {
        self.permission = permission
        self.voiceInput = voiceInput
    }

    func onAppear() {
        sentences.resumeIfChosen()
    }

    /// RR-661: Lip reading or Both is chosen and downloaded, and waits only for a
    /// camera macOS has not asked about yet, as after Skip in onboarding.
    var waitsForCameraPrompt: Bool {
        voiceInput.pending != nil && sentences.isInstalled && permission.camera == .notDetermined
    }

    func showsPermissionNote(enabled: Bool) -> Bool {
        if waitsForCameraPrompt { return true }
        guard enabled || cameraRequested else { return false }
        return permission.camera == .denied || permission.camera == .restricted
    }

    // The controls show what the user chose. While the sentence model or the
    // camera is missing that is ahead of `config`.

    func shownInput(_ config: SttConfig) -> VoiceInput { voiceInput.selected(in: config) }

    /// Choosing Lip reading or Both asks for the camera when it is not granted.
    func setInput(_ input: VoiceInput, in config: inout SttConfig) {
        guard input != shownInput(config) else { return }
        if input != .voice, permission.camera != .granted { cameraRequested = true }
        voiceInput.choose(input, in: &config)
    }

    var sentenceModelState: TrueWhisperSentenceModelState {
        switch sentences.download.state {
        case .downloading: return .downloading
        case .failed(let reason) where !sentences.isInstalled: return .failed(reason)
        case .idle, .failed, .finished:
            if sentences.isInstalled { return .installed }
            return sentences.bytesOnDisk > 0 ? .partial : .missing
        }
    }

    static func sentenceModelDescription(
        _ state: TrueWhisperSentenceModelState, receivedBytes: Int64, totalBytes: Int64
    ) -> String {
        let total = RelayDownloadError.size(totalBytes)
        let received = RelayDownloadError.size(receivedBytes)
        switch state {
        case .missing: return "Choosing Lip reading or Both downloads its model, \(total)."
        case .partial: return "\(received) of \(total) is downloaded. Choose Lip reading or Both to finish it."
        case .downloading: return "Downloading \(received) of \(total). Voice input stays as it is until it is done."
        case .failed(let reason): return reason
        case .installed:
            return "Reads your lips on this Mac. It is loaded on the first use and uses about 3 GB of memory until five minutes after the last one."
        }
    }

    static func inputDescription(
        _ input: VoiceInput, memory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> String {
        switch input {
        case .voice:
            return "Relay Runner listens through the microphone. The camera stays off."
        case .both:
            let base = "Speak, or mouth the words without making a sound. Relay Runner turns the microphone and the camera on while you talk to an agent and uses whichever got each phrase. When someone else talks and your lips are still, it leaves that out. The video stays on this Mac and is not stored. Only lip calibration keeps small grey pictures of your mouth and face, until you delete them."
            return VoiceInputSwitch.bothMemoryNote(memory: memory).map { "\(base) \($0)" } ?? base
        case .trueWhisper:
            return "While you talk to an agent, Relay Runner turns the camera on and reads your lips. Mouth the words without making a sound. The microphone stays off. The video stays on this Mac and is not stored. Only lip calibration keeps small grey pictures of your mouth and face, until you delete them."
        }
    }
}

struct TrueWhisperSettingsSection: View {
    @Binding var config: SttConfig
    let calibration: LipCalibration
    let onCalibrate: () -> Void
    @State private var model: TrueWhisperSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        config: Binding<SttConfig>, permission: TrueWhisperCameraPermission, voiceInput: VoiceInputSwitch,
        calibration: LipCalibration, onCalibrate: @escaping () -> Void
    ) {
        _config = config
        self.calibration = calibration
        self.onCalibrate = onCalibrate
        _model = State(initialValue: TrueWhisperSettingsModel(permission: permission, voiceInput: voiceInput))
    }

    private var input: VoiceInput { model.shownInput(config) }
    private var inputBinding: Binding<VoiceInput> {
        Binding(get: { input }, set: { model.setInput($0, in: &config) })
    }
    private var motion: Animation { RelayMotion.change(reduceMotion: reduceMotion) }

    var body: some View {
        SettingsSection("TrueWhisper", badge: "Experimental") {
            SettingsControlRow(
                "Voice input",
                description: TrueWhisperSettingsModel.inputDescription(input),
                // Room around "Lip reading" in its third of the picker.
                controlMaxWidth: 320
            ) {
                SettingsSegmentedPicker("Voice input", selection: inputBinding, options: VoiceInput.allCases.map { (label: $0.title, value: $0) })
            }

            if model.showsPermissionNote(enabled: input != .voice) {
                SettingsRow {
                    Text(model.waitsForCameraPrompt
                        ? "\(input.title) turns on once Relay Runner can use the camera."
                        : "Camera access is off for Relay Runner. Allow it in System Settings to use TrueWhisper.")
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: SettingsLayout.labelControlSpacing)
                    if model.waitsForCameraPrompt {
                        SettingsActionButton(title: "Allow camera", icon: .video) {
                            model.permission.requestCameraPrompt { _ in }
                        }
                    } else {
                        SettingsActionButton(title: "Open System Settings", icon: .settings) {
                            model.permission.openSettings(for: .camera)
                        }
                    }
                }
                .transition(.relayElement)
            }

            SettingsDivider()

            SettingsControlRow(
                "Lip-reading model",
                description: TrueWhisperSettingsModel.sentenceModelDescription(
                    model.sentenceModelState, receivedBytes: sentenceModelBytes, totalBytes: download.totalBytes)
            ) {
                RelaySwap(model.sentenceModelState, alignment: .trailing) { sentenceModelControl($0) }
            }

            SettingsDivider()

            LipCalibrationSettingsRow(
                calibration: calibration, model: model.sentences, permission: model.permission, onCalibrate: onCalibrate)
        }
        .animation(motion, value: input)
        .animation(motion, value: model.showsPermissionNote(enabled: input != .voice))
        .onAppear { model.onAppear() }
    }

    private var download: VoiceModelDownload { model.sentences.download }
    private var sentenceModelBytes: Int64 {
        model.sentenceModelState == .downloading ? download.receivedBytes : model.sentences.bytesOnDisk
    }

    @ViewBuilder
    private func sentenceModelControl(_ state: TrueWhisperSentenceModelState) -> some View {
        switch state {
        case .missing:
            SettingsInlineStatus(text: "Not installed", semanticColor: .idle, reservedWidth: 130)
        case .downloading:
            ProgressView(value: Double(download.receivedBytes), total: Double(download.totalBytes))
                .progressViewStyle(.graphical)
                .frame(width: 130)
                .accessibilityLabel("Lip-reading model download")
        case .failed:
            SettingsActionButton(
                title: "Retry", icon: .refreshCw, accessibilityLabel: "Retry the lip-reading model download"
            ) { model.sentences.retry() }
        case .partial, .installed:
            SettingsActionButton(
                title: "Remove", icon: .trash, accessibilityLabel: "Remove the lip-reading model"
            ) { model.sentences.remove() }
        }
    }
}
