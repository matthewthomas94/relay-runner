import AppKit
import Observation
import SwiftUI
import TrueWhisper

/// The camera permission calls True Whisper settings need, so tests can
/// inject a status instead of touching TCC.
protocol TrueWhisperCameraPermission: AnyObject {
    var camera: PermissionStatus { get }
    func requestCameraPrompt(completion: @escaping (Bool) -> Void)
    func openSettings(for kind: PermissionKind)
}

extension PermissionsManager: TrueWhisperCameraPermission {}

enum TrueWhisperReadout: Equatable {
    case needsEnrollment
    case testing
    case result(accuracy: Int, chance: Int, aboveChance: Bool)

    var description: String {
        switch self {
        case .needsEnrollment: return "Enrol at least two words to test"
        case .testing: return "Testing…"
        case .result(let accuracy, let chance, _): return "Accuracy \(accuracy)%, chance \(chance)%"
        }
    }

    var isAboveChance: Bool {
        if case .result(_, _, true) = self { return true }
        return false
    }

    var status: String? {
        guard case .result = self else { return nil }
        return isAboveChance ? "Above chance" : "Not above chance"
    }
}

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
    let enrollment: TrueWhisperEnrollment
    private(set) var readout: TrueWhisperReadout = .needsEnrollment
    /// Set once this section has asked for camera access, so a denial shows
    /// the inline note even while the toggle is off.
    private(set) var cameraRequested = false

    @ObservationIgnored let voiceInput: VoiceInputSwitch
    /// The sentence model's files, their download and what waits for them.
    var sentences: LipReadingModelInstall { voiceInput.model }
    @ObservationIgnored let permission: TrueWhisperCameraPermission
    @ObservationIgnored private let evaluate: @Sendable ([Template]) -> Evaluation?
    @ObservationIgnored private var readoutTask: Task<Void, Never>?
    /// Called after a recording or Clear changes the saved templates, so the
    /// running engine picks them up without a relaunch.
    @ObservationIgnored private let onTemplatesChanged: () -> Void

    init(
        permission: TrueWhisperCameraPermission,
        voiceInput: VoiceInputSwitch,
        enrollment: TrueWhisperEnrollment? = nil,
        evaluate: @escaping @Sendable ([Template]) -> Evaluation? = { Evaluation.run(templates: $0, permutations: 100) },
        onTemplatesChanged: @escaping () -> Void = {}
    ) {
        self.permission = permission
        self.voiceInput = voiceInput
        self.onTemplatesChanged = onTemplatesChanged
        self.enrollment = enrollment ?? TrueWhisperEnrollment()
        self.evaluate = evaluate
    }

    func onAppear() {
        sentences.resumeIfChosen()
        enrollment.reloadCounts()
        refreshReadout()
    }

    /// RR-661: True Whisper is chosen and downloaded, and waits only for a
    /// camera macOS has not asked about yet, as after Skip in onboarding.
    var waitsForCameraPrompt: Bool {
        voiceInput.pending != nil && sentences.isInstalled && permission.camera == .notDetermined
    }

    func showsPermissionNote(enabled: Bool) -> Bool {
        if waitsForCameraPrompt { return true }
        guard enabled || cameraRequested else { return false }
        return permission.camera == .denied || permission.camera == .restricted
    }

    func record(_ word: String) {
        guard !enrollment.isRecording else { return }
        guard permission.camera == .granted else {
            cameraRequested = true
            permission.requestCameraPrompt { [weak self] granted in
                guard granted else { return }
                self?.startRecording(word)
            }
            return
        }
        startRecording(word)
    }

    private func startRecording(_ word: String) {
        enrollment.record(word)
        Task { [weak self] in
            await self?.enrollment.waitUntilIdle()
            self?.refreshReadout()
            self?.onTemplatesChanged()
        }
    }

    func clearAll() {
        try? enrollment.clearAll()
        refreshReadout()
        onTemplatesChanged()
    }

    /// Runs leave-one-out evaluation off the main thread over the words with
    /// enough takes, once at least two words qualify.
    func refreshReadout() {
        readoutTask?.cancel()
        guard enrollment.isReady else {
            readout = .needsEnrollment
            return
        }
        let enrolled = Set(enrollment.counts.filter { $0.value >= TrueWhisperEnrollment.enrolledTakes }.keys)
        let templates = enrollment.store.load().filter { enrolled.contains($0.label) }
        let evaluate = evaluate
        readout = .testing
        readoutTask = Task { [weak self] in
            let evaluation = await Task.detached(priority: .utility) { evaluate(templates) }.value
            guard !Task.isCancelled, let self else { return }
            self.readout = evaluation.map {
                .result(accuracy: Int(($0.accuracy * 100).rounded()),
                        chance: Int(($0.chance * 100).rounded()),
                        aboveChance: $0.pValue < 0.05)
            } ?? .needsEnrollment
        }
    }

    func waitForReadout() async {
        await readoutTask?.value
    }

    // The controls show what the user chose. While the sentence model or the
    // camera is missing that is ahead of `config`.

    func shownInput(_ config: SttConfig) -> VoiceInput { voiceInput.selected(in: config) }

    /// Which of True Whisper's modes is chosen.
    func shownMode(_ config: SttConfig) -> SttConfig.TrueWhisperMode {
        voiceInput.pending == nil ? config.true_whisper_mode : .sentences
    }

    /// Choosing True Whisper or Both asks for the camera when it is not granted.
    func setInput(_ input: VoiceInput, in config: inout SttConfig) {
        guard input != shownInput(config) else { return }
        if input != .voice, permission.camera != .granted { cameraRequested = true }
        voiceInput.choose(input, in: &config)
    }

    func setMode(_ mode: SttConfig.TrueWhisperMode, in config: inout SttConfig) {
        guard mode != shownMode(config) else { return }
        if mode == .commands {
            voiceInput.chooseCommands(in: &config)
        } else {
            voiceInput.chooseSentences(in: &config)
        }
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

    static func modeDescription(_ mode: SttConfig.TrueWhisperMode) -> String {
        switch mode {
        case .commands: return "Commands recognises the words you enrol below."
        case .sentences, .both: return "Sentences reads anything you mouth. It needs no enrolment."
        }
    }

    static func sentenceModelDescription(
        _ state: TrueWhisperSentenceModelState, receivedBytes: Int64, totalBytes: Int64
    ) -> String {
        let total = RelayDownloadError.size(totalBytes)
        let received = RelayDownloadError.size(receivedBytes)
        switch state {
        case .missing: return "Choosing True Whisper or Both downloads its model, \(total)."
        case .partial: return "\(received) of \(total) is downloaded. Choose True Whisper or Both to finish it."
        case .downloading: return "Downloading \(received) of \(total). Voice input stays as it is until it is done."
        case .failed(let reason): return reason
        case .installed:
            return "Reads the sentences on this Mac. It is loaded on the first use and uses about 3 GB of memory until five minutes after the last one."
        }
    }

    static func inputDescription(
        _ input: VoiceInput, mode: SttConfig.TrueWhisperMode, isReady: Bool,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> String {
        switch input {
        case .voice:
            return "Relay Runner listens through the microphone. The camera stays off."
        case .both:
            let base = "Speak, or mouth the words without making a sound. Relay Runner turns the microphone and the camera on while you talk to an agent and uses whichever got each phrase. When someone else talks and your lips are still, it leaves that out. The video stays on this Mac and is not stored."
            return VoiceInputSwitch.bothMemoryNote(memory: memory).map { "\(base) \($0)" } ?? base
        case .trueWhisper where mode != .commands:
            return "While you talk to an agent, Relay Runner turns the camera on and reads your lips. Mouth the words without making a sound. The microphone stays off. The video stays on this Mac and is not stored."
        case .trueWhisper:
            return commandsDescription(isReady: isReady)
        }
    }

    private static func commandsDescription(isReady: Bool) -> String {
        let base = "While Caps Lock is held, Relay Runner turns the camera on and recognises the enrolled words from your mouth. The microphone stays off. Only lip geometry is kept; no video is stored."
        return isReady ? base : base + " Takes effect once at least two words are enrolled below."
    }

    static func rowDescription(word: String, count: Int, enrollment: TrueWhisperEnrollment) -> String {
        guard enrollment.word == word else {
            return count == 1 ? "1 take" : "\(count) takes"
        }
        let total = TrueWhisperEnrollment.takesPerWord
        switch enrollment.phase {
        case .idle, .waitingForFace: return "Looking for your face…"
        case .cue(let take): return "Take \(take) of \(total): say “\(word)”"
        case .countdown(let take, let remaining): return "Take \(take) of \(total): \(remaining)"
        case .recording(let take): return "Take \(take) of \(total): recording"
        }
    }

    static func failureMessage(_ failure: TrueWhisperEnrollment.Failure) -> String {
        switch failure {
        case .noFace: return "No face found. Sit facing the camera in good light and try again."
        case .tooManyShortTakes: return "Too many takes lost your face. Check the lighting and try again."
        case .camera: return "The camera could not start. Check camera access and try again."
        case .store: return "Could not save the takes. The takes recorded so far are kept."
        }
    }
}

struct TrueWhisperSettingsSection: View {
    @Binding var config: SttConfig
    @State private var model: TrueWhisperSettingsModel
    @State private var confirmClear = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(config: Binding<SttConfig>, permission: TrueWhisperCameraPermission, voiceInput: VoiceInputSwitch, onTemplatesChanged: @escaping () -> Void = {}) {
        _config = config
        _model = State(initialValue: TrueWhisperSettingsModel(
            permission: permission, voiceInput: voiceInput, onTemplatesChanged: onTemplatesChanged))
    }

    private var enrollment: TrueWhisperEnrollment { model.enrollment }
    private var input: VoiceInput { model.shownInput(config) }
    private var mode: SttConfig.TrueWhisperMode { model.shownMode(config) }
    /// The four-word mode, whose words are enrolled here.
    private var showsCommands: Bool { input == .trueWhisper && mode == .commands }
    private var inputBinding: Binding<VoiceInput> {
        Binding(get: { input }, set: { model.setInput($0, in: &config) })
    }
    private var modeBinding: Binding<SttConfig.TrueWhisperMode> {
        Binding(get: { mode }, set: { model.setMode($0, in: &config) })
    }
    private var motion: Animation { RelayMotion.change(reduceMotion: reduceMotion) }

    var body: some View {
        SettingsSection("True Whisper", badge: "Experimental") {
            SettingsControlRow(
                "Voice input",
                description: TrueWhisperSettingsModel.inputDescription(input, mode: mode, isReady: enrollment.isReady)
            ) {
                SettingsSegmentedPicker("Voice input", selection: inputBinding, options: VoiceInput.allCases.map { (label: $0.title, value: $0) })
            }

            if model.showsPermissionNote(enabled: input != .voice) {
                SettingsRow {
                    Text(model.waitsForCameraPrompt
                        ? "\(input.title) turns on once Relay Runner can use the camera."
                        : "Camera access is off for Relay Runner. Allow it in System Settings to use True Whisper.")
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

            if input == .trueWhisper {
                SettingsDivider()

                SettingsControlRow("Mode", description: TrueWhisperSettingsModel.modeDescription(mode)) {
                    SettingsSegmentedPicker("Mode", selection: modeBinding, options: [
                        (label: "Commands", value: .commands),
                        (label: "Sentences", value: .sentences),
                    ])
                }
                .transition(.relayElement)
            }

            SettingsDivider()

            SettingsControlRow(
                "Sentences model",
                description: TrueWhisperSettingsModel.sentenceModelDescription(
                    model.sentenceModelState, receivedBytes: sentenceModelBytes, totalBytes: download.totalBytes)
            ) {
                RelaySwap(model.sentenceModelState, alignment: .trailing) { sentenceModelControl($0) }
            }

            if showsCommands {
                commandRows
                    .transition(.relayElement)
            }
        }
        .animation(motion, value: input)
        .animation(motion, value: mode)
        .animation(motion, value: model.showsPermissionNote(enabled: input != .voice))
        .animation(motion, value: enrollment.failure)
        .animation(motion, value: model.readout)
        .onAppear { model.onAppear() }
        .onDisappear { enrollment.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in enrollment.stop() }
        .onChange(of: showsCommands) { _, shows in if !shows { enrollment.stop() } }
        .graphicalAlert(
            "Clear all takes?",
            isPresented: $confirmClear,
            message: "This deletes every recorded True Whisper take. You will need to enrol words again.",
            actions: [GraphicalDialogAction("Clear", role: .destructive) { model.clearAll() }]
        )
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
                .accessibilityLabel("Sentences model download")
        case .failed:
            SettingsActionButton(
                title: "Retry", icon: .refreshCw, accessibilityLabel: "Retry the Sentences model download"
            ) { model.sentences.retry() }
        case .partial, .installed:
            SettingsActionButton(
                title: "Remove", icon: .trash, accessibilityLabel: "Remove the Sentences model"
            ) { model.sentences.remove() }
        }
    }

    /// Enrolment and its test, which only the commands mode uses.
    @ViewBuilder
    private var commandRows: some View {
        ForEach(TrueWhisperEnrollment.vocabulary, id: \.self) { word in
            SettingsDivider()
            let isThis = enrollment.word == word
            SettingsControlRow(
                word.capitalized,
                description: TrueWhisperSettingsModel.rowDescription(
                    word: word, count: enrollment.counts[word] ?? 0, enrollment: enrollment)
            ) {
                SettingsActionButton(
                    title: isThis ? "Stop" : "Record",
                    icon: isThis ? .square : .video,
                    isEnabled: isThis || !enrollment.isRecording,
                    accessibilityLabel: isThis ? "Stop recording \(word)" : "Record \(word)"
                ) {
                    if isThis { enrollment.stop() } else { model.record(word) }
                }
            }
        }

        SettingsDivider()

        SettingsControlRow("Recognition test", description: model.readout.description) {
            SettingsInlineStatus(
                text: model.readout.status,
                semanticColor: model.readout.isAboveChance ? .success : .idle,
                reservedWidth: 130
            )
        }

        SettingsDivider()

        SettingsRow {
            Spacer(minLength: 0)
            SettingsActionButton(
                title: "Clear all takes", icon: .trash,
                isEnabled: !enrollment.isRecording && !enrollment.counts.isEmpty
            ) {
                confirmClear = true
            }
        }

        if let failure = enrollment.failure {
            SettingsRow {
                RelaySwap(TrueWhisperSettingsModel.failureMessage(failure), style: .text, alignment: .leading) { message in
                    Text(message)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.error)
                }
            }
            .transition(.relayElement)
        }
    }
}
