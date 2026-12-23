import FluidAudio
import Foundation
import QuartzCore
import TrueWhisper

/// Process-facing seams for `STTEngine`. Production uses `.live`; tests inject
/// a controllable model load, a fake capture backend, and a silent voice writer
/// so lifecycle races run deterministically without a microphone or bridge.
struct STTEngineDependencies {
    typealias ModelLoader = (
        _ modelName: String,
        _ progress: @escaping @Sendable (String) -> Void
    ) async throws -> AsrManager
    typealias CaptureFactory = (
        _ sampleHandler: @escaping ([Float]) -> Void,
        _ isRecording: @escaping () -> Bool
    ) -> AudioCaptureLifecycle
    /// One bounded snapshot inference, returning the recognizer's raw text.
    typealias Transcriber = (_ manager: AsrManager, _ audio: [Float]) async throws -> String

    var loadModel: ModelLoader
    var transcribe: Transcriber
    var makeCapture: CaptureFactory
    var makeGesture: (_ activationKey: String) -> CapsLockGesture
    var prepareVoiceOutput: () -> Void
    var writeVoiceOutput: (String) -> Bool
    /// True Whisper seams: the camera source opened per Caps Lock hold, the
    /// enrolled templates, and the log its decisions go to.
    var makeFrameSource: () -> FrameSource = { LipCaptureSession() }
    var loadTrueWhisperTemplates: () -> [Template] = { TemplateStore().load() }
    /// The sentences mode's seams: the camera source opened per capture, and
    /// the client of the lip-reading service.
    var makeSentenceFrameSource: () -> SentenceFrameSource = { SentenceCaptureSession() }
    var makeLipReader: () -> LipReadingClient = { LipReadingClient() }
    /// Like `transcribe`, with the time of each word, for voice input from the
    /// microphone and the lips at once.
    var transcribeWords: (_ manager: AsrManager, _ audio: [Float]) async throws -> [PhraseArbiter.Word] = STTEngine.transcribeWords
    /// Start, capture and gesture-gate diagnostics. Live builds write them to
    /// the unified log; lines carry states and errors, never transcripts.
    var log: (String) -> Void = RelayUnifiedLog.sink(category: "STTEngine")

    static let live = STTEngineDependencies(
        loadModel: STTEngine.loadSTTModel,
        transcribe: { manager, audio in
            // Snapshots are independent, so each gets a fresh decoder state.
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            return try await manager.transcribe(audio, decoderState: &decoderState).text
        },
        makeCapture: { sampleHandler, isRecording in
            AudioCaptureLifecycle(
                backend: SystemDefaultAudioCaptureBackend(levelMeter: .voice),
                inputSwitcher: CoreAudioInputSwitcher(),
                sampleHandler: sampleHandler,
                isRecording: isRecording
            )
        },
        makeGesture: { CapsLockGesture(activationKey: $0) },
        prepareVoiceOutput: { FIFOWriter.ensureFifo(FIFOWriter.voiceFifoPath) },
        writeVoiceOutput: { FIFOWriter.write($0) }
    )
}

/// FluidAudio Parakeet STT engine. Ported from stt-sidecar/Sources/VoiceListen/main.swift.
/// Runs audio capture, VAD, transcription, and gesture detection in a background task.
@Observable
final class STTEngine: @unchecked Sendable {

    // MARK: - Published state for UI/overlay

    /// RR-622: the processing task writes this state and the app's 20 Hz poll
    /// reads and clears it on the main thread. One lock guards all of it, so
    /// a read is never torn and a gesture that lands between the poll's read
    /// and its reset is never lost.
    private struct PublishedState {
        var isRecording: Bool = false
        var wasCancelled: Bool = false
        var playRequested: Bool = false
        var playRequestedAt: CFTimeInterval? = nil
        var playDetectedAt: Date? = nil
        var boardToggleRequested: Bool = false
        var boardToggleRequestedAt: CFTimeInterval? = nil
        var agentCycleRequested: AgentCycleGesture.Direction? = nil
        var partialTranscription: String = ""
        var statusMessage: String = ""
        var recordingStartedSerial: Int = 0
        var speechDetectedSerial: Int = 0
        var deliveredTranscriptSerial: Int = 0
        var tutorialTranscriptSerial: Int = 0
        var captureOwnerRequestedSerial: Int = 0
        var tutorialActive: Bool = false
        /// RR-633: tap to talk in the chat's text box.
        var isDictating: Bool = false
        var dictationTranscript: String = ""
        var dictationStartRequested: Bool = false
        var dictationStopRequested: Bool = false
        /// RR-640: dictation from the other record key, typed at the cursor.
        var isFieldDictating: Bool = false
        var fieldDictatedText: String? = nil
        /// RR-646: the microphone delivers only digital silence.
        var silentInputNotice: SilentInputNotice? = nil
    }

    @ObservationIgnored private let publishedLock = NSLock()
    @ObservationIgnored private var published = PublishedState()
    /// RR-622: called on the writing thread when a published value changes,
    /// so the app need not poll for it while no session is running. Set
    /// before `start()`.
    @ObservationIgnored var onPublishedChange: (() -> Void)?

    private func readPublished<Value>(
        _ keyPath: KeyPath<STTEngine, Value>,
        _ field: KeyPath<PublishedState, Value>
    ) -> Value {
        access(keyPath: keyPath)
        publishedLock.lock()
        defer { publishedLock.unlock() }
        return published[keyPath: field]
    }

    private func writePublished<Value: Equatable>(
        _ keyPath: KeyPath<STTEngine, Value>,
        _ field: WritableKeyPath<PublishedState, Value>,
        _ value: Value
    ) {
        var changed = false
        withMutation(keyPath: keyPath) {
            publishedLock.lock()
            changed = published[keyPath: field] != value
            published[keyPath: field] = value
            publishedLock.unlock()
        }
        if changed { onPublishedChange?() }
    }

    var isRecording: Bool {
        get { readPublished(\.isRecording, \.isRecording) }
        set { writePublished(\.isRecording, \.isRecording, newValue) }
    }
    var wasCancelled: Bool {
        get { readPublished(\.wasCancelled, \.wasCancelled) }
        set { writePublished(\.wasCancelled, \.wasCancelled, newValue) }
    }
    var playRequested: Bool {
        get { readPublished(\.playRequested, \.playRequested) }
        set { writePublished(\.playRequested, \.playRequested, newValue) }
    }
    var playRequestedAt: CFTimeInterval? {
        get { readPublished(\.playRequestedAt, \.playRequestedAt) }
        set { writePublished(\.playRequestedAt, \.playRequestedAt, newValue) }
    }
    var playDetectedAt: Date? {
        get { readPublished(\.playDetectedAt, \.playDetectedAt) }
        set { writePublished(\.playDetectedAt, \.playDetectedAt, newValue) }
    }
    var boardToggleRequested: Bool {
        get { readPublished(\.boardToggleRequested, \.boardToggleRequested) }
        set { writePublished(\.boardToggleRequested, \.boardToggleRequested, newValue) }
    }
    var boardToggleRequestedAt: CFTimeInterval? {
        get { readPublished(\.boardToggleRequestedAt, \.boardToggleRequestedAt) }
        set { writePublished(\.boardToggleRequestedAt, \.boardToggleRequestedAt, newValue) }
    }
    /// Shift-Option or Shift-Control was pressed on its own: switch agents.
    var agentCycleRequested: AgentCycleGesture.Direction? {
        get { readPublished(\.agentCycleRequested, \.agentCycleRequested) }
        set { writePublished(\.agentCycleRequested, \.agentCycleRequested, newValue) }
    }
    var partialTranscription: String {
        get { readPublished(\.partialTranscription, \.partialTranscription) }
        set { writePublished(\.partialTranscription, \.partialTranscription, newValue) }
    }
    var statusMessage: String {
        get { readPublished(\.statusMessage, \.statusMessage) }
        set { writePublished(\.statusMessage, \.statusMessage, newValue) }
    }
    /// RR-646: shown in the notch until real input arrives or the device changes.
    var silentInputNotice: SilentInputNotice? {
        get { readPublished(\.silentInputNotice, \.silentInputNotice) }
        set { writePublished(\.silentInputNotice, \.silentInputNotice, newValue) }
    }
    var recordingStartedSerial: Int {
        get { readPublished(\.recordingStartedSerial, \.recordingStartedSerial) }
        set { writePublished(\.recordingStartedSerial, \.recordingStartedSerial, newValue) }
    }
    var speechDetectedSerial: Int {
        get { readPublished(\.speechDetectedSerial, \.speechDetectedSerial) }
        set { writePublished(\.speechDetectedSerial, \.speechDetectedSerial, newValue) }
    }
    var deliveredTranscriptSerial: Int {
        get { readPublished(\.deliveredTranscriptSerial, \.deliveredTranscriptSerial) }
        set { writePublished(\.deliveredTranscriptSerial, \.deliveredTranscriptSerial, newValue) }
    }
    var tutorialTranscriptSerial: Int {
        get { readPublished(\.tutorialTranscriptSerial, \.tutorialTranscriptSerial) }
        set { writePublished(\.tutorialTranscriptSerial, \.tutorialTranscriptSerial, newValue) }
    }
    /// Bumped when the activation gesture fires while no session owns capture.
    /// The microphone stays closed; AppState shows the session affordance.
    var captureOwnerRequestedSerial: Int {
        get { readPublished(\.captureOwnerRequestedSerial, \.captureOwnerRequestedSerial) }
        set { writePublished(\.captureOwnerRequestedSerial, \.captureOwnerRequestedSerial, newValue) }
    }
    var tutorialActive: Bool {
        get { readPublished(\.tutorialActive, \.tutorialActive) }
        set { writePublished(\.tutorialActive, \.tutorialActive, newValue) }
    }
    /// RR-633: the microphone is filling the chat's text box. While it does,
    /// nothing is written to the voice pipe: dictation never becomes a Relay
    /// command, a control or a status line.
    private(set) var isDictating: Bool {
        get { readPublished(\.isDictating, \.isDictating) }
        set { writePublished(\.isDictating, \.isDictating, newValue) }
    }
    /// The current dictation's words so far, kept after it ends.
    private(set) var dictationTranscript: String {
        get { readPublished(\.dictationTranscript, \.dictationTranscript) }
        set { writePublished(\.dictationTranscript, \.dictationTranscript, newValue) }
    }
    /// RR-640: the recording in progress is dictation. Its words are typed at
    /// the cursor by the app and never reach an agent or the voice FIFO.
    var isFieldDictating: Bool {
        get { readPublished(\.isFieldDictating, \.isFieldDictating) }
        set { writePublished(\.isFieldDictating, \.isFieldDictating, newValue) }
    }
    /// A finished dictation's text, waiting for the app to type it.
    var fieldDictatedText: String? {
        get { readPublished(\.fieldDictatedText, \.fieldDictatedText) }
        set { writePublished(\.fieldDictatedText, \.fieldDictatedText, newValue) }
    }

    /// Recording and dictation read together, so a recording is never seen
    /// for an agent while a dictation starts or ends.
    var recordingState: (isRecording: Bool, isFieldDictating: Bool) {
        access(keyPath: \.isRecording)
        access(keyPath: \.isFieldDictating)
        publishedLock.lock()
        defer { publishedLock.unlock() }
        return (published.isRecording, published.isFieldDictating)
    }

    /// The finished dictation's text, cleared as it is read.
    func takeFieldDictatedText() -> String? {
        withMutation(keyPath: \.fieldDictatedText) {
            publishedLock.lock()
            defer { publishedLock.unlock() }
            let text = published.fieldDictatedText
            published.fieldDictatedText = nil
            return text
        }
    }

    /// RR-622: a gesture's flag and its timestamps change together, so the
    /// poll never pairs one request with another request's time.
    private func requestPlay(detectedAt: Date) {
        withMutation(keyPath: \.playRequested) {
            publishedLock.lock()
            published.playRequested = true
            published.playRequestedAt = CACurrentMediaTime()
            published.playDetectedAt = detectedAt
            publishedLock.unlock()
        }
        onPublishedChange?()
    }

    private func requestBoardToggle() {
        withMutation(keyPath: \.boardToggleRequested) {
            publishedLock.lock()
            published.boardToggleRequested = true
            published.boardToggleRequestedAt = CACurrentMediaTime()
            publishedLock.unlock()
        }
        onPublishedChange?()
    }

    /// The pending play request, cleared in the same step that reads it.
    func takePlayRequest() -> (recognizedAt: CFTimeInterval?, detectedAt: Date?)? {
        withMutation(keyPath: \.playRequested) {
            publishedLock.lock()
            defer { publishedLock.unlock() }
            guard published.playRequested else { return nil }
            let request = (published.playRequestedAt, published.playDetectedAt)
            published.playRequested = false
            published.playRequestedAt = nil
            published.playDetectedAt = nil
            return request
        }
    }

    /// When the pending Workspace toggle was recognised, cleared as it is read.
    func takeBoardToggleRequest() -> CFTimeInterval? {
        withMutation(keyPath: \.boardToggleRequested) {
            publishedLock.lock()
            defer { publishedLock.unlock() }
            guard published.boardToggleRequested else { return nil }
            let recognizedAt = published.boardToggleRequestedAt ?? CACurrentMediaTime()
            published.boardToggleRequested = false
            published.boardToggleRequestedAt = nil
            return recognizedAt
        }
    }

    /// The pending agent switch, cleared as it is read.
    func takeAgentCycleRequest() -> AgentCycleGesture.Direction? {
        withMutation(keyPath: \.agentCycleRequested) {
            publishedLock.lock()
            defer { publishedLock.unlock() }
            let direction = published.agentCycleRequested
            published.agentCycleRequested = nil
            return direction
        }
    }

    /// Whether a recording was cancelled since the last call.
    func takeCancellation() -> Bool {
        withMutation(keyPath: \.wasCancelled) {
            publishedLock.lock()
            defer { publishedLock.unlock() }
            let cancelled = published.wasCancelled
            published.wasCancelled = false
            return cancelled
        }
    }

    // MARK: - Configuration

    private let modelName: String
    private let inputMode: String
    private let vadSensitivity: String

    // MARK: - Audio constants

    private let sampleRate = 16000
    private let stepMs = 500
    private let minSamples: Int      // 1 second minimum
    private let keepSamples: Int     // 200ms overlap
    private let recordingChunkSamples: Int
    private let recordingKeepSamples: Int
    private let pollMs = 50

    private let vadThresholds: [String: Float] = ["low": 0.01, "medium": 0.004, "high": 0.001]
    private var vadThreshold: Float { vadThresholds[vadSensitivity] ?? 0.008 }

    // MARK: - Internal state

    private let audioBuffer = AudioBuffer()
    private var asrManager: AsrManager?
    private var processingTask: Task<Void, Error>?
    private let gesture: CapsLockGesture
    @ObservationIgnored private let captureInterruptionLock = NSLock()
    @ObservationIgnored private var pendingCaptureInterruption: AudioCaptureInterruption?
    @ObservationIgnored private var captureInterruptionEpoch: UInt64 = 0
    @ObservationIgnored private var routeCancellationNoticePending = false
    @ObservationIgnored private var captureReady = false
    @ObservationIgnored private var referenceAudioToken: UUID?
    /// Independent of `referenceAudioToken`: the microphone reopens only when
    /// neither suspension reason remains.
    @ObservationIgnored private var remoteDeviceSuspension = false
    /// Called from the capture loop when the Mac user presses the activation
    /// key while a remote device holds the microphone.
    @ObservationIgnored var onRemoteTakeover: (() -> Void)?
    /// RR-634: called from the capture loop with each transcript written to
    /// the voice pipe and the session key it was recorded for, so the Agents
    /// chat can show it as waiting to send.
    @ObservationIgnored var onTranscriptDelivered: ((String, String?) -> Void)?
    /// Serializes every decision to open or close the microphone. Lock order:
    /// `captureOwnershipLock` before `captureInterruptionLock`, never reversed.
    @ObservationIgnored private let captureOwnershipLock = NSLock()
    @ObservationIgnored private var captureAllowed = false
    /// RR-640: a dictation holds the microphone open for its own recording,
    /// even with no session owning capture.
    @ObservationIgnored private var fieldDictationCaptureOpen = false
    /// True Whisper skips the speech model; the first dictation loads it.
    @ObservationIgnored private var fieldDictationModelTask: Task<AsrManager?, Never>?
    @ObservationIgnored private var captureModelReady = false
    @ObservationIgnored private var engineStopped = false
    @ObservationIgnored private let dependencies: STTEngineDependencies
    /// Built eagerly in init: ownership changes reach it from both the main
    /// thread and the model-load task, and a lazy initializer is not thread-safe.
    @ObservationIgnored private var audioCapture: AudioCaptureLifecycle!
    @ObservationIgnored private let voiceTargetLock = NSLock()
    @ObservationIgnored private var voiceTargetKey: String?
    @ObservationIgnored private var recordingTargetKey: String?
    @ObservationIgnored private var requestedRecordingTargetKey: String?
    /// Non-nil when True Whisper owns Caps Lock: each hold opens the camera
    /// instead of the microphone, and neither the mic nor the model is used.
    @ObservationIgnored private let trueWhisper: TemplateClassifier?
    /// Non-nil when True Whisper reads whole sentences: like `trueWhisper`, but
    /// the text comes from the lip-reading service.
    @ObservationIgnored private let lipReader: LipReadingClient?
    /// RR-663: the microphone listens too, and each phrase comes from the one
    /// `PhraseArbiter` chooses.
    @ObservationIgnored private let readsLipsAndListens: Bool

    // MARK: - Init

    init(config: SttConfig, dependencies: STTEngineDependencies = .live) {
        self.dependencies = dependencies
        self.modelName = config.model
        self.inputMode = config.input_mode
        self.vadSensitivity = config.vad_sensitivity
        self.gesture = dependencies.makeGesture(
            config.holdsToTalk ? CapsLockGesture.holdActivationKey : config.activation_key
        )
        self.minSamples = sampleRate      // 1 second
        self.keepSamples = sampleRate * 200 / 1000  // 200ms
        self.recordingChunkSamples = sampleRate * 25
        self.recordingKeepSamples = sampleRate
        self.lipReader = Self.makeLipReader(config: config, dependencies: dependencies)
        self.readsLipsAndListens = lipReader != nil && config.true_whisper_mode == .both
        self.trueWhisper = Self.makeTrueWhisperClassifier(config: config, dependencies: dependencies)
        self.audioCapture = dependencies.makeCapture(
            { [weak self] samples in
                self?.audioBuffer.append(samples)
            },
            { [weak self] in
                guard let self else { return false }
                return self.isRecording || self.gesture.isRecording || self.isDictating
            }
        )
    }

    /// Words with fewer takes than this are left out, matching the settings
    /// rule that a word counts as enrolled from three takes.
    static let trueWhisperEnrolledTakes = 3
    static let trueWhisperMinimumFrames = 6
    /// The spike's decode defaults.
    static let trueWhisperMaxDistance = 1.5
    static let trueWhisperMinConfidence = 0.1

    /// Builds the classifier when True Whisper is on and at least two words
    /// are enrolled; otherwise logs why and leaves the microphone path in place.
    private static func makeTrueWhisperClassifier(
        config: SttConfig,
        dependencies: STTEngineDependencies
    ) -> TemplateClassifier? {
        guard config.true_whisper, config.true_whisper_mode == .commands else { return nil }
        guard config.input_mode == "caps_lock_toggle" else {
            dependencies.log("[STTEngine] True Whisper needs Caps Lock input; using the microphone.")
            return nil
        }
        let templates = dependencies.loadTrueWhisperTemplates()
        let counts = Dictionary(grouping: templates, by: \.label).mapValues(\.count)
        let enrolled = templates.filter { counts[$0.label, default: 0] >= trueWhisperEnrolledTakes }
        guard let classifier = TemplateClassifier(templates: enrolled, useVelocity: true) else {
            dependencies.log("[STTEngine] True Whisper is on but fewer than 2 words are enrolled; using the microphone.")
            return nil
        }
        dependencies.log("[STTEngine] True Whisper active: Caps Lock reads lips. words=\(classifier.labels.joined(separator: ","))")
        return classifier
    }

    /// The sentences mode never falls back to the microphone: without its model
    /// or service each capture says so instead.
    private static func makeLipReader(config: SttConfig, dependencies: STTEngineDependencies) -> LipReadingClient? {
        guard config.true_whisper, config.true_whisper_mode != .commands else { return nil }
        guard config.input_mode == "caps_lock_toggle" else {
            dependencies.log("[STTEngine] True Whisper needs Caps Lock input; using the microphone.")
            return nil
        }
        dependencies.log("[STTEngine] True Whisper active: reads sentences from the lips"
            + (config.true_whisper_mode == .both ? " and listens." : "."))
        return dependencies.makeLipReader()
    }

    /// True when Caps Lock captures from the camera rather than the microphone.
    var usesTrueWhisper: Bool { readsLips && !readsLipsAndListens }

    /// True when Caps Lock turns the camera on, with or without the microphone.
    var readsLips: Bool { trueWhisper != nil || lipReader != nil }

    /// What a capture listens to.
    var voiceInput: VoiceInput { readsLipsAndListens ? .both : readsLips ? .trueWhisper : .voice }

    /// Stops the lip-reading service and drops a capture it is reading.
    func stopLipReading() { lipReader?.stop() }

    /// Caps Lock key events the gesture's monitors have seen (no key contents).
    var capsLockKeyEventCount: Int { gesture.capsLockKeyEventCount }

    /// The gesture's global key monitor is installed (RR-517). Until it is,
    /// Caps Lock and the hotkeys only reach Relay Runner while it is in front.
    var isGlobalKeyMonitorAttached: Bool { gesture.hasGlobalKeyMonitor }

    /// The microphone stream is open and a press can start recording.
    var isMicrophoneCaptureReady: Bool { isCaptureReady() }

    /// Inject the modal-confirmation hooks for Relay Actions `propose_action`
    /// prompts. When `stateMachine.pendingConfirmation != nil`, double-tap
    /// Option/Control are routed to `resolver(true|false)` instead of the
    /// default play/cancel behavior. AppState calls this once during
    /// startOverlay() to bridge the gesture monitor to the ActionsConfirmBus
    /// actor without exposing the private gesture object.
    func wireConfirmationGate(stateMachine: StateMachine, resolver: @escaping (Bool) -> Void) {
        gesture.stateMachine = stateMachine
        gesture.confirmationResolver = resolver
    }

    // MARK: - Lifecycle

    func start() async throws {
        dependencies.prepareVoiceOutput()

        if usesTrueWhisper {
            // Lip reading needs neither the speech model nor the microphone.
            dependencies.log("[STTEngine] True Whisper owns Caps Lock; speech model not loaded.")
        } else {
            // Load model (with download progress feedback)
            dependencies.log("[STTEngine] Loading model: \(modelName)...")
            statusMessage = "Loading STT model..."
            _ = dependencies.writeVoiceOutput("__STATUS__:Loading \(modelName) model...")

            let manager: AsrManager
            do {
                manager = try await dependencies.loadModel(modelName) { [weak self] message in
                    Task { @MainActor in
                        self?.statusMessage = message
                    }
                    _ = self?.dependencies.writeVoiceOutput("__STATUS__:\(message)")
                    self?.dependencies.log("[STTEngine] \(message)")
                }
            } catch {
                dependencies.log("[STTEngine] Start failed: model load error=\(error)")
                throw error
            }
            // A model load that finishes after stop() must not reopen the mic.
            guard !isEngineStopped else {
                dependencies.log("[STTEngine] Model load finished after stop; capture stays closed.")
                await manager.cleanup()
                return
            }
            self.asrManager = manager
            dependencies.log("[STTEngine] Model loaded.")
        }
        statusMessage = "Listening"
        _ = dependencies.writeVoiceOutput("__STATUS__:Listening")

        audioCapture.onWillReconfigure = { [weak self] interruption in
            self?.prepareForCaptureReconfiguration(interruption)
        }
        audioCapture.onRecovery = { [weak self] recovery in
            self?.captureDidRecover(recovery)
        }
        audioCapture.onSilentInputNotice = { [weak self] notice in
            self?.silentInputNotice = notice
        }
        do {
            guard try markModelReadyAndApplyOwnership() else { return }
        } catch {
            dependencies.log("[STTEngine] Start failed: microphone capture error=\(error)")
            _ = dependencies.writeVoiceOutput("__CONTINUITY__:capture_failed")
            throw error
        }

        // Start processing loop
        processingTask = Task { [weak self] in
            guard let self else { return }
            if self.inputMode == "caps_lock_toggle" {
                try await self.runCapsLockMode()
            } else {
                try await self.runAlwaysOnMode()
            }
        }
    }

    /// Resolves the explicit model name (rejecting unknown names and Phonon on
    /// macOS 14 before any I/O), then prepares a verified, smoke-tested manager
    /// through the shared coordinator Note Taker also uses.
    static func loadSTTModel(
        modelName: String,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> AsrManager {
        let model = try STTModel.resolve(modelName)
        return try await STTModelPreparation.shared.prepareManager(for: model) { phase in
            progress(phase.statusText(for: model))
        }
    }

    /// Session-level microphone ownership. The model and gestures stay live
    /// regardless; microphone capture runs only while an owner allows it.
    /// Idempotent, so callers may re-assert the current owner freely.
    func setCaptureAllowed(_ allowed: Bool) {
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        guard captureAllowed != allowed else { return }
        captureAllowed = allowed
        // The session is over, so the lip-reading model need not stay loaded.
        if !allowed { lipReader?.stop() }
        // A dictation keeps its microphone; its end applies the new owner.
        guard !fieldDictationCaptureOpen else { return }
        if !allowed {
            // The owner is gone: drop any half-spoken command with the mic.
            gesture.reset()
            isRecording = false
            partialTranscription = ""
            abandonDictation()
        }
        do {
            try applyCaptureOwnershipLocked()
        } catch {
            setCaptureReady(false)
            let message = "Microphone capture could not start. Check the input device."
            statusMessage = message
            _ = dependencies.writeVoiceOutput("__CONTINUITY__:capture_failed")
            _ = dependencies.writeVoiceOutput("__STATUS__:\(message)")
            dependencies.log("[STTEngine] Audio capture start failed: \(error)")
        }
    }

    private var isEngineStopped: Bool {
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        return engineStopped
    }

    /// Returns false when stop() won the race with the model load.
    private func markModelReadyAndApplyOwnership() throws -> Bool {
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        guard !engineStopped else { return false }
        captureModelReady = true
        try applyCaptureOwnershipLocked()
        return true
    }

    /// Session key focused for voice. Each recording is stamped with the key
    /// focused when it started so the shared bridge delivers it there (RR-398).
    var voiceTargetSessionKey: String? {
        get {
            voiceTargetLock.lock()
            defer { voiceTargetLock.unlock() }
            return voiceTargetKey
        }
        set {
            voiceTargetLock.lock()
            voiceTargetKey = newValue
            voiceTargetLock.unlock()
        }
    }

    /// The key of a requested, current, or latest recording.
    var recordingVoiceTargetSessionKey: String? {
        voiceTargetLock.lock()
        defer { voiceTargetLock.unlock() }
        return requestedRecordingTargetKey ?? recordingTargetKey
    }

    /// Read-only UI meter; a different session must never show this capture.
    func recordingLevel(forSessionKey sessionKey: String) -> Float {
        guard isRecording, !isFieldDictating, recordingVoiceTargetSessionKey == sessionKey else { return 0 }
        return min(1, audioBuffer.recentRMS() * 20)
    }

    private func stampRecordingVoiceTarget() -> String? {
        voiceTargetLock.lock()
        defer { voiceTargetLock.unlock() }
        recordingTargetKey = requestedRecordingTargetKey ?? voiceTargetKey
        requestedRecordingTargetKey = nil
        return recordingTargetKey
    }

    var isCaptureAllowed: Bool {
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        return captureAllowed
    }

    /// Opens or closes capture to match ownership. Caller holds `captureOwnershipLock`.
    private func applyCaptureOwnershipLocked() throws {
        let shouldCapture = (captureAllowed || fieldDictationCaptureOpen)
            && captureModelReady && !engineStopped && !referenceAudioSuspended
        guard shouldCapture else {
            captureInterruptionLock.lock()
            captureInterruptionEpoch &+= 1
            captureReady = false
            captureInterruptionLock.unlock()
            resetRecordingBuffer()
            audioCapture.stop()
            return
        }
        if usesTrueWhisper && !fieldDictationCaptureOpen {
            // The camera opens per hold in runCapsLockMode; the mic opens
            // only for a dictation.
            audioCapture.stop()
            setCaptureReady(true)
            return
        }
        let route: AudioInputRoute?
        do {
            route = try audioCapture.start()
        } catch where readsLipsAndListens && !fieldDictationCaptureOpen {
            // The lips can still be read; each capture says what is missing.
            setCaptureReady(false)
            dependencies.log("[STTEngine] Audio capture start failed, lips only: \(error)")
            return
        }
        if let route {
            setCaptureReady(true)
            audioBuffer.accepting = inputMode != "caps_lock_toggle"
            dependencies.log(
                "[STTEngine] Audio capture started. device=\(route.deviceID) " +
                "format=\(route.sampleRate)Hz/\(route.channelCount)ch mode=\(inputMode)"
            )
        }
    }

    @discardableResult
    func toggleRecording(forSessionKey sessionKey: String? = nil) -> Bool {
        guard !referenceAudioSuspended else { return false }
        // Wheel actions name a session before the gesture loop polls. A focus
        // change in that interval must not redirect the requested recording.
        voiceTargetLock.lock()
        requestedRecordingTargetKey = isRecording || requestedRecordingTargetKey != nil ? nil : sessionKey
        voiceTargetLock.unlock()
        gesture.toggleActivation()
        return true
    }

    private var referenceAudioSuspended: Bool {
        captureInterruptionLock.lock()
        defer { captureInterruptionLock.unlock() }
        return referenceAudioToken != nil || remoteDeviceSuspension
    }

    private var remoteDeviceSuspended: Bool {
        captureInterruptionLock.lock()
        defer { captureInterruptionLock.unlock() }
        return remoteDeviceSuspension
    }

    /// Disconnects command capture while a phone is the active voice input.
    /// Unlike reference audio it never refuses: an in-flight Mac recording is
    /// dropped. Idempotent.
    func suspendForRemoteDevice() {
        captureInterruptionLock.lock()
        guard !remoteDeviceSuspension else { captureInterruptionLock.unlock(); return }
        remoteDeviceSuspension = true
        captureInterruptionEpoch &+= 1
        captureReady = false
        captureInterruptionLock.unlock()
        resetRecordingBuffer()
        gesture.reset()
        isRecording = false
        partialTranscription = ""
        abandonDictation()
        captureOwnershipLock.lock()
        audioCapture.stop()
        captureOwnershipLock.unlock()
    }

    /// `preservingGesture` keeps the key press that triggered a Mac takeover
    /// so it starts the recording instead of being swallowed.
    func resumeAfterRemoteDevice(preservingGesture: Bool = false) {
        captureInterruptionLock.lock()
        guard remoteDeviceSuspension else { captureInterruptionLock.unlock(); return }
        remoteDeviceSuspension = false
        captureInterruptionEpoch &+= 1
        captureInterruptionLock.unlock()
        resetRecordingBuffer()
        gesture.clearPendingGestures()
        if !preservingGesture { gesture.reset() }
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        do {
            try applyCaptureOwnershipLocked()
        } catch {
            setCaptureReady(false)
            statusMessage = "Microphone capture could not resume. Check the input device."
        }
    }

    private func checkRemoteTakeover() {
        guard remoteDeviceSuspended, gesture.activationPending else { return }
        onRemoteTakeover?()
    }

    /// Keeps the ASR model loaded but disconnects command capture so voice
    /// preview playback never becomes provider input.
    func suspendForReferenceAudio() throws -> UUID {
        captureInterruptionLock.lock()
        guard referenceAudioToken == nil, !isRecording, !gesture.isRecording, !isDictating else {
            captureInterruptionLock.unlock()
            throw VoicePreviewFailure.busy
        }
        let token = UUID()
        referenceAudioToken = token
        captureInterruptionEpoch &+= 1
        captureReady = false
        captureInterruptionLock.unlock()
        resetRecordingBuffer()
        gesture.reset()
        captureOwnershipLock.lock()
        audioCapture.stop()
        captureOwnershipLock.unlock()
        return token
    }

    func resumeAfterReferenceAudio(_ token: UUID) {
        captureInterruptionLock.lock()
        guard referenceAudioToken == token else { captureInterruptionLock.unlock(); return }
        referenceAudioToken = nil
        captureInterruptionEpoch &+= 1
        captureInterruptionLock.unlock()
        resetRecordingBuffer()
        gesture.reset()
        // A stopped engine, or one whose session ended meanwhile, stays closed.
        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        do {
            try applyCaptureOwnershipLocked()
        } catch {
            setCaptureReady(false)
            statusMessage = "Microphone capture could not resume. Check the input device."
        }
    }

    /// Cancel an in-progress recording externally (e.g. no session to send to).
    func cancelRecording() {
        voiceTargetLock.lock()
        let hasRequestedRecording = requestedRecordingTargetKey != nil
        voiceTargetLock.unlock()
        guard isRecording || hasRequestedRecording else { return }
        // An in-flight partial or final inference must not publish cancelled text.
        captureInterruptionLock.lock()
        captureInterruptionEpoch &+= 1
        captureInterruptionLock.unlock()
        gesture.reset()
        resetRecordingBuffer()
        isRecording = false
        partialTranscription = ""
        endFieldDictationCapture()
    }

    // MARK: - Dictation (RR-633)

    /// Why tap to talk cannot start now, said to the user; nil when it can.
    var dictationUnavailableReason: String? {
        if usesTrueWhisper { return "Tap to talk is off while True Whisper reads your lips." }
        if inputMode != "caps_lock_toggle" { return "Tap to talk needs Caps Lock input. Always-on listening is on." }
        if remoteDeviceSuspended { return "Your iPhone is using the microphone." }
        if referenceAudioSuspended { return "A voice preview is playing." }
        captureOwnershipLock.lock()
        let modelReady = captureModelReady && !engineStopped
        let allowed = captureAllowed
        captureOwnershipLock.unlock()
        if !modelReady { return "Speech-to-text is still loading." }
        if !allowed { return "Speech-to-text is not listening right now." }
        if !isCaptureReady() { return "The microphone is unavailable. Check the input device." }
        if isFieldDictating { return "Dictation is typing at your cursor." }
        if !isDictating, isRecording || gesture.isRecording { return "A voice command is recording." }
        return nil
    }

    /// Starts filling the chat's text box from the microphone. False, and
    /// nothing changes, while `dictationUnavailableReason` names a reason.
    @discardableResult
    func beginDictation() -> Bool {
        guard !isDictating, dictationUnavailableReason == nil else { return false }
        withMutation(keyPath: \.isDictating) {
            publishedLock.lock()
            published.isDictating = true
            published.dictationTranscript = ""
            published.dictationStartRequested = true
            published.dictationStopRequested = false
            publishedLock.unlock()
        }
        onPublishedChange?()
        return true
    }

    /// Stops the dictation after one last pass over what was said. It stays
    /// `isDictating` until that pass has published the final words.
    func endDictation() {
        guard isDictating else { return }
        publishedLock.lock()
        published.dictationStopRequested = true
        publishedLock.unlock()
        onPublishedChange?()
    }

    /// The microphone's level while dictating, 0 to 1, for the chat's wave.
    var dictationLevel: Float {
        guard isDictating else { return 0 }
        return min(1, audioBuffer.recentRMS() * 20)
    }

    private enum DictationRequest { case start, stop }

    /// A pending start, then a pending stop, each cleared as it is read.
    private func takeDictationRequest() -> DictationRequest? {
        publishedLock.lock()
        defer { publishedLock.unlock() }
        if published.dictationStartRequested {
            published.dictationStartRequested = false
            return .start
        }
        if published.dictationStopRequested {
            published.dictationStopRequested = false
            return .stop
        }
        return nil
    }

    /// Ends the dictation where it is: its words so far stay published.
    private func abandonDictation() {
        guard isDictating else { return }
        withMutation(keyPath: \.isDictating) {
            publishedLock.lock()
            published.isDictating = false
            published.dictationStartRequested = false
            published.dictationStopRequested = false
            publishedLock.unlock()
        }
        onPublishedChange?()
    }

    /// The loop's last pass over a dictation: publishes its final words
    /// (unless the capture was interrupted meanwhile) and ends it.
    private func completeDictation(_ dictation: inout TranscriptAccumulator?) async throws {
        guard var active = dictation else {
            abandonDictation()
            return
        }
        dictation = nil
        let captureEpoch = currentCaptureEpoch()
        let audio = audioBuffer.get()
        if audio.count >= minSamples, let text = try await transcribeMeaningfulText(audio, reportContinuity: false) {
            active.refine(text)
        }
        resetRecordingBuffer()
        if captureEpochIsCurrent(captureEpoch), isDictating, active.hasTranscript {
            dictationTranscript = active.transcript
        }
        abandonDictation()
        dependencies.log("[STTEngine] Dictation ended")
    }

    func stop() {
        captureOwnershipLock.lock()
        engineStopped = true
        captureModelReady = false
        fieldDictationCaptureOpen = false
        captureOwnershipLock.unlock()
        fieldDictationModelTask?.cancel()
        fieldDictationModelTask = nil
        isFieldDictating = false
        gesture.stopMonitoring()
        audioBuffer.accepting = false
        captureInterruptionLock.lock()
        captureInterruptionEpoch &+= 1
        captureReady = false
        referenceAudioToken = nil
        remoteDeviceSuspension = false
        pendingCaptureInterruption = nil
        routeCancellationNoticePending = false
        captureInterruptionLock.unlock()
        processingTask?.cancel()
        processingTask = nil
        audioCapture.stop()
        lipReader?.stop()
        asrManager = nil
        isRecording = false
        partialTranscription = ""
        abandonDictation()
        statusMessage = ""
        silentInputNotice = nil
        resetRecordingBuffer()
        gesture.reset()
        dependencies.log("[STTEngine] Stopped.")
    }

    private func resetRecordingBuffer() {
        voiceTargetLock.lock()
        requestedRecordingTargetKey = nil
        voiceTargetLock.unlock()
        resetAudioBuffer()
    }

    private func resetAudioBuffer() {
        audioBuffer.accepting = false
        audioBuffer.clear()
        audioBuffer.setMaxSamples(AudioBuffer.defaultMaxSamples)
    }

    private func prepareForCaptureReconfiguration(_ interruption: AudioCaptureInterruption) {
        audioBuffer.accepting = false
        audioBuffer.clear()
        captureInterruptionLock.lock()
        captureInterruptionEpoch &+= 1
        captureReady = false
        if interruption.recordingOutcome == .cancelRecording {
            routeCancellationNoticePending = true
        }
        if let pendingCaptureInterruption {
            let outcome: AudioCaptureInterruption.RecordingOutcome =
                pendingCaptureInterruption.recordingOutcome == .cancelRecording ||
                interruption.recordingOutcome == .cancelRecording
                    ? .cancelRecording
                    : .idle
            self.pendingCaptureInterruption = AudioCaptureInterruption(
                reasons: pendingCaptureInterruption.reasons.union(interruption.reasons),
                recordingOutcome: outcome
            )
        } else {
            pendingCaptureInterruption = interruption
        }
        captureInterruptionLock.unlock()
    }

    private func takeCaptureInterruption() -> AudioCaptureInterruption? {
        captureInterruptionLock.lock()
        defer { captureInterruptionLock.unlock() }
        let interruption = pendingCaptureInterruption
        pendingCaptureInterruption = nil
        return interruption
    }

    private func currentCaptureEpoch() -> UInt64 {
        captureInterruptionLock.lock()
        defer { captureInterruptionLock.unlock() }
        return captureInterruptionEpoch
    }

    private func captureEpochIsCurrent(_ epoch: UInt64) -> Bool {
        currentCaptureEpoch() == epoch
    }

    private func setCaptureReady(_ ready: Bool) {
        captureInterruptionLock.lock()
        captureReady = ready
        captureInterruptionLock.unlock()
    }

    private func isCaptureReady() -> Bool {
        captureInterruptionLock.lock()
        defer { captureInterruptionLock.unlock() }
        return captureReady
    }

    private func captureDidRecover(_ recovery: AudioCaptureRecovery) {
        captureInterruptionLock.lock()
        let cancelledRecording = routeCancellationNoticePending
        routeCancellationNoticePending = false
        captureInterruptionLock.unlock()

        if let error = recovery.error {
            setCaptureReady(false)
            audioBuffer.accepting = false
            statusMessage = error.localizedDescription
            writeVoiceOutput("__CONTINUITY__:capture_failed")
            _ = dependencies.writeVoiceOutput("__STATUS__:\(error.localizedDescription)")
            dependencies.log(
                "[STTEngine] Audio route recovery failed. " +
                "reasons=\(recovery.reasons.sorted().joined(separator: ",")) error=\(error)"
            )
            return
        }

        guard let route = recovery.route else { return }
        setCaptureReady(true)
        audioBuffer.clear()
        audioBuffer.setMaxSamples(AudioBuffer.defaultMaxSamples)
        audioBuffer.accepting = inputMode != "caps_lock_toggle"
        let message = cancelledRecording
            ? "Microphone changed — recording cancelled. Ready to retry."
            : "Listening"
        statusMessage = message
        _ = dependencies.writeVoiceOutput("__STATUS__:\(message)")
        let previousID = recovery.previousRoute.map { String($0.deviceID) } ?? "none"
        NSLog(
            "[STTEngine] Audio route recovered. previous=\(previousID) " +
            "current=\(route.deviceID) format=\(route.sampleRate)Hz/\(route.channelCount)ch " +
            "reasons=\(recovery.reasons.sorted().joined(separator: ","))"
        )
    }

    // MARK: - Dictation capture (RR-640)

    /// Opens the microphone for a dictation, with or without a session, and
    /// clears the agent target so no session shows or cancels it. Returns
    /// false when the microphone cannot open.
    private func beginFieldDictationCapture() -> Bool {
        voiceTargetLock.lock()
        recordingTargetKey = nil
        requestedRecordingTargetKey = nil
        voiceTargetLock.unlock()

        captureOwnershipLock.lock()
        defer { captureOwnershipLock.unlock() }
        fieldDictationCaptureOpen = true
        // A session's microphone is already open; anything else opens it now.
        if !(captureAllowed && !usesTrueWhisper) {
            do {
                try applyCaptureOwnershipLocked()
            } catch {
                dependencies.log("[STTEngine] Dictation could not open the microphone: \(error)")
            }
        }
        guard isCaptureReady() else {
            fieldDictationCaptureOpen = false
            try? applyCaptureOwnershipLocked()
            return false
        }
        if usesTrueWhisper, asrManager == nil, fieldDictationModelTask == nil {
            let load = dependencies.loadModel
            let modelName = modelName
            fieldDictationModelTask = Task { try? await load(modelName) { _ in } }
        }
        return true
    }

    /// Hands the microphone back to the session owner, or closes it.
    private func endFieldDictationCapture() {
        captureOwnershipLock.lock()
        if fieldDictationCaptureOpen {
            fieldDictationCaptureOpen = false
            if !(captureAllowed && !usesTrueWhisper) {
                do {
                    try applyCaptureOwnershipLocked()
                } catch {
                    setCaptureReady(false)
                }
            }
        }
        captureOwnershipLock.unlock()
        isFieldDictating = false
    }

    /// The speech model for a dictation under True Whisper, loaded on first use.
    private func fieldDictationSpeechModel() async -> AsrManager? {
        if let asrManager { return asrManager }
        guard let task = fieldDictationModelTask else { return nil }
        let manager = await task.value
        if manager == nil { fieldDictationModelTask = nil }
        asrManager = manager
        return manager
    }

    // MARK: - Always-on mode

    private func runAlwaysOnMode() async throws {
        var transcribeCounter = 0

        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(pollMs))
            if referenceAudioSuspended { checkRemoteTakeover(); continue }
            _ = takeCaptureInterruption()
            transcribeCounter += 1
            if transcribeCounter < stepMs / pollMs { continue }
            transcribeCounter = 0

            let audio = audioBuffer.get()
            guard audio.count >= minSamples else { continue }

            let rms = sqrt(audio.map { $0 * $0 }.reduce(0, +) / Float(audio.count))
            guard rms >= vadThreshold else { continue }

            guard let manager = asrManager else { continue }
            let captureEpoch = currentCaptureEpoch()
            _ = dependencies.writeVoiceOutput("__CONTINUITY__:transcription_started")
            let rawText: String
            do {
                rawText = try await dependencies.transcribe(manager, audio)
            } catch {
                _ = dependencies.writeVoiceOutput("__CONTINUITY__:transcription_failed")
                throw error
            }
            guard captureEpochIsCurrent(captureEpoch),
                  let text = TranscriptFilter.meaningfulText(rawText)
            else { continue }

            if writeVoiceOutput(text) { NSLog("[STTEngine] >> \(text)") }
            audioBuffer.clearExceptKeep(keepSamples)
        }
    }

    // MARK: - Caps Lock toggle mode

    /// Brief delay before capturing speech, so media has time to pause
    /// and any bleed-through audio is discarded.
    private let mediaSettleMs = 500

    private func runCapsLockMode() async throws {
        var transcript = TranscriptAccumulator()
        var transcribeCounter = 0
        var mediaSettleDeadline: Date?
        var lipCapture: LipCapture?
        var sentenceCapture: SentenceCapture?
        var bothCapture: BothCapture?
        /// RR-633: the chat dictation in progress, owned by this loop.
        var dictation: TranscriptAccumulator?
        defer {
            if let lipCapture { _ = stopLipCapture(lipCapture) }
            sentenceCapture?.source.stop()
            bothCapture?.end(stoppingService: true)
            lipReader?.stop()
        }

        // Don't accumulate audio while idle — saves memory over long sessions.
        // A wheel request made before this loop started keeps its target.
        resetAudioBuffer()
        dependencies.log("[STTEngine] Activation key loop started")

        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(pollMs))

            // The camera is on only while the key is held: a tap, cancel,
            // dropped owner or suspension turns it off.
            if let capture = lipCapture, !gesture.isActivationHeld || !captureEpochIsCurrent(capture.epoch) {
                _ = stopLipCapture(capture)
                lipCapture = nil
            }

            if let capture = sentenceCapture,
               !captureEpochIsCurrent(capture.epoch) || !isCaptureAllowed
                || !(capture.isFinishing || gesture.isActivationHeld) {
                endSentenceCapture(&sentenceCapture)
            }

            if let capture = bothCapture {
                if capture.hasLips, isRecording, !captureEpochIsCurrent(capture.epoch), let interruption = takeCaptureInterruption() {
                    // The microphone changed or went away: read on without it.
                    captureInterruptionLock.lock()
                    routeCancellationNoticePending = false
                    capture.epoch = captureInterruptionEpoch
                    captureInterruptionLock.unlock()
                    loseMicrophone(of: capture, reason: interruption.reasons.sorted().joined(separator: ","))
                }
                if !captureEpochIsCurrent(capture.epoch) || !isCaptureAllowed
                    || !(capture.isFinishing || gesture.isActivationHeld) {
                    endBothCapture(&bothCapture)
                }
            }

            // A dictation ended from outside the loop (the session's end, a
            // phone taking the microphone, stop) leaves its words as they were.
            if dictation != nil, !isDictating {
                dictation = nil
                resetRecordingBuffer()
            }

            if referenceAudioSuspended {
                transcript.reset()
                mediaSettleDeadline = nil
                if isFieldDictating { endFieldDictationCapture() }
                checkRemoteTakeover()
                // Double-Shift still opens the Workspace while the phone holds
                // the microphone; only the recording gestures are suspended.
                if gesture.takeBoardToggle() {
                    requestBoardToggle()
                    NSLog("[STTEngine] Workspace toggle requested (double-tap Shift) while suspended")
                }
                if let direction = gesture.takeAgentCycle() {
                    agentCycleRequested = direction
                    NSLog("[STTEngine] Agent switch requested (\(direction == .forward ? "Shift-Option" : "Shift-Control")) while suspended")
                }
                continue
            }

            if let interruption = takeCaptureInterruption() {
                let cancelledRecording = interruption.recordingOutcome == .cancelRecording
                gesture.reset()
                transcript.reset()
                resetRecordingBuffer()
                isRecording = false
                partialTranscription = ""
                mediaSettleDeadline = nil
                if dictation != nil {
                    dictation = nil
                    abandonDictation()
                }
                let wasFieldDictating = isFieldDictating
                if wasFieldDictating { endFieldDictationCapture() }
                if cancelledRecording && wasFieldDictating {
                    wasCancelled = true
                    NSLog("[STTEngine] Dictation cancelled for audio route recovery.")
                } else if cancelledRecording {
                    wasCancelled = true
                    let message = "Microphone changed — recording cancelled. Ready to retry."
                    statusMessage = message
                    writeVoiceOutput("__CANCEL__")
                    writeVoiceOutput("__STATUS__:\(message)")
                    NSLog(
                        "[STTEngine] Recording cancelled for audio route recovery. " +
                        "reasons=\(interruption.reasons.sorted().joined(separator: ","))"
                    )
                }
                continue
            }

            // Sent, and the service is still reading. Like the speech model's
            // last pass this holds back new recordings, but it can be cancelled.
            if sentenceCapture?.isFinishing == true {
                if gesture.takeCancel() {
                    cancelSentenceCapture(&sentenceCapture)
                } else {
                    updateSentenceCapture(&sentenceCapture)
                }
                continue
            }

            if bothCapture?.isFinishing == true {
                if gesture.takeCancel() {
                    cancelBothCapture(&bothCapture)
                } else {
                    try await deliverBothCapture(&bothCapture)
                }
                continue
            }

            // RR-633: tap to talk in the chat starts and stops here, so the
            // audio buffer has one owner at a time.
            switch takeDictationRequest() {
            case .start:
                if dictation == nil, !isRecording, !gesture.isRecording, isCaptureReady() {
                    resetRecordingBuffer()
                    audioBuffer.setMaxSamples(nil)
                    audioBuffer.accepting = true
                    dictation = TranscriptAccumulator()
                    transcribeCounter = 0
                    dependencies.log("[STTEngine] Dictation started")
                } else if dictation == nil {
                    abandonDictation()
                }
            case .stop:
                try await completeDictation(&dictation)
                if !isDictating { continue }
            case nil:
                break
            }

            // Poll gesture detector
            if let event = gesture.poll(currentSegment: transcript.transcript) {
                // RR-640: one dictation at a time. The dictation key does
                // nothing while the chat's tap to talk is listening.
                if dictation != nil, case .startRecording(.dictation) = event {
                    dependencies.log("[STTEngine] Field dictation ignored: chat dictation is listening")
                    gesture.reset()
                    continue
                }
                // A voice gesture takes the microphone: the dictation keeps
                // what it heard and ends first. Play, the Workspace toggle and
                // the agent switch leave it running.
                if dictation != nil {
                    switch event {
                    case .play, .boardToggle, .cycleAgent: break
                    default: try await completeDictation(&dictation)
                    }
                }
                switch event {
                case .startRecording(.dictation):
                    guard !tutorialActive else {
                        // The onboarding tutorial teaches the agent key only.
                        dependencies.log("[STTEngine] Dictation ignored during the tutorial")
                        gesture.reset()
                        continue
                    }
                    guard beginFieldDictationCapture() else {
                        dependencies.log("[STTEngine] Dictation ignored: microphone capture not ready")
                        gesture.reset()
                        resetRecordingBuffer()
                        continue
                    }
                    if let previous = lipCapture {
                        _ = stopLipCapture(previous)
                        lipCapture = nil
                    }
                    // Stop agent playback as the agent key does; the reply stays
                    // replayable. Nothing else of a dictation reaches the FIFO.
                    writeVoiceOutput("__TTS_STOP__")
                    audioBuffer.setMaxSamples(nil)
                    audioBuffer.accepting = true
                    audioBuffer.clear()
                    transcript.reset()
                    mediaSettleDeadline = Date().addingTimeInterval(Double(mediaSettleMs) / 1000)
                    isFieldDictating = true
                    isRecording = true
                    partialTranscription = "Preparing\u{2026}"
                    NSLog("[STTEngine] Dictation settling (\(mediaSettleMs)ms for media pause)")

                case .startRecording(.agent):
                    // No session owns the mic: keep it closed, skip __TTS_STOP__,
                    // and let AppState show the session affordance instead.
                    guard isCaptureAllowed else {
                        dependencies.log("[STTEngine] Activation ignored: no session owns capture")
                        gesture.reset()
                        resetRecordingBuffer()
                        isRecording = false
                        partialTranscription = ""
                        captureOwnerRequestedSerial += 1
                        continue
                    }
                    // Both goes on with the lips when there is no microphone.
                    guard readsLipsAndListens || isCaptureReady() else {
                        dependencies.log("[STTEngine] Activation ignored: microphone capture not ready")
                        gesture.reset()
                        resetRecordingBuffer()
                        isRecording = false
                        partialTranscription = ""
                        writeVoiceOutput("__CONTINUITY__:capture_failed")
                        let message = statusMessage.isEmpty
                            ? "Microphone input is recovering. Try again in a moment."
                            : statusMessage
                        writeVoiceOutput("__STATUS__:\(message)")
                        continue
                    }
                    // Kill TTS playback immediately (but don't notify Claude yet —
                    // that waits until after settle to avoid breaking double-tap play)
                    writeVoiceOutput("__TTS_STOP__")
                    if let targetKey = stampRecordingVoiceTarget() {
                        writeVoiceOutput("__VOICE_TARGET__:\(targetKey)")
                    }
                    if readsLipsAndListens {
                        transcribeCounter = 0
                        startBothCapture(&bothCapture)
                        continue
                    }
                    if lipReader != nil {
                        startSentenceCapture(&sentenceCapture)
                        continue
                    }
                    if trueWhisper != nil {
                        if let previous = lipCapture { _ = stopLipCapture(previous) }
                        lipCapture = startLipCapture()
                        guard lipCapture != nil else {
                            gesture.reset()
                            resetRecordingBuffer()
                            isRecording = false
                            partialTranscription = ""
                            reportTrueWhisperStatus("True Whisper: camera unavailable")
                            continue
                        }
                    }
                    audioBuffer.setMaxSamples(nil)
                    audioBuffer.accepting = true
                    audioBuffer.clear()
                    transcript.reset()
                    mediaSettleDeadline = Date().addingTimeInterval(Double(mediaSettleMs) / 1000)
                    isRecording = true
                    recordingStartedSerial += 1
                    partialTranscription = "Preparing\u{2026}"
                    NSLog("[STTEngine] Settling (\(mediaSettleMs)ms for media pause)")
                    writeVoiceOutput("__STATUS__:preparing...")

                case .stopRecording(_) where isFieldDictating, .interrupt where isFieldDictating:
                    try await finishFieldDictation(&transcript)
                    mediaSettleDeadline = nil

                case .cancel where isFieldDictating, .discard where isFieldDictating:
                    // Nothing is typed, and the agent is not cancelled.
                    NSLog("[STTEngine] Dictation \(event == .cancel ? "cancelled (2x Ctrl)" : "discarded (keyboard shortcut)")")
                    if event == .cancel {
                        // A Caps Lock left on starts nothing until pressed again.
                        gesture.reset()
                    }
                    transcript.reset()
                    resetRecordingBuffer()
                    isRecording = false
                    wasCancelled = true
                    partialTranscription = ""
                    mediaSettleDeadline = nil
                    endFieldDictationCapture()

                case .stopRecording(_) where readsLipsAndListens, .interrupt where readsLipsAndListens:
                    do {
                        try await bothCapture?.finish()
                    } catch {
                        try microphoneFailed(bothCapture, error)
                        try await bothCapture?.finish()
                    }
                    try await deliverBothCapture(&bothCapture)
                    continue

                case .cancel where bothCapture != nil:
                    cancelBothCapture(&bothCapture)
                    continue

                case .stopRecording(_) where lipReader != nil, .interrupt where lipReader != nil:
                    // The key was released: the camera goes off, and the loop
                    // delivers the text once the service has it.
                    sentenceCapture?.source.stop()
                    sentenceCapture?.isFinishing = true
                    lipReader?.finish()
                    continue

                case .stopRecording(_):
                    if let classifier = trueWhisper {
                        finishTrueWhisperHold(&lipCapture, classifier: classifier)
                        transcript.reset()
                        resetRecordingBuffer()
                        isRecording = false
                        partialTranscription = ""
                        mediaSettleDeadline = nil
                        continue
                    }
                    let captureEpoch = currentCaptureEpoch()
                    let finalText = try await finalizeRecordingTranscript(into: &transcript)
                    guard captureEpochIsCurrent(captureEpoch) else { continue }
                    if let finalText {
                        if tutorialActive {
                            tutorialTranscriptSerial += 1
                            NSLog("[STTEngine] Tutorial transcript consumed locally")
                        } else if writeVoiceOutput(finalText) {
                            deliveredTranscriptSerial += 1
                            NSLog("[STTEngine] >> \(finalText)")
                            onTranscriptDelivered?(finalText, recordingVoiceTargetSessionKey)
                        }
                    }
                    transcript.reset()
                    resetRecordingBuffer()
                    isRecording = false
                    partialTranscription = ""
                    mediaSettleDeadline = nil

                case .cancel where sentenceCapture != nil:
                    cancelSentenceCapture(&sentenceCapture)
                    continue

                case .cancel, .discard:
                    endSentenceCapture(&sentenceCapture)
                    endBothCapture(&bothCapture)
                    if let capture = lipCapture {
                        _ = stopLipCapture(capture)
                        lipCapture = nil
                    }
                    if event == .cancel {
                        writeVoiceOutput("__CANCEL__")
                        NSLog("[STTEngine] Cancelled (2x Ctrl)")
                    } else {
                        // Only the recording is dropped; the agent keeps working.
                        NSLog("[STTEngine] Hold discarded (keyboard shortcut)")
                    }
                    transcript.reset()
                    resetRecordingBuffer()
                    isRecording = false
                    wasCancelled = true
                    partialTranscription = ""
                    mediaSettleDeadline = nil

                case .interrupt:
                    // Releasing a True Whisper hold always arrives here: lip
                    // reading leaves no live transcript segment.
                    if let classifier = trueWhisper {
                        finishTrueWhisperHold(&lipCapture, classifier: classifier)
                        transcript.reset()
                        resetRecordingBuffer()
                        isRecording = false
                        partialTranscription = ""
                        mediaSettleDeadline = nil
                        continue
                    }
                    let captureEpoch = currentCaptureEpoch()
                    let finalText = try await finalizeRecordingTranscript(into: &transcript)
                    guard captureEpochIsCurrent(captureEpoch) else { continue }
                    if let finalText {
                        if tutorialActive {
                            tutorialTranscriptSerial += 1
                            NSLog("[STTEngine] Tutorial transcript consumed locally")
                        } else if writeVoiceOutput(finalText) {
                            deliveredTranscriptSerial += 1
                            NSLog("[STTEngine] >> \(finalText)")
                            onTranscriptDelivered?(finalText, recordingVoiceTargetSessionKey)
                        }
                    } else {
                        // An empty hold sends nothing: talking over a reply
                        // already stops it, and Cancel stops the agent.
                        NSLog("[STTEngine] Empty hold released; nothing sent")
                    }
                    transcript.reset()
                    resetRecordingBuffer()
                    isRecording = false
                    partialTranscription = ""
                    mediaSettleDeadline = nil

                case .play:
                    let detectedAt = Date()
                    requestPlay(detectedAt: detectedAt)
                    writeVoiceOutput(Self.playControl(detectedAt: detectedAt))
                    NSLog("[STTEngine] >> __PLAY__ (double-tap)")
                    continue

                case .boardToggle:
                    requestBoardToggle()
                    NSLog("[STTEngine] Workspace toggle requested (double-tap Shift)")
                    continue

                case .cycleAgent(let direction):
                    agentCycleRequested = direction
                    NSLog("[STTEngine] Agent switch requested (\(direction == .forward ? "Shift-Option" : "Shift-Control"))")
                    continue
                }
            }

            if sentenceCapture != nil {
                updateSentenceCapture(&sentenceCapture)
                continue
            }

            if let capture = bothCapture {
                transcribeCounter += 1
                let listens = transcribeCounter >= stepMs / pollMs
                if listens { transcribeCounter = 0 }
                try await updateBothCapture(&bothCapture, capture, listens: listens)
                continue
            }

            // RR-633: the dictation's words, refined about twice a second.
            if var active = dictation {
                transcribeCounter += 1
                if transcribeCounter < stepMs / pollMs { continue }
                transcribeCounter = 0
                let audio = audioBuffer.get()
                guard audio.count >= minSamples else { continue }
                let captureEpoch = currentCaptureEpoch()
                let text = try await transcribeMeaningfulText(audio, reportContinuity: false)
                guard captureEpochIsCurrent(captureEpoch), isDictating, dictation != nil else { continue }
                if let text {
                    active.refine(text)
                    dictationTranscript = active.transcript
                }
                if audio.count >= recordingChunkSamples {
                    active.commitLiveSegment()
                    audioBuffer.discardPrefix(upTo: audio.count, keeping: recordingKeepSamples)
                    dictationTranscript = active.transcript
                }
                dictation = active
                continue
            }

            // Media settle: wait for audio bleed-through to clear before recording
            if let deadline = mediaSettleDeadline {
                if Date() >= deadline {
                    audioBuffer.clear()
                    mediaSettleDeadline = nil
                    partialTranscription = ""
                    if gesture.isRecording {
                        // Recording barge-in is speech-only. The completed
                        // transcript is classified before any provider preemption.
                        NSLog("[STTEngine] Recording (settled, speech muted)")
                    } else {
                        NSLog("[STTEngine] Settle expired (awaiting gesture)")
                    }
                    if !isFieldDictating { writeVoiceOutput("__STATUS__:recording...") }
                }
                continue  // Skip transcription during settle period
            }

            // Update published recording state
            let nowRecording = gesture.isRecording
            if !nowRecording, isFieldDictating {
                if !gesture.isActivationHeld {
                    // Released before the recording threshold: nothing to type.
                    transcript.reset()
                    resetRecordingBuffer()
                    isRecording = false
                    partialTranscription = ""
                    endFieldDictationCapture()
                }
                continue
            }
            if nowRecording != isRecording {
                isRecording = nowRecording
                if nowRecording {
                    dependencies.log("[STTEngine] Recording...")
                    if !isFieldDictating { writeVoiceOutput("__STATUS__:recording...") }
                }
            }

            // If not recording, nothing to transcribe
            guard gesture.isRecording else { continue }

            // Throttle transcription to ~500ms
            transcribeCounter += 1
            if transcribeCounter < stepMs / pollMs { continue }
            transcribeCounter = 0

            let audio = audioBuffer.get()
            guard audio.count >= minSamples else { continue }

            let captureEpoch = currentCaptureEpoch()
            let dictating = isFieldDictating
            let text = try await transcribeMeaningfulText(audio, reportContinuity: !dictating)
            guard captureEpochIsCurrent(captureEpoch) else { continue }

            if let text {
                transcript.refine(text)
                speechDetectedSerial += 1
                let renderedTranscript = transcript.transcript
                partialTranscription = renderedTranscript
                if !dictating {
                    NSLog("[STTEngine] (refining) \(renderedTranscript)")
                    writeVoiceOutput("__STATUS__:(refining) \(renderedTranscript)")
                }
            }

            // Roll over even when the chunk was silent, so a long pause cannot
            // grow the snapshot (and each inference) without bound.
            if audio.count >= recordingChunkSamples {
                transcript.commitLiveSegment()
                audioBuffer.discardPrefix(upTo: audio.count, keeping: recordingKeepSamples)
                partialTranscription = transcript.transcript
            }
        }
    }

    // MARK: - True Whisper

    private struct LipCapture {
        let source: FrameSource
        let buffer: FrameBuffer
        let epoch: UInt64
    }

    private func startLipCapture() -> LipCapture? {
        let source = dependencies.makeFrameSource()
        let buffer = FrameBuffer()
        source.onFrame = { t, g in buffer.push(t, g) }
        do {
            try source.start()
        } catch {
            source.onFrame = nil
            source.stop()
            dependencies.log("[STTEngine] True Whisper camera failed to start: \(error)")
            return nil
        }
        NSLog("[STTEngine] True Whisper camera on")
        return LipCapture(source: source, buffer: buffer, epoch: currentCaptureEpoch())
    }

    /// Turns the camera off and returns the frames collected during the hold.
    private func stopLipCapture(_ capture: LipCapture) -> [[Double]] {
        capture.source.stop()
        capture.source.onFrame = nil
        return capture.buffer.drain().map(\.g)
    }

    /// Ends a hold: camera off first, then classify and deliver the word the
    /// way a spoken transcript is delivered. A rejected hold sends nothing.
    private func finishTrueWhisperHold(_ capture: inout LipCapture?, classifier: TemplateClassifier) {
        guard let active = capture else { return }
        capture = nil
        let frames = stopLipCapture(active)
        guard captureEpochIsCurrent(active.epoch),
              let label = recognizeLipFrames(frames, classifier: classifier)
        else { return }
        if tutorialActive {
            tutorialTranscriptSerial += 1
            NSLog("[STTEngine] Tutorial transcript consumed locally")
        } else if writeVoiceOutput(label) {
            deliveredTranscriptSerial += 1
            NSLog("[STTEngine] >> \(label)")
        }
    }

    private func recognizeLipFrames(_ frames: [[Double]], classifier: TemplateClassifier) -> String? {
        guard frames.count >= Self.trueWhisperMinimumFrames else {
            dependencies.log("[STTEngine] True Whisper decision label=none confidence=0.000 frames=\(frames.count) accepted=false")
            reportTrueWhisperStatus("True Whisper: no face seen")
            return nil
        }
        let prediction = classifier.predict(
            frames,
            maxDistance: Self.trueWhisperMaxDistance,
            minConfidence: Self.trueWhisperMinConfidence
        )
        dependencies.log(
            "[STTEngine] True Whisper decision label=\(prediction.best ?? "none") " +
            String(format: "confidence=%.3f ", prediction.confidence) +
            "frames=\(frames.count) accepted=\(prediction.accepted)"
        )
        guard prediction.accepted, let label = prediction.best else {
            reportTrueWhisperStatus("True Whisper: no confident match")
            return nil
        }
        return label
    }

    // MARK: - True Whisper sentences

    private struct SentenceCapture {
        let source: SentenceFrameSource
        let epoch: UInt64
        /// The camera is off and the service was asked for its last text.
        var isFinishing = false
        var announcedReady = false
    }

    private func startSentenceCapture(_ capture: inout SentenceCapture?) {
        guard let lipReader else { return }
        let source = dependencies.makeSentenceFrameSource()
        do {
            try lipReader.begin()
            source.onFrame = { [weak lipReader] in lipReader?.send($0) }
            try source.start()
        } catch {
            dependencies.log("[STTEngine] True Whisper capture failed to start: \(error)")
            source.stop()
            lipReader.end()
            gesture.reset()
            resetRecordingBuffer()
            isRecording = false
            partialTranscription = ""
            let reason = (error as? LipReadingClient.Failure)?.message ?? "camera unavailable"
            reportTrueWhisperStatus("True Whisper: \(reason)")
            return
        }
        NSLog("[STTEngine] True Whisper camera on")
        capture = SentenceCapture(source: source, epoch: currentCaptureEpoch())
        isRecording = true
        recordingStartedSerial += 1
        partialTranscription = "Preparing\u{2026}"
        writeVoiceOutput("__STATUS__:preparing...")
    }

    /// Shows what has been read so far, and ends the capture when the service
    /// has its text or has failed.
    private func updateSentenceCapture(_ capture: inout SentenceCapture?) {
        guard let reading = lipReader?.reading else {
            endSentenceCapture(&capture)
            return
        }
        guard let outcome = reading.outcome else {
            if reading.isReady, capture?.announcedReady == false {
                capture?.announcedReady = true
                writeVoiceOutput("__STATUS__:recording...")
            }
            if !reading.text.isEmpty, reading.text != partialTranscription { speechDetectedSerial += 1 }
            partialTranscription = reading.isReady ? reading.text : "Preparing\u{2026}"
            return
        }
        // Also when the session ended since the loop last looked.
        let isCurrent = capture.map { captureEpochIsCurrent($0.epoch) } ?? false
        switch outcome {
        case _ where !isCurrent:
            break
        case .failed(let failure):
            // A Caps Lock left on starts nothing until pressed again.
            if capture?.isFinishing == false { gesture.reset() }
            dependencies.log("[STTEngine] True Whisper sentences failed: \(failure)")
            reportTrueWhisperStatus("True Whisper: \(failure.message)")
        case .text(""):
            reportTrueWhisperStatus("True Whisper: nothing read")
        case .text(let text):
            if tutorialActive {
                tutorialTranscriptSerial += 1
                NSLog("[STTEngine] Tutorial transcript consumed locally")
            } else if writeVoiceOutput(text) {
                deliveredTranscriptSerial += 1
                onTranscriptDelivered?(text, recordingVoiceTargetSessionKey)
            }
        }
        endSentenceCapture(&capture)
    }

    /// Double-tap Control: nothing is sent, and the agent is cancelled as in a
    /// spoken recording.
    private func cancelSentenceCapture(_ capture: inout SentenceCapture?) {
        writeVoiceOutput("__CANCEL__")
        NSLog("[STTEngine] Cancelled (2x Ctrl)")
        // A Caps Lock left on starts nothing until pressed again.
        if capture?.isFinishing == false { gesture.reset() }
        wasCancelled = true
        endSentenceCapture(&capture)
    }

    /// Camera off, and the service drops what it had not read.
    private func endSentenceCapture(_ capture: inout SentenceCapture?) {
        guard let ended = capture else { return }
        capture = nil
        ended.source.stop()
        ended.source.onFrame = nil
        if isCaptureAllowed { lipReader?.end() } else { lipReader?.stop() }
        resetRecordingBuffer()
        isRecording = false
        partialTranscription = ""
    }

    // MARK: - The microphone and the lips at once (RR-663)

    private func startBothCapture(_ capture: inout BothCapture?) {
        let listens = isCaptureReady()
        let manager = asrManager
        let transcribe = dependencies.transcribeWords
        let new = BothCapture(
            source: dependencies.makeSentenceFrameSource(), reader: lipReader!, audio: audioBuffer,
            hasMicrophone: listens && manager != nil, minimumLevel: vadThreshold, epoch: currentCaptureEpoch(),
            transcribe: { audio in
                guard let manager else { return [] }
                return try await transcribe(manager, audio)
            }
        )
        var lipsFailure: String?
        do {
            try new.startLips()
            NSLog("[STTEngine] True Whisper camera on")
        } catch {
            dependencies.log("[STTEngine] True Whisper capture failed to start: \(error)")
            lipsFailure = (error as? LipReadingClient.Failure)?.message ?? "camera unavailable"
        }
        guard new.hasLips || new.hasMicrophone else {
            gesture.reset()
            resetRecordingBuffer()
            isRecording = false
            partialTranscription = ""
            writeVoiceOutput("__CONTINUITY__:capture_failed")
            reportTrueWhisperStatus("No microphone, and True Whisper: \(lipsFailure ?? "camera unavailable")")
            return
        }
        capture = new
        if new.hasMicrophone {
            audioBuffer.setMaxSamples(nil)
            audioBuffer.accepting = true
            audioBuffer.clear()
            new.settlesAt = CACurrentMediaTime() + Double(mediaSettleMs) / 1000
        }
        isRecording = true
        recordingStartedSerial += 1
        partialTranscription = "Preparing\u{2026}"
        writeVoiceOutput("__STATUS__:preparing...")
        if let lipsFailure { reportTrueWhisperStatus("True Whisper: \(lipsFailure). Using the microphone") }
        if !new.hasMicrophone { reportTrueWhisperStatus("Microphone unavailable. Reading your lips") }
    }

    /// Shows the phrases so far, each from the source that is ahead.
    private func updateBothCapture(_ stored: inout BothCapture?, _ capture: BothCapture, listens: Bool) async throws {
        checkLips(of: capture)
        guard capture.hasLips || capture.hasMicrophone else {
            // A Caps Lock left on starts nothing until pressed again.
            gesture.reset()
            endBothCapture(&stored)
            return
        }
        if let settlesAt = capture.settlesAt {
            guard CACurrentMediaTime() >= settlesAt else { return }
            audioBuffer.clear()
            capture.settlesAt = nil
            partialTranscription = ""
            writeVoiceOutput("__STATUS__:recording...")
        }
        if listens {
            do {
                try await capture.listen()
            } catch {
                try microphoneFailed(capture, error)
            }
            guard captureEpochIsCurrent(capture.epoch) else { return }
        }
        let text = PhraseArbiter.text(of: capture.phrases)
        guard text != partialTranscription else { return }
        partialTranscription = text
        speechDetectedSerial += 1
        writeVoiceOutput("__STATUS__:(refining) \(text)")
    }

    /// Sends the text once every phrase is decided.
    private func deliverBothCapture(_ stored: inout BothCapture?) async throws {
        guard let capture = stored, captureEpochIsCurrent(capture.epoch) else {
            endBothCapture(&stored)
            return
        }
        checkLips(of: capture)
        // Every phrase is known a moment after the request; most are decided by then.
        for _ in 0..<8 where capture.settled == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard let phrases = capture.settled else {
            partialTranscription = PhraseArbiter.text(of: capture.phrases)
            return
        }
        for (index, phrase) in phrases.enumerated() {
            dependencies.log(
                "[STTEngine] Phrase \(index + 1)/\(phrases.count) source=\(phrase.source.rawValue) "
                    + "reason=\(phrase.reason.rawValue) " + String(format: "seconds=%.1f", phrase.end - phrase.start)
            )
        }
        let text = await capture.text(of: phrases)
        guard captureEpochIsCurrent(capture.epoch) else {
            endBothCapture(&stored)
            return
        }
        if text.isEmpty {
            // Someone else's speech was left out, so silence would puzzle.
            let ignored = phrases.contains { $0.reason == .mouthStill }
            reportTrueWhisperStatus(ignored ? "Not sent: your lips did not move" : "Nothing heard or read")
        } else if tutorialActive {
            tutorialTranscriptSerial += 1
            NSLog("[STTEngine] Tutorial transcript consumed locally")
        } else if writeVoiceOutput(text) {
            deliveredTranscriptSerial += 1
            onTranscriptDelivered?(text, recordingVoiceTargetSessionKey)
        }
        endBothCapture(&stored)
    }

    /// Says once when lip reading failed; the microphone goes on.
    private func checkLips(of capture: BothCapture) {
        guard let failure = capture.lipsFailure else { return }
        dependencies.log("[STTEngine] True Whisper failed during a capture: \(failure)")
        capture.loseLips()
        reportTrueWhisperStatus("True Whisper: \(failure)" + (capture.hasMicrophone ? ". Using the microphone" : ""))
    }

    /// Says once when the microphone failed; lip reading goes on.
    private func loseMicrophone(of capture: BothCapture, reason: String) {
        dependencies.log("[STTEngine] Microphone lost during a capture: \(reason)")
        guard capture.hasMicrophone else { return }
        capture.loseMicrophone()
        audioBuffer.accepting = false
        if capture.settlesAt != nil {
            capture.settlesAt = nil
            partialTranscription = ""
        }
        reportTrueWhisperStatus(capture.hasLips ? "Microphone unavailable. Reading your lips" : "Microphone unavailable")
    }

    private func microphoneFailed(_ capture: BothCapture?, _ error: Error) throws {
        if error is CancellationError { throw error }
        writeVoiceOutput("__CONTINUITY__:transcription_failed")
        if let capture { loseMicrophone(of: capture, reason: "\(error)") }
    }

    /// Double-tap Control, as in a spoken recording.
    private func cancelBothCapture(_ capture: inout BothCapture?) {
        writeVoiceOutput("__CANCEL__")
        NSLog("[STTEngine] Cancelled (2x Ctrl)")
        // A Caps Lock left on starts nothing until pressed again.
        if capture?.isFinishing == false { gesture.reset() }
        wasCancelled = true
        endBothCapture(&capture)
    }

    private func endBothCapture(_ capture: inout BothCapture?) {
        guard let ended = capture else { return }
        capture = nil
        ended.end(stoppingService: !isCaptureAllowed)
        resetRecordingBuffer()
        isRecording = false
        partialTranscription = ""
    }

    static func transcribeWords(_ manager: AsrManager, _ audio: [Float]) async throws -> [PhraseArbiter.Word] {
        var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(audio, decoderState: &decoderState)
        let words = buildWordTimings(from: result.tokenTimings ?? [])
        guard !words.isEmpty else {
            // Without times the text is one stretch of speech.
            guard !result.text.isEmpty else { return [] }
            return [.init(text: result.text, start: 0, end: Double(audio.count) / AudioBuffer.sampleRate)]
        }
        return words.map { .init(text: $0.word, start: $0.startTime, end: $0.endTime) }
    }

    private func reportTrueWhisperStatus(_ message: String) {
        statusMessage = message
        writeVoiceOutput("__STATUS__:\(message)")
    }

    private func finalizeRecordingTranscript(
        into transcript: inout TranscriptAccumulator,
        reportContinuity: Bool = true
    ) async throws -> String? {
        let audio = audioBuffer.get()
        if audio.count >= minSamples,
           let text = try await transcribeMeaningfulText(audio, reportContinuity: reportContinuity) {
            transcript.refine(text)
        }
        return transcript.hasTranscript ? transcript.transcript : nil
    }

    /// Ends a dictation: the final text is published for the app to type,
    /// and nothing is written to the voice FIFO. An empty or interrupted
    /// dictation publishes nothing.
    private func finishFieldDictation(_ transcript: inout TranscriptAccumulator) async throws {
        let captureEpoch = currentCaptureEpoch()
        _ = await fieldDictationSpeechModel()
        let finalText: String?
        do {
            finalText = try await finalizeRecordingTranscript(into: &transcript, reportContinuity: false)
        } catch {
            endFieldDictationCapture()
            throw error
        }
        if captureEpochIsCurrent(captureEpoch), let finalText {
            fieldDictatedText = finalText
            NSLog("[STTEngine] Dictation finished")
        } else {
            NSLog("[STTEngine] Dictation ended with nothing to type")
        }
        transcript.reset()
        resetRecordingBuffer()
        isRecording = false
        partialTranscription = ""
        endFieldDictationCapture()
    }

    /// `reportContinuity` false keeps the pass off the voice pipe (dictation).
    private func transcribeMeaningfulText(_ audio: [Float], reportContinuity: Bool = true) async throws -> String? {
        guard let manager = asrManager else { return nil }
        let rms = sqrt(audio.map { $0 * $0 }.reduce(0, +) / Float(audio.count))
        if rms >= vadThreshold, reportContinuity {
            writeVoiceOutput("__CONTINUITY__:transcription_started")
        }
        do {
            return TranscriptFilter.meaningfulText(try await dependencies.transcribe(manager, audio))
        } catch {
            if reportContinuity { writeVoiceOutput("__CONTINUITY__:transcription_failed") }
            throw error
        }
    }

    @discardableResult
    private func writeVoiceOutput(_ text: String) -> Bool {
        Self.writeVoiceOutput(
            text, tutorialActive: tutorialActive,
            referenceAudioSuspended: referenceAudioSuspended,
            writer: dependencies.writeVoiceOutput
        )
    }

    @discardableResult
    static func writeVoiceOutput(
        _ text: String,
        tutorialActive: Bool,
        referenceAudioSuspended: Bool = false,
        writer: (String) -> Bool = { FIFOWriter.write($0) }
    ) -> Bool {
        guard !tutorialActive, !referenceAudioSuspended else { return false }
        return writer(text)
    }

    static func playControl(detectedAt: Date) -> String {
        String(format: "__PLAY__:%.6f", detectedAt.timeIntervalSince1970)
    }

    func recordPlaybackAcknowledgement(detectedAt: Date, acknowledgedAt: Date) {
        writeVoiceOutput(Self.playAcknowledgementControl(
            detectedAt: detectedAt,
            acknowledgedAt: acknowledgedAt
        ))
    }

    static func playAcknowledgementControl(
        detectedAt: Date,
        acknowledgedAt: Date
    ) -> String {
        String(
            format: "__PLAY_ACK__:%.6f:%.6f",
            detectedAt.timeIntervalSince1970,
            acknowledgedAt.timeIntervalSince1970
        )
    }
}
