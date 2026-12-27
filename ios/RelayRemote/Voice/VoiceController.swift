import AVFoundation
import Foundation
import os
import RelayRemoteKit
import RelayRemoteProtocol

/// Speech on the phone (RR-429): spoken requests become `utterance` frames,
/// `speech` frames play here in the Mac's voice (RR-458), never in the phone's
/// own (user, 2026-11-28), while the Mac stays silent, and the
/// stop, replay and cancel buttons send `control` frames. One utterance at a
/// time: `pressToTalkBegan` opens it and `pressToTalkEnded` sends it, whether
/// the Talk control is held or toggled (RR-540; there is no hands-free mode).
/// RR-540: controls name the agent they are for.
@MainActor
@Observable
final class VoiceController {
    enum Activity: Equatable {
        case idle
        case listening
        case hearing
        case transcribing
        case buffering
        case speaking
    }

    /// The Remote mode switch (RR-454): the microphone opens only while it is
    /// on. Off, the Mac listens and speaks; `speech` frames it voiced arrive
    /// with `spoken_by: mac` and the playback queue only shows them.
    var remoteMode = true {
        didSet { if remoteMode != oldValue { remoteModeChanged() } }
    }
    /// Auto-play, or wait for `play()` (RR-458).
    var playbackMode = PlaybackMode.autoPlay {
        didSet { syncQueueMode() }
    }
    /// Auto-play waits once the user leaves the app: nothing plays while
    /// they are away, and when they come back replies wait for Play until
    /// they play one themselves, so none starts before they are ready (user,
    /// 2026-11-28). Queue mode is unaffected.
    private(set) var autoPlayPaused = false {
        didSet { syncQueueMode() }
    }
    /// The newest reply waiting for Play in play-on-demand mode.
    private(set) var waitingReply: String?
    /// RR-540: every reply waiting for Play, oldest first, and the seq playing now.
    private(set) var waitingSeqs: [Int] = []
    private(set) var currentSeq: Int?
    /// A reply is playing or about to (its audio not here yet). Kept here, not
    /// read from the queue, so views that read it update when it changes.
    private(set) var isSpeaking = false
    /// Replay was pressed and its audio has not started, or a reply's audio
    /// has not arrived yet: the dock reads "Preparing message".
    private(set) var isPreparing = false
    /// RR-673: Play or Replay was pressed while a note is recorded; the dock
    /// says "Taking notes" for a moment.
    private(set) var isPlayRefused = false
    /// RR-671: this phone is recording a note, which has the microphone, a
    /// pause included.
    @ObservationIgnored var isRecordingNote = false
    /// Talk was pressed meanwhile; the dock says "Taking notes" for a moment.
    private(set) var isTalkRefused = false
    private(set) var activity = Activity.idle
    private(set) var transcript = ""
    private(set) var isListening = false {
        didSet {
            syncHold()
            if isListening != oldValue { onListeningChange?(isListening) }
        }
    }
    private(set) var lastProblem: String?
    /// RR-646: the microphone delivers only digital silence. Shown in the
    /// Agents chat until real input arrives or the input changes, once per input.
    private(set) var microphoneNotice: SilentMicrophoneNotice?
    var readiness: SpeechRecognizer.Readiness { recognizer.readiness }
    /// True while the audio session is active, that is while recording or playing.
    var isAudioActive: Bool { audio.isActive }
    /// RR-616: the audio session's hold and state, for the lifecycle log.
    var audioState: String { audio.stateDescription }
    /// Fires when recording and playback have both ended.
    @ObservationIgnored var onAudioIdle: (() -> Void)?
    /// RR-540: takes a finished transcript and the agent its press named
    /// (nil: the focused agent), so the app can file it in the agent's chat
    /// and send it to that agent. Without it the transcript goes to the
    /// focused agent.
    @ObservationIgnored var onSpokenRequest: ((String, String?) -> Void)?
    /// RR-557: fires when `isListening` changes, for the Talk control.
    @ObservationIgnored var onListeningChange: ((Bool) -> Void)?

    @ObservationIgnored private let session: RemoteSession
    @ObservationIgnored private let audio: AudioSessionController
    @ObservationIgnored private let player = AudioQueueSpeechPlayer()
    @ObservationIgnored private let recognizer: SpeechRecognizer
    /// What the microphone hears, for the sound wave and the listening dots.
    @ObservationIgnored let micLevel = MicLevelMeter()
    @ObservationIgnored private let queue: SpeechPlaybackQueue
    @ObservationIgnored private var utteranceOpen = false {
        didSet { syncHold() }
    }
    /// Pressed again while the last utterance was still finishing: open a new
    /// one as soon as it has, without stopping the microphone in between.
    @ObservationIgnored private var openAfterClose = false
    /// The user let go (true) or cancelled (false) while the utterance was
    /// still opening; it closes that way once open.
    @ObservationIgnored private var closeWhenOpen: Bool?
    @ObservationIgnored private var busy = false
    /// The agent the latest press named, and the one the open utterance is for.
    @ObservationIgnored private var requestedAgent: String?
    @ObservationIgnored private var utteranceAgent: String?
    /// Replay was pressed in Remote mode and its reply has not started playing.
    @ObservationIgnored private var replayPending = false {
        didSet { queueChanged() }
    }
    @ObservationIgnored private var replayTimeout: Task<Void, Never>?
    @ObservationIgnored private var refusalNotice: Task<Void, Never>?
    @ObservationIgnored private var talkRefusalNotice: Task<Void, Never>?
    /// RR-568: an interruption (a call, Siri) began while Background playback
    /// held the session. Replies that arrive meanwhile wait, and play once it ends.
    @ObservationIgnored private var interruptionHold = false {
        didSet { syncHold() }
    }
    /// RR-561: from the press until the microphone and recogniser are
    /// running, and from letting go until the text is handed on.
    @ObservationIgnored private var talkStart: OSSignpostIntervalState?
    @ObservationIgnored private var talkSend: OSSignpostIntervalState?

    /// `phonon` is RR-558's Phonon 2; without it only Apple's recognizer is
    /// used. `audio` is shared with the note recorder (RR-671).
    init(session: RemoteSession, phonon: PhononModel? = nil, audio: AudioSessionController? = nil) {
        self.session = session
        self.audio = audio ?? AudioSessionController()
        recognizer = SpeechRecognizer(phonon: phonon)
        // No synthesizer: the phone never speaks in its own voice. The Mac
        // has taken up to 9 s to voice a reply, so its audio gets 30 s.
        queue = SpeechPlaybackQueue(synthesizer: nil, player: player, audioWait: 30, log: .system) { [weak session] ack in
            session?.send(ack: ack)
        }
        queue.onPlaybackStateChange = { [weak self] speaking in self?.playbackChanged(speaking) }
        queue.onChange = { [weak self] in self?.queueChanged() }
        session.resumeCeiling = { [weak self] in self?.queue.resumeCeiling }
        recognizer.onTranscript = { [weak self] text in self?.transcript = text }
        recognizer.onVoiceLevel = { [weak self] level in self?.micLevel.update(level) }
        recognizer.onSilentInput = { [weak self] silent in self?.silentInputChanged(silent) }
        recognizer.onCaptureLost = { [weak self] in self?.captureLost() }
        self.audio.onInterruption = { [weak self] interruption in self?.interrupted(interruption) }
        self.audio.onRouteLost = { [weak self] in self?.routeLost() }
        Task { await recognizer.prepare(prompting: false) }
    }

    /// RR-542: the tutorial waits for speech recognition to be ready, asking
    /// for the microphone if it is undecided. False when it cannot be used.
    func prepareSpeech() async -> Bool {
        await recognizer.prepare(prompting: true)
        while !Task.isCancelled {
            switch readiness {
            case .ready: return true
            case .unsupported, .microphoneDenied, .failed: return false
            case .unknown, .downloading: try? await Task.sleep(for: .milliseconds(300))
            }
        }
        return false
    }

    // MARK: - Talk

    /// Opens an utterance for `agent` (nil: the focused agent). The control
    /// and the glow respond at once: `isListening` turns on before the
    /// microphone and the analyzer have started, and a press while the last
    /// utterance is still being transcribed is kept rather than ignored.
    func pressToTalkBegan(agent: String? = nil) {
        guard remoteMode, !isListening, admitTalk() else { return }
        talkStart = RelayPerf.begin("TalkStart")
        isListening = true
        closeWhenOpen = nil
        requestedAgent = agent
        bargeIn(agent: agent)
        if utteranceOpen || busy {
            openAfterClose = true
            return
        }
        Task { await openUtterance() }
    }

    // MARK: - Push to Talk (RR-616)

    /// A ring press away from the app: like `pressToTalkBegan`, but the
    /// microphone waits for Push to Talk. iOS refuses to start it in the
    /// background otherwise ('what' from the engine, on device); the system
    /// activates the session for a transmission and `systemAudioActivated`
    /// opens the utterance.
    func beginSystemTalk(agent: String? = nil) {
        guard remoteMode, !isListening, admitTalk() else { return }
        talkStart = RelayPerf.begin("TalkStart")
        isListening = true
        closeWhenOpen = nil
        requestedAgent = agent
        bargeIn(agent: agent)
        audio.prepareForSystemVoice()
        if utteranceOpen || busy { openAfterClose = true }
    }

    /// The system activated the session for the transmission.
    func systemAudioActivated() {
        audio.systemVoiceActivated()
        guard isListening, !utteranceOpen, !busy else { return }
        Task { await openUtterance() }
    }

    /// The system deactivated the session. A transmission the system ended
    /// (a call, the Stop button in its interface) sends what was said.
    func systemAudioDeactivated() {
        audio.endSystemVoice()
        if isListening { finishTalking(send: true) }
        if !utteranceOpen, !busy { notifyIfIdle() }
    }

    /// Push to Talk refused to transmit: the press ends as a failed start.
    func systemTalkRefused() {
        audio.endSystemVoice()
        guard isListening, !utteranceOpen, !busy else { return }
        lastProblem = "Recording could not start."
        isListening = false
        if let talkStart { RelayPerf.end("TalkStart", talkStart) }
        talkStart = nil
        notifyIfIdle()
    }

    /// The speech speed the Mac reports, applied to the Mac's voice on the phone.
    func setSpeechSpeed(_ speed: Double) {
        player.rate = Float(speed)
    }

    /// Finishes the utterance and sends its transcript.
    func pressToTalkEnded() {
        finishTalking(send: true)
    }

    /// RR-540: drops the utterance without sending it.
    func cancelTalking() {
        finishTalking(send: false)
    }

    /// RR-671: whether the microphone is free to talk; a refusal is shown for a moment.
    func admitTalk() -> Bool {
        guard isRecordingNote else { return true }
        isTalkRefused = true
        talkRefusalNotice?.cancel()
        talkRefusalNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.isTalkRefused = false
        }
        return false
    }

    /// RR-671: a note is about to be recorded: sends what is being said, and
    /// returns once the microphone is free.
    func giveUpMicrophone() async {
        finishTalking(send: true)
        while utteranceOpen || busy { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func finishTalking(send: Bool) {
        guard isListening else { return }
        if send { talkSend = RelayPerf.begin("TalkSend") }
        isListening = false
        if utteranceOpen, !busy {
            Task { await closeUtterance(send: send) }
        } else {
            // A quick tap: close once the utterance has opened.
            closeWhenOpen = send
        }
    }

    // MARK: - Controls

    /// Starting to talk is the interrupt: silence the phone, tell the Mac to
    /// stop, and only then open the utterance. The local stop happens even
    /// when the channel is down. Replay is unaffected (the Mac keeps the reply).
    private func bargeIn(agent: String?) {
        replayPending = false
        queue.stopAll()
        session.send(control: .stop, agent: agent)
    }

    /// Silences the phone at once and asks the Mac to stop each of `agents`
    /// (empty: the focused agent).
    func stop(agents: [String] = []) {
        replayPending = false
        queue.stopAll()
        if agents.isEmpty {
            session.send(control: .stop)
        } else {
            for agent in agents { session.send(control: .stop, agent: agent) }
        }
    }

    /// The Play control. False when a note is being recorded.
    @discardableResult
    func play() -> Bool {
        guard admitPlay() else { return false }
        queue.play()
        autoPlayPaused = false
        return true
    }

    /// RR-540: plays one agent's waiting reply, skipping its older ones.
    func play(seq: Int, skipping: Set<Int>) {
        guard admitPlay() else { return }
        queue.play(seq: seq, skipping: skipping)
        autoPlayPaused = false
    }

    /// The user left the app: auto-play waits (`autoPlayPaused`). A reply
    /// already playing finishes.
    func pauseAutoPlay() {
        autoPlayPaused = true
    }

    // MARK: - Recordings (RR-673)

    /// A note started or stopped being recorded, here or on the Mac.
    func syncQuiet() {
        queue.isQuiet = session.isTakingNotes
        if !queue.isQuiet { isPlayRefused = false }
        if !isRecordingNote { isTalkRefused = false }
    }

    /// Whether Play and Replay may speak; a refusal is shown for a moment.
    func admitPlay() -> Bool {
        guard queue.isQuiet else { return true }
        showPlayRefused()
        return false
    }

    private func showPlayRefused() {
        isPlayRefused = true
        refusalNotice?.cancel()
        refusalNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.isPlayRefused = false
        }
    }

    /// The replayed reply plays at once in either playback mode. False when a
    /// note is being recorded.
    @discardableResult
    func replay(agent: String? = nil) -> Bool {
        guard admitPlay() else { return false }
        queue.playNextReply()
        autoPlayPaused = false
        session.send(control: .replay, agent: agent)
        // With Remote mode off the Mac plays the replay itself.
        guard remoteMode else { return true }
        replayPending = true
        // The Mac sends the replay at once; nothing within 10 s means it had none.
        replayTimeout?.cancel()
        replayTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.replayPending = false
        }
        return true
    }

    func cancel() {
        replayPending = false
        queue.stopAll()
        session.send(control: .cancel)
    }

    /// RR-540: every inbound frame from the session, for the playback queue.
    func receive(_ frame: Frame) {
        if case .settingsState(let settings) = frame, let percent = settings.speechSpeedPercent {
            setSpeechSpeed(Double(percent) / 100)
        }
        if case .sessionState = frame { syncQuiet() }
        if case .error(let error) = frame, error.code == "taking_notes" {
            // The Mac refused: another phone is recording.
            replayPending = false
            showPlayRefused()
        }
        queue.receive(frame)
    }

    /// RR-545: holds the audio session in the background for `reason`, or
    /// releases it. Returns whether the session is held. Releasing with nothing
    /// recording or playing reports the audio idle.
    @discardableResult
    func setKeepAlive(_ on: Bool, for reason: KeepAliveReason) -> Bool {
        let held = (try? audio.setKeepAlive(on, for: reason)) != nil && audio.isKeepingAlive
        if !on { notifyIfIdle() }
        return held
    }

    /// Called when the Mac is forgotten: release the microphone and speaker.
    func shutdown() {
        isListening = false
        player.stop()
        Task { await closeUtterance(send: false) }
    }

    // MARK: - Internals

    private func remoteModeChanged() {
        guard !remoteMode else { return }
        // The Mac owns the turn now: release the microphone and fall silent
        // without asking the Mac to stop its own speech.
        queue.stopAll()
        if isListening {
            isListening = false
            Task { await closeUtterance(send: false) }
        }
        transcript = ""
    }

    private func openUtterance() async {
        guard remoteMode, !utteranceOpen, !busy else { return }
        busy = true
        defer {
            busy = false
            if let talkStart { RelayPerf.end("TalkStart", talkStart) }
            talkStart = nil
            if let send = closeWhenOpen {
                closeWhenOpen = nil
                Task { await closeUtterance(send: send) }
            }
        }
        // RR-557: with the microphone allowed, recording starts before the
        // speech model is checked, and what it hears is held until the
        // analyzer is ready, so words said during a cold launch are kept.
        var recording = false
        if readiness != .ready, AVAudioApplication.shared.recordPermission == .granted {
            do {
                try await audio.startRecording()
                recording = true
                try await recognizer.beginCapture()
            } catch {
                // Tried again below once the model is ready.
            }
        }
        if readiness != .ready {
            await recognizer.prepare(prompting: true)
        }
        guard readiness == .ready else {
            lastProblem = readinessProblem
            isListening = false
            if recording {
                recognizer.stopCapture()
                try? audio.setRecording(false)
            }
            return
        }
        do {
            if !recording { try await audio.startRecording() }
            try await recognizer.startUtterance()
            clearMicrophoneNoticeIfInputChanged(SilentMicrophoneNotice.currentInput()?.uid)
            utteranceOpen = true
            utteranceAgent = requestedAgent
            transcript = ""
            lastProblem = nil
            if queue.isSpeaking {
                // Playback began while the utterance was opening.
                recognizer.pauseFeeding()
            } else {
                activity = .listening
            }
        } catch {
            LifecycleLog.note("talk start failed: \(AudioSessionController.describe(error)) "
                              + "app \(LifecycleLog.appState)")
            lastProblem = "Recording could not start."
            isListening = false
            recognizer.stopCapture()
            try? audio.setRecording(false)
        }
    }

    private func closeUtterance(send: Bool) async {
        guard utteranceOpen, !busy else { return }
        busy = true
        let agent = utteranceAgent
        let text: String
        if send {
            activity = .transcribing
            text = await recognizer.finishUtterance()
        } else {
            await recognizer.cancelUtterance()
            text = ""
        }
        utteranceOpen = false
        busy = false
        if !text.isEmpty {
            if let onSpokenRequest {
                onSpokenRequest(text, agent)
            } else {
                session.send(text: text)
            }
        }
        if let talkSend { RelayPerf.end("TalkSend", talkSend) }
        talkSend = nil
        // The text box shows the transcript only while the user talks.
        transcript = ""
        let reopen = openAfterClose && isListening
        openAfterClose = false
        if reopen {
            // Pressed again while this one finished: keep the microphone open.
            Task { await openUtterance() }
            return
        }
        recognizer.stopCapture()
        refreshActivity()
        await audio.stopRecording()
        // Pressed again meanwhile: the microphone is coming back up.
        if !busy { notifyIfIdle() }
    }

    private func playbackChanged(_ speaking: Bool) {
        try? audio.setPlaying(speaking)
        if speaking {
            activity = .speaking
            if utteranceOpen {
                // Do not transcribe the phone's own voice.
                recognizer.pauseFeeding()
            }
        } else {
            refreshActivity()
            if utteranceOpen {
                // Audio heard during playback was dropped; resume from here.
                recognizer.resumeFeeding()
            } else {
                notifyIfIdle()
            }
        }
    }

    /// RR-568: the app was opened. An interruption whose end never arrived
    /// (the app was suspended meanwhile) ends now, so replies do not stay held.
    func appBecameActive() {
        guard interruptionHold else { return }
        interrupted(.ended(shouldResume: true))
    }

    private var isPlayingInBackground: Bool { audio.isKeepingAlive(for: .backgroundPlayback) }

    private func interrupted(_ interruption: AudioSessionController.Interruption) {
        switch interruption {
        case .began:
            if isPlayingInBackground { interruptionHold = true }
            if queue.isSpeaking {
                player.pause()
            }
            if utteranceOpen {
                isListening = false
                Task { await closeUtterance(send: false) }
            }
        case .ended(let shouldResume):
            audio.reactivate()
            // Away from the app, replies the system did not ask to resume
            // wait for Play rather than being dropped.
            if !shouldResume, isPlayingInBackground { pauseAutoPlay() }
            if player.isPaused {
                if shouldResume { player.resume() } else { player.stop() }
            }
            interruptionHold = false
        }
    }

    // MARK: - Silent microphone (RR-646)

    func silentInputChanged(_ silent: Bool, input: SilentMicrophoneNotice.Input? = SilentMicrophoneNotice.currentInput()) {
        if silent {
            guard microphoneNotice == nil else { return }
            microphoneNotice = SilentMicrophoneNotice(inputName: input?.name, inputUID: input?.uid)
            LifecycleLog.note("silent microphone: input \(input?.type ?? "none") "
                              + "rate \(Int(AVAudioSession.sharedInstance().sampleRate)) Hz "
                              + "silent \(SilentInputDetector.defaultSeconds) s")
        } else if microphoneNotice != nil {
            microphoneNotice = nil
            LifecycleLog.note("silent microphone recovered: input \(input?.type ?? "none")")
        }
    }

    /// A notice about another input than the one now in use goes away.
    func clearMicrophoneNoticeIfInputChanged(_ uid: String?) {
        guard let notice = microphoneNotice, notice.inputUID != uid else { return }
        microphoneNotice = nil
        LifecycleLog.note("silent microphone notice cleared: input changed")
    }

    /// The route changed mid-utterance and the microphone could not restart.
    private func captureLost() {
        guard utteranceOpen else { return }
        lastProblem = "The microphone stopped when the audio route changed."
        isListening = false
        Task { await closeUtterance(send: false) }
    }

    private func routeLost() {
        if isPlayingInBackground {
            // RR-568: headphones or a car went away. As iOS players do, stop,
            // and keep the rest waiting for Play rather than playing them
            // through the speaker.
            pauseAutoPlay()
            if queue.isSpeaking { queue.stopAll() }
        }
        guard utteranceOpen else { return }
        isListening = false
        Task { await closeUtterance(send: false) }
    }

    private func syncQueueMode() {
        queue.mode = autoPlayPaused ? .onDemand : playbackMode
    }

    private func queueChanged() {
        waitingReply = queue.waitingReply
        waitingSeqs = queue.waitingSeqs
        currentSeq = queue.currentSeq
        isSpeaking = queue.isSpeaking
        // The replay is under way once its audio plays (or anything else does).
        if replayPending, queue.playbackState == .playing {
            replayPending = false
            replayTimeout?.cancel()
        }
        isPreparing = replayPending || queue.playbackState == .buffering
        if queue.isSpeaking { refreshActivity() }
    }

    private func refreshActivity() {
        if queue.isSpeaking {
            activity = queue.playbackState == .buffering ? .buffering : .speaking
        } else if utteranceOpen {
            activity = .listening
        } else {
            activity = .idle
        }
    }

    /// Replies wait while the user is talking or their words are still being
    /// transcribed, then play in turn.
    private func syncHold() {
        let talking = isListening || utteranceOpen
        queue.isHeld = talking || interruptionHold
        recognizer.setTalking(talking)
    }

    private func notifyIfIdle() {
        if !audio.isActive { onAudioIdle?() }
    }

    private var readinessProblem: String {
        switch readiness {
        case .unknown, .downloading: return "The speech model is still being prepared."
        case .unsupported: return "On-device speech recognition is not available for this language on this iPhone."
        case .microphoneDenied: return "Allow microphone access in Settings to speak to your Mac."
        case .failed: return "The speech model could not be installed."
        case .ready: return ""
        }
    }
}

/// RR-646: what the Agents chat says about a microphone that delivers only
/// digital silence (Bluetooth headsets in headset mode have done this).
struct SilentMicrophoneNotice: Equatable {
    struct Input: Equatable {
        let name: String
        let uid: String
        let type: String
    }

    let inputName: String?
    let inputUID: String?

    var title: String { "No sound from \(inputName ?? "the microphone")" }
    var message: String { "Choose it again as the audio output in Control Center, or switch microphones." }

    static func currentInput() -> Input? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first.map {
            Input(name: $0.portName, uid: $0.uid, type: $0.portType.rawValue)
        }
    }
}
