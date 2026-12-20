@preconcurrency import AVFoundation
import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import Speech

/// On-device transcription with `SpeechAnalyzer` and `SpeechTranscriber`
/// (RR-421), fed from an `AVAudioEngine` input tap. One analyzer serves one
/// utterance: the caller decides where an utterance ends (push-to-talk
/// release or the second tap), calls `finishUtterance()` for the
/// final text, and starts the next one.
///
/// RR-558: the one engine seam. `startUtterance` picks Phonon 2
/// (`PhononUtterance`) when it is chosen and ready, else Apple's analyzer,
/// and that engine serves the whole utterance. Capture, the RR-557 hold, the
/// transcript and voice-level callbacks and the final text are the same for both.
@MainActor
final class SpeechRecognizer {
    enum Readiness: Equatable {
        case unknown
        case unsupported
        case microphoneDenied
        case downloading(Double)
        case ready
        case failed(String)
    }

    /// Apple's recognizer, and the microphone permission.
    private(set) var appleReadiness = Readiness.unknown
    private(set) var isCapturing = false
    private var isPreparing = false
    private(set) var locale = Locale.current
    /// The microphone's loudness, per buffer (`VoiceLevelAnalysis`).
    var onVoiceLevel: ((VoiceLevel) -> Void)?
    /// The transcript so far: finalized text followed by the volatile tail.
    var onTranscript: ((String) -> Void)?
    /// RR-646: true when the open microphone has delivered only digital
    /// silence for `SilentInputDetector.defaultSeconds`; false at its first
    /// real sound, at the sound that ends a silence, and when the input route
    /// changes while capturing.
    var onSilentInput: ((Bool) -> Void)?
    /// RR-646: the input route changed while capturing and the microphone
    /// could not be started again on the new one.
    var onCaptureLost: (() -> Void)?

    private let input: SpeechAudioInput
    private let tap = TapState()
    private let silence = SilenceWatch()
    private var analyzer: SpeechAnalyzer?
    /// The analyzer for the next utterance, its model already loaded, so a
    /// press starts transcribing at once instead of loading it first.
    private var prepared: (analyzer: SpeechAnalyzer, transcriber: SpeechTranscriber)?
    private var warming: Task<Void, Never>?
    /// The analyzer's audio format, looked up once.
    private var analyzerFormat: AVAudioFormat?
    private var resultsTask: Task<Void, Never>?
    private var finalText = ""
    private var volatileText = ""
    /// RR-558: Phonon 2, when the app has one; nil uses Apple's only.
    private let phonon: PhononModel?
    private let preference: () -> SpeechEngine
    /// The open Phonon utterance, and the token its partials carry.
    private var phononUtterance: PhononUtterance?
    private var phononToken: UUID?

    init(phonon: PhononModel? = nil, preference: @escaping () -> SpeechEngine = { SpeechEnginePreference().engine },
         input: SpeechAudioInput = EngineAudioInput()) {
        self.phonon = phonon
        self.preference = preference
        self.input = input
        input.onConfigurationChange = { [weak self] in self?.inputConfigurationChanged() }
    }

    /// The engine an utterance opened now would use: Phonon only while it is
    /// chosen and loaded. An open utterance keeps the engine it started with.
    var activeEngine: SpeechEngine {
        SpeechEngine.active(preference: preference(), phononReady: phonon?.isLoaded == true)
    }

    /// Whether talking can start: ready with a ready Phonon (loaded, or
    /// unloaded while idle and loaded again by the press) and the microphone
    /// allowed, otherwise Apple's readiness.
    var readiness: Readiness {
        if appleReadiness == .microphoneDenied { return .microphoneDenied }
        if preference() == .phonon, phonon?.status == .ready,
           AVAudioApplication.shared.recordPermission == .granted { return .ready }
        return appleReadiness
    }

    /// RR-559: the user is talking, from the press until the utterance's text
    /// is final. Phonon, when chosen, loads at the press and stays in memory
    /// until then.
    func setTalking(_ talking: Bool) {
        guard let phonon else { return }
        if !talking {
            phonon.speechEnded()
        } else if preference() == .phonon {
            phonon.speechBegan()
        }
    }

    /// Makes sure the microphone is allowed and the on-device model is
    /// installed. Without `prompting` an undecided microphone permission is
    /// left alone, so the system prompt appears on the first press, not at launch.
    func prepare(prompting: Bool) async {
        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            appleReadiness = .microphoneDenied
            return
        case .undetermined:
            guard prompting else { return }
            guard await AVAudioApplication.requestRecordPermission() else {
                appleReadiness = .microphoneDenied
                return
            }
        default:
            break
        }
        guard appleReadiness != .ready, !isPreparing else { return }
        isPreparing = true
        defer { isPreparing = false }
        locale = Self.pickLocale(from: await SpeechTranscriber.supportedLocales)
        let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        switch await AssetInventory.status(forModules: [probe]) {
        case .unsupported:
            appleReadiness = .unsupported
        case .installed:
            appleReadiness = .ready
            warmUp()
        case .supported, .downloading:
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                    appleReadiness = .downloading(0)
                    let observation = request.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
                        let fraction = progress.fractionCompleted
                        Task { @MainActor in self?.appleReadiness = .downloading(fraction) }
                    }
                    defer { observation.invalidate() }
                    try await request.downloadAndInstall()
                }
                appleReadiness = .ready
                warmUp()
            } catch {
                appleReadiness = .failed("model")
            }
        @unknown default:
            appleReadiness = .failed("model")
        }
    }

    /// RR-557: starts the microphone and holds what it hears for the next
    /// utterance, before the model is checked or loaded, so the first words
    /// of a cold-launch press are kept. `startUtterance` hands them over.
    func beginCapture() async throws {
        tap.arm()
        try await startEngineIfNeeded()
    }

    /// Starts the microphone if needed and a fresh analyzer for one utterance.
    /// Audio heard since `beginCapture`, or since this call, is held while
    /// the analyzer gets ready and transcribed first.
    func startUtterance() async throws {
        try await beginCapture()
        // RR-559: Phonon unloaded while idle has been loading again since the
        // press, and the tap holds what is said meanwhile. A slow load does
        // not keep the utterance waiting: Apple's serves it, if it can.
        if preference() == .phonon, let phonon {
            await phonon.loaded(within: appleReadiness == .ready ? PhononModel.reloadWait : nil)
        }
        if activeEngine == .phonon, let transcribe = phonon?.transcribe {
            try startPhononUtterance(transcribe)
            return
        }
        // A warm-up still loading the model finishes first; it is the same work.
        await warming?.value
        let next: (analyzer: SpeechAnalyzer, transcriber: SpeechTranscriber)
        if let prepared {
            next = prepared
            self.prepared = nil
        } else {
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            next = (SpeechAnalyzer(modules: [transcriber]), transcriber)
        }
        let (analyzer, transcriber) = next
        guard let format = await format(for: transcriber),
              let converter = AVAudioConverter(from: input.format, to: format) else {
            throw RecognizerError.noAudioFormat
        }
        finalText = ""
        volatileText = ""
        // The held audio goes into the stream first, then the live audio, so
        // nothing said while the analyzer starts is lost.
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        tap.begin(converter: converter, format: format,
                  deliver: { continuation.yield(AnalyzerInput(buffer: $0)) },
                  finish: { continuation.finish() })
        self.analyzer = analyzer
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let isFinal = result.isFinal
                    await MainActor.run { self?.handle(text: text, isFinal: isFinal) }
                }
            } catch {
                // The analyzer finished or was cancelled.
            }
        }
        try await analyzer.start(inputSequence: stream)
    }

    /// Ends the current utterance, flushes the analyzer and returns its text.
    func finishUtterance() async -> String {
        tap.end()
        if let utterance = phononUtterance {
            phononUtterance = nil
            phononToken = nil
            return await utterance.finish()
        }
        guard let analyzer else { return "" }
        self.analyzer = nil
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await awaitResults(timeout: 2)
        warmUp()
        return Self.join(finalText, volatileText)
    }

    /// Drops the current utterance without a result.
    func cancelUtterance() async {
        tap.end()
        if let utterance = phononUtterance {
            phononUtterance = nil
            phononToken = nil
            utterance.cancel()
            return
        }
        guard let analyzer else { return }
        self.analyzer = nil
        await analyzer.cancelAndFinishNow()
        resultsTask?.cancel()
        resultsTask = nil
        finalText = ""
        volatileText = ""
        warmUp()
    }

    /// Keep the microphone open but stop feeding the analyzer, for example
    /// while the phone itself is speaking.
    func pauseFeeding() {
        tap.setFeeding(false)
    }

    /// Feeds the analyzer again after `pauseFeeding`, if an utterance is open.
    func resumeFeeding() {
        guard analyzer != nil || phononUtterance != nil else { return }
        tap.setFeeding(true)
    }

    func stopCapture() {
        tap.end()
        guard isCapturing else { return }
        input.removeTap()
        input.stop()
        silence.reset()
        isCapturing = false
    }

    /// RR-646: the engine stops itself when the input route or its format
    /// changes (AirPods taking the microphone, a lower sample rate). While
    /// capturing, the tap goes back on in the new format and the engine
    /// starts again; the open utterance's converter follows the new format
    /// (`TapState`). Without this the engine stayed stopped while the app
    /// still thought it was capturing.
    func inputConfigurationChanged() {
        guard isCapturing else { return }
        // Another input: any silence notice was about the old one.
        silence.reset()
        onSilentInput?(false)
        input.removeTap()
        let format = input.format
        LifecycleLog.note("microphone route changed: \(Int(format.sampleRate)) Hz \(format.channelCount) ch")
        guard format.sampleRate > 0, format.channelCount > 0 else {
            captureLost()
            return
        }
        installTap(format: format)
        do {
            // Rare, so started here rather than off the main thread as at a press.
            try input.start()
        } catch {
            LifecycleLog.note("microphone restart failed: \(AudioSessionController.describe(error))")
            input.removeTap()
            captureLost()
        }
    }

    private func captureLost() {
        tap.end()
        input.stop()
        input.reset()
        isCapturing = false
        onCaptureLost?()
    }

    // MARK: - Internals

    /// RR-558: the microphone converted to 16 kHz mono for Phonon, with
    /// partials from snapshots. The RR-557 hold flushes into it as into Apple's.
    private func startPhononUtterance(_ transcribe: @escaping PhononModel.Transcribe) throws {
        guard let converter = AVAudioConverter(from: input.format, to: PhononUtterance.format) else {
            throw RecognizerError.noAudioFormat
        }
        // Apple's warm analyzer is not needed while Phonon serves.
        prepared = nil
        let token = UUID()
        let utterance = PhononUtterance(transcribe: transcribe) { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, phononToken == token else { return }
                onTranscript?(text)
            }
        }
        phononToken = token
        phononUtterance = utterance
        tap.begin(converter: converter, format: PhononUtterance.format,
                  deliver: { utterance.append($0) }, finish: {})
        utterance.start()
    }

    /// Loads the next utterance's analyzer and model ahead of the press.
    private func warmUp() {
        guard appleReadiness == .ready, activeEngine == .apple, prepared == nil, warming == nil else { return }
        warming = Task { [weak self] in
            guard let self else { return }
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            if let format = await format(for: transcriber) {
                try? await analyzer.prepareToAnalyze(in: format)
            }
            prepared = (analyzer, transcriber)
            warming = nil
        }
    }

    private func format(for transcriber: SpeechTranscriber) async -> AVAudioFormat? {
        if let analyzerFormat { return analyzerFormat }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        analyzerFormat = format
        return format
    }

    private func startEngineIfNeeded() async throws {
        guard !isCapturing else { return }
        let input = self.input
        let format = input.format
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecognizerError.noAudioFormat }
        try await Self.startCapture(
            installTap: { installTap(format: format) },
            start: {
                // RR-561: starting waits on the audio hardware for about 160 ms. Off
                // the main thread, so the press's own motion is not held up by it.
                try await Task.detached(priority: .userInitiated) {
                    try RelayPerf.measure("TalkMicStart") {
                        try input.start()
                    }
                }.value
            },
            undo: {
                input.removeTap()
                input.stop()
                input.reset()
            })
        isCapturing = true
    }

    /// The input tap: the level for the wave, the samples for the utterance,
    /// and the RR-646 silence check, which reaches the main actor only when
    /// silence starts or ends.
    private func installTap(format: AVAudioFormat) {
        let tap = self.tap
        let silence = self.silence
        silence.begin(sampleRate: format.sampleRate)
        input.installTap(format: format) { [weak self] buffer, _ in
            let level = VoiceLevelAnalysis.analyse(buffer)
            tap.feed(buffer)
            let silent = silence.observe(buffer)
            Task { @MainActor [weak self] in
                self?.onVoiceLevel?(level)
                if let silent { self?.onSilentInput?(silent) }
            }
        }
    }

    /// Installs the input tap, then starts the engine. RR-616: a start that
    /// fails (iOS refusing the microphone in the background) takes the tap
    /// off again and resets the engine. Left on, the next press's
    /// `installTap` raised an Objective-C exception that ended the app.
    static func startCapture(installTap: () -> Void,
                             start: () async throws -> Void,
                             undo: () -> Void) async throws {
        installTap()
        do {
            try await start()
        } catch {
            undo()
            throw error
        }
    }

    private func handle(text: String, isFinal: Bool) {
        if isFinal {
            finalText = Self.join(finalText, text)
            volatileText = ""
        } else {
            volatileText = text
        }
        onTranscript?(Self.join(finalText, volatileText))
    }

    private func awaitResults(timeout: TimeInterval) async {
        guard let resultsTask else { return }
        self.resultsTask = nil
        let waiter = Task { await resultsTask.value }
        let timer = Task { try? await Task.sleep(for: .seconds(timeout)); waiter.cancel() }
        await waiter.value
        timer.cancel()
    }

    private static func join(_ head: String, _ tail: String) -> String {
        let trimmedTail = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHead = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHead.isEmpty { return trimmedTail }
        if trimmedTail.isEmpty { return trimmedHead }
        return trimmedHead + " " + trimmedTail
    }

    /// The device language when the model supports it, else English, else
    /// whatever the model offers first.
    static func pickLocale(from supported: [Locale]) -> Locale {
        let wanted = Locale.current.identifier(.bcp47).lowercased()
        if let exact = supported.first(where: { $0.identifier(.bcp47).lowercased() == wanted }) { return exact }
        let language = Locale.current.language.languageCode?.identifier.lowercased()
        if let sameLanguage = supported.first(where: { $0.language.languageCode?.identifier.lowercased() == language }) {
            return sameLanguage
        }
        return supported.first(where: { $0.identifier(.bcp47).lowercased() == "en-us" }) ?? supported.first ?? Locale(identifier: "en-US")
    }

    enum RecognizerError: Error {
        case noAudioFormat
    }

    /// Shared with the audio thread: holds tap buffers until the analyzer is
    /// ready (`CaptureHandoff`), then converts them to the engine's format
    /// and delivers them while an utterance is open.
    private final class TapState: @unchecked Sendable {
        /// About 45 s at 2048 frames and 48 kHz.
        static let heldLimit = 1024

        private let lock = NSLock()
        private var handoff = CaptureHandoff<AVAudioPCMBuffer>(limit: heldLimit)
        private var deliver: ((AVAudioPCMBuffer) -> Void)?
        private var finish: (() -> Void)?
        private var converter: AVAudioConverter?
        private var format: AVAudioFormat?

        /// Starts holding buffers for the next utterance.
        func arm() {
            lock.withLock { handoff.arm() }
        }

        /// The engine is ready: the held buffers go first, in order.
        func begin(converter: AVAudioConverter, format: AVAudioFormat,
                   deliver: @escaping (AVAudioPCMBuffer) -> Void, finish: @escaping () -> Void) {
            lock.withLock {
                self.finish?()
                self.deliver = deliver
                self.finish = finish
                self.converter = converter
                self.format = format
                handoff.arm()
                for buffer in handoff.attach() { yield(buffer) }
            }
        }

        func setFeeding(_ on: Bool) {
            lock.withLock { if on { handoff.resume() } else { handoff.pause() } }
        }

        func end() {
            lock.withLock {
                handoff.end()
                finish?()
                finish = nil
                deliver = nil
            }
        }

        func feed(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            defer { lock.unlock() }
            // The engine may reuse a tap buffer, so a held one is a copy.
            let incoming = handoff.mode == .holding ? Self.copy(buffer) : buffer
            guard let incoming, let ready = handoff.receive(incoming) else { return }
            yield(ready)
        }

        /// Converts one buffer and delivers it; called with the lock held.
        /// RR-646: after a route change the buffers arrive in the new input
        /// format, and the converter is rebuilt for it.
        private func yield(_ buffer: AVAudioPCMBuffer) {
            guard let deliver, var converter, let format else { return }
            if converter.inputFormat != buffer.format {
                guard let rebuilt = AVAudioConverter(from: buffer.format, to: format) else { return }
                converter = rebuilt
                self.converter = rebuilt
            }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, converted.frameLength > 0 else { return }
            deliver(converted)
        }

        private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
            copy.frameLength = buffer.frameLength
            let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
            let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (from, to) in zip(source, destination) {
                guard let data = from.mData, let target = to.mData else { continue }
                memcpy(target, data, Int(min(from.mDataByteSize, to.mDataByteSize)))
            }
            return copy
        }
    }
}

/// RR-646: the microphone half of `AVAudioEngine`, so a route change can be
/// tested without audio hardware.
protocol SpeechAudioInput: AnyObject, Sendable {
    /// The input's current hardware format.
    var format: AVAudioFormat { get }
    /// Called on the main actor when the engine's configuration changed; the
    /// engine has stopped itself.
    var onConfigurationChange: (@MainActor () -> Void)? { get set }
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock)
    func removeTap()
    func start() throws
    func stop()
    func reset()
}

final class EngineAudioInput: SpeechAudioInput, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    var onConfigurationChange: (@MainActor () -> Void)?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onConfigurationChange?() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var format: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    /// `installTap` raises an Objective-C exception, which ends the app, when
    /// a tap is already on the bus or its format does not match the hardware.
    /// Both happen while AirPods move between the Mac and the phone: the node
    /// can report the old route's format until the engine resets. So any old
    /// tap comes off first, and the tap takes the node's own format; the
    /// buffers carry their real format, which `TapState` follows. A mismatch
    /// then fails `start()`, which throws instead of crashing.
    func installTap(format: AVAudioFormat, block: @escaping AVAudioNodeTapBlock) {
        let node = engine.inputNode
        node.removeTap(onBus: 0)
        node.installTap(onBus: 0, bufferSize: 2048, format: nil, block: block)
    }

    func removeTap() { engine.inputNode.removeTap(onBus: 0) }

    func start() throws {
        engine.prepare()
        try engine.start()
    }

    func stop() { engine.stop() }
    func reset() { engine.reset() }
}

/// RR-646: the tap's `SilentInputDetector`, shared with the audio thread.
/// The tap runs on AVAudioEngine's own thread, not the real-time IO thread,
/// so a lock is fine here, as in `TapState`.
final class SilenceWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var detector: SilentInputDetector?
    private var heardSound = false

    /// Starts a fresh check for a tap in this sample rate.
    func begin(sampleRate: Double) {
        lock.withLock {
            detector = SilentInputDetector(sampleRate: sampleRate)
            heardSound = false
        }
    }

    func reset() {
        lock.withLock { detector = nil }
    }

    /// Channel 0 of one tap buffer. True when it completes a silence; false
    /// for the tap's first real sound or the sound that ends a silence; nil
    /// otherwise.
    func observe(_ buffer: AVAudioPCMBuffer) -> Bool? {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let samples = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        return lock.withLock {
            guard var detector else { return nil }
            let change = detector.observe(samples)
            self.detector = detector
            if change == .becameSilent { return true }
            let sound = detector.silentSamples < samples.count
            guard sound, !heardSound || change != nil else { return nil }
            heardSound = true
            return false
        }
    }
}
