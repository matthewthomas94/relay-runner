import AVFoundation
import Foundation
import RelayRemoteKit

/// Why the app holds its audio session in the background with nothing to
/// record or play. Kept here, in one place, so a later reason (the Relay ring)
/// joins the same hold.
enum KeepAliveReason: Hashable {
    /// RR-545: Reply notifications are on and allowed.
    case replyNotifications
    /// RR-568: Background playback is on, so replies are spoken away from the app.
    case backgroundPlayback
    /// RR-616: a Relay Ring is connected. iOS starts the microphone from the
    /// background only for an app whose audio session is already active, so
    /// the hold is what lets a ring press start talking with the phone locked.
    case relayRing
}

/// Owns the shared `AVAudioSession`. The session is active while the app
/// records or plays (docs/specs/relay-remote.md, "Foreground and background"),
/// and otherwise only while a `KeepAliveReason` holds it: with neither, the app
/// suspends like any other.
///
/// The hold (RR-545) is the least intrusive configuration that keeps the app
/// running: the `playback` category mixed with other audio, so it neither
/// interrupts the user's music nor opens the microphone, with an
/// `AVAudioEngine` rendering silence, because an active session that plays
/// nothing is suspended. Recording or playing a reply switches to the voice
/// configuration and back.
///
/// Recording pauses other audio the same way, so it never leaks into what the
/// user says, and ducks it only when iOS refuses to interrupt.
///
/// RR-579: a reply plays under `playback` without mixing or ducking, so it
/// interrupts (pauses) other audio, in the app and with Background playback
/// (RR-568) away from it, as the Mac pauses media while it speaks. The queue
/// reports one playing span for replies that follow each other, so the media
/// stays paused between them. Leaving the reply's configuration deactivates
/// with `notifyOthersOnDeactivation`, which is what lets the paused app resume,
/// before the mixable silent hold comes back without interrupting it again.
@MainActor
final class AudioSessionController {
    enum Interruption: Equatable {
        case began
        case ended(shouldResume: Bool)
    }

    var onInterruption: ((Interruption) -> Void)?
    /// RR-671: the same, for the note recorder, after the voice layer.
    var onNoteInterruption: ((Interruption) -> Void)?
    /// The output route went away (headphones unplugged, a car disconnected).
    var onRouteLost: (() -> Void)?
    private(set) var isActive = false
    private var recording = false
    /// RR-671: the note recorder has the microphone, or gets it back when the
    /// interruption under way ends.
    private var takingNote = false
    private var playing = false
    private var keepAliveReasons: Set<KeepAliveReason> = []
    private var hold: Hold?
    private var observers: [NSObjectProtocol] = []
    private let silence = AVAudioEngine()
    private var silenceSource: AVAudioSourceNode?
    private var release: Release?
    /// RR-616: PushToTalk owns the session for a ring press away from the
    /// app. iOS starts the microphone in the background only for a Push to
    /// Talk transmission, and then the system activates and deactivates the
    /// session: the app must do neither, so switches wait until it ends.
    private(set) var systemVoice: SystemVoice?

    enum SystemVoice: Equatable {
        /// Transmission asked for; the system has not activated the session yet.
        case awaiting
        /// The system activated the session for recording.
        case active
    }

    enum Hold {
        /// Recording, or a reply that started while recording:
        /// `playAndRecord`, pausing other audio so it stays out of what the
        /// user says, or ducking it if iOS refuses.
        case voice
        /// RR-671: recording a note: `playAndRecord` on the phone's own
        /// microphone, pausing other audio.
        case note
        /// Only kept alive: mixable `playback` and silence.
        case silent
        /// RR-579: playing a reply: `playback`, interrupting other audio.
        case spoken
    }

    /// A category, mode and options for the shared session.
    struct Configuration: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    /// What `hold` applies, preferred first: a later one is tried only when
    /// iOS refuses the one before.
    nonisolated static func configurations(for hold: Hold) -> [Configuration] {
        switch hold {
        case .voice:
            // Interrupt other audio, so music never leaks into the recording.
            // If iOS refuses to interrupt from the background, duck it.
            // RR-616: if both are refused (a ring press in the background),
            // record mixed with it rather than not at all, as a reply plays
            // mixed when interrupting and ducking are refused.
            return [Configuration(category: .playAndRecord, mode: .default,
                                  options: [.allowBluetoothHFP, .defaultToSpeaker]),
                    Configuration(category: .playAndRecord, mode: .default,
                                  options: [.duckOthers, .allowBluetoothHFP, .defaultToSpeaker]),
                    Configuration(category: .playAndRecord, mode: .default,
                                  options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker])]
        case .note:
            // No Bluetooth: a headset's microphone hears its wearer, not the meeting.
            return [Configuration(category: .playAndRecord, mode: .default, options: [.defaultToSpeaker])]
        case .silent:
            return [Configuration(category: .playback, mode: .default, options: [.mixWithOthers])]
        case .spoken:
            // Interrupt other audio, like the Mac's pause (RR-579). If iOS
            // refuses to interrupt from the background, duck it (RR-568).
            return [Configuration(category: .playback, mode: .spokenAudio, options: []),
                    Configuration(category: .playback, mode: .spokenAudio, options: [.duckOthers])]
        }
    }

    /// A switch away from recording, under way off the main thread.
    private final class Release: @unchecked Sendable {
        let wanted: Hold?
        let done = DispatchGroup()
        /// Written before `done` is left, read after it.
        var applied = false

        init(_ wanted: Hold?) { self.wanted = wanted }
    }

    /// True while a `KeepAliveReason` holds the session.
    var isKeepingAlive: Bool { !keepAliveReasons.isEmpty }

    /// True while `reason` holds the session.
    func isKeepingAlive(for reason: KeepAliveReason) -> Bool { keepAliveReasons.contains(reason) }

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.handleRouteChange(note) }
        })
        // A route or category change stops the engine; the hold restarts it.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: silence, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSilence() }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func setRecording(_ on: Bool) throws {
        recording = on
        try update()
    }

    /// Starts recording with the session switch off the main thread: moving
    /// to `playAndRecord` and activating can block for a good part of a
    /// second (longer with Bluetooth), and on the main thread that froze the
    /// talk button's press until the microphone was up (user, 2026-11-27).
    func startRecording() async throws {
        recording = true
        do { try await startCapture() } catch {
            recording = false
            restoreAfterRefusal()
            throw error
        }
    }

    /// RR-671: the same for the note recorder.
    func startNote() async throws {
        takingNote = true
        do { try await startCapture() } catch {
            takingNote = false
            restoreAfterRefusal()
            throw error
        }
    }

    private func startCapture() async throws {
        settle()
        // RR-616: the system activated the session for Push to Talk.
        if systemVoice != nil { return }
        let held = hold
        guard let wanted, held != wanted else { return }
        stopSilence()
        do {
            // RR-616: from the background hold this goes through `apply`, which
            // deactivates the mixable hold first: iOS refuses to turn an active
            // mixable session into an interrupting one in the background
            // ('!int'), which is what a ring press with the phone locked met.
            try await Task.detached(priority: .userInitiated) {
                try RelayPerf.measure("TalkAudioSession") {
                    try Self.apply(wanted, from: held, to: AVAudioSession.sharedInstance())
                }
            }.value
        } catch {
            // RR-616: names what iOS refused, for example recording from the
            // background ('!rec', cannot start recording).
            LifecycleLog.note("audio session \(Self.name(wanted)) failed: \(Self.describe(error)) from \(Self.name(held)) "
                              + "app \(LifecycleLog.appState)")
            throw error
        }
        LifecycleLog.note("audio session \(Self.name(held)) to \(Self.name(wanted)) app \(LifecycleLog.appState)")
        hold = wanted
        isActive = true
        updateSilence()
    }

    private func restoreAfterRefusal() {
        if hold == .silent {
            // The switch let the hold go: take it back, so the app keeps
            // running and the next press can try again.
            hold = nil
            isActive = false
            try? update()
        } else {
            updateSilence()
        }
    }

    /// RR-616: the hold, its reasons and the shared session, for the log.
    var stateDescription: String {
        let session = AVAudioSession.sharedInstance()
        let reasons = keepAliveReasons.map { "\($0)" }.sorted().joined(separator: ",")
        let system = systemVoice.map { " push to talk \($0)" } ?? ""
        return "hold \(Self.name(hold))\(system) reasons [\(reasons)] silence \(silence.isRunning) "
            + "category \(session.category.rawValue) other audio \(session.isOtherAudioPlaying)"
    }

    /// An audio session error's code with its four characters, for example
    /// `561145187 '!rec'`, as Apple's documentation names them.
    nonisolated static func describe(_ error: Error) -> String {
        let code = (error as NSError).code
        let value = UInt32(truncatingIfNeeded: code)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        guard bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else { return "\(code)" }
        return "\(code) '\(String(decoding: bytes, as: UTF8.self))'"
    }

    /// Stops recording with the switch back off the main thread, as
    /// `startRecording` does. Leaving the voice configuration blocks for about
    /// 100 ms, and on the main thread that froze the frames after every
    /// release (RR-561). Any other switch asked for meanwhile waits for this
    /// one (`settle`), so they still happen in order.
    func stopRecording() async {
        recording = false
        await stopCapture()
    }

    /// RR-671: the same for the note recorder.
    func stopNote() async {
        takingNote = false
        await stopCapture()
    }

    private func stopCapture() async {
        settle()
        // RR-616: the session goes back to the hold once the system
        // deactivates it (`endSystemVoice`).
        if systemVoice != nil { return }
        let wanted = wanted
        let held = hold
        guard wanted != held else { return }
        if wanted != .silent { stopSilence() }
        let release = Release(wanted)
        self.release = release
        release.done.enter()
        await Task.detached(priority: .userInitiated) {
            release.applied = (try? Self.apply(wanted, from: held, to: AVAudioSession.sharedInstance())) != nil
            release.done.leave()
        }.value
        settle()
    }

    func setPlaying(_ on: Bool) throws {
        playing = on
        try update()
    }

    // MARK: - Push to Talk (RR-616)

    /// Before asking Push to Talk to transmit: the hold lets the session go
    /// and it is set to record, inactive, for the system to activate. Apple's
    /// rule is that the app configures the category and the system activates.
    func prepareForSystemVoice() {
        settle()
        let held = hold
        systemVoice = .awaiting
        stopSilence()
        let session = AVAudioSession.sharedInstance()
        if held != nil {
            try? session.setActive(false, options: held == .silent ? [] : .notifyOthersOnDeactivation)
        }
        hold = nil
        isActive = false
        Self.setVoiceCategory(session)
        LifecycleLog.note("audio session \(Self.name(held)) to push to talk app \(LifecycleLog.appState)")
    }

    /// The system activated the session for a transmission. One the user
    /// started from the system's own Talk button had no `prepareForSystemVoice`,
    /// so the category is set here if it is not already.
    func systemVoiceActivated() {
        settle()
        systemVoice = .active
        stopSilence()
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord { Self.setVoiceCategory(session) }
        hold = .voice
        isActive = true
        LifecycleLog.note("audio session activated by push to talk: \(stateDescription)")
    }

    /// The system deactivated the session, or never activated it (the
    /// transmission was refused): back to the hold, or to nothing.
    func endSystemVoice() {
        guard systemVoice != nil else { return }
        systemVoice = nil
        recording = false
        hold = nil
        isActive = false
        try? update()
    }

    nonisolated private static func setVoiceCategory(_ session: AVAudioSession) {
        let voice = configurations(for: .voice)[0]
        do {
            try session.setCategory(voice.category, mode: voice.mode, options: voice.options)
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        } catch {
            LifecycleLog.note("audio session push to talk category refused: \(describe(error))")
        }
    }

    /// Holds or releases the session for `reason` with nothing to record or play.
    func setKeepAlive(_ on: Bool, for reason: KeepAliveReason) throws {
        if on { keepAliveReasons.insert(reason) } else { keepAliveReasons.remove(reason) }
        do {
            try update()
        } catch {
            if on { keepAliveReasons.remove(reason) }
            throw error
        }
    }

    /// After an interruption ends the system expects the app to reactivate.
    func reactivate() {
        settle()
        guard isActive, systemVoice == nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        updateSilence()
    }

    private var wanted: Hold? {
        Self.hold(recording: recording, takingNote: takingNote, playing: playing, reasons: keepAliveReasons, current: hold)
    }

    /// The configuration the session should be in.
    static func hold(recording: Bool, takingNote: Bool = false, playing: Bool, reasons: Set<KeepAliveReason>,
                     current: Hold?) -> Hold? {
        // Nothing else records or plays while a note is recorded (RR-673).
        if takingNote { return .note }
        if recording { return .voice }
        if playing {
            // A reply that started while recording keeps that configuration,
            // so the session does not switch under it when the user lets go.
            if current == .voice { return .voice }
            return .spoken
        }
        return reasons.isEmpty ? nil : .silent
    }

    private func update() throws {
        settle()
        if systemVoice != nil { return }
        let wanted = wanted
        guard wanted != hold else { return }
        if wanted != .silent { stopSilence() }
        do {
            try Self.apply(wanted, from: hold, to: AVAudioSession.sharedInstance())
        } catch {
            LifecycleLog.note("audio session \(Self.name(wanted)) failed: \((error as NSError).code)")
            updateSilence()
            throw error
        }
        LifecycleLog.note("audio session \(Self.name(hold)) to \(Self.name(wanted))")
        hold = wanted
        isActive = wanted != nil
        updateSilence()
    }

    /// Waits for a release under way and takes its result, so the next switch
    /// starts from where that one ended.
    private func settle() {
        guard let release else { return }
        release.done.wait()
        self.release = nil
        if release.applied {
            hold = release.wanted
            isActive = hold != nil
        }
        updateSilence()
    }

    nonisolated private static func apply(_ hold: Hold?, from held: Hold?, to session: AVAudioSession) throws {
        switch hold {
        case .voice, .note:
            // As for a reply: an active mixable hold cannot become an
            // interrupting session in the background, an inactive one can try.
            if held == .silent { try? session.setActive(false) }
            try applyRecording(hold == .note ? .note : .voice, session)
        case .silent:
            // Ducked or paused audio comes back only when the session that
            // ducked or interrupted it deactivates, not when its options
            // change (RR-568, RR-579).
            if held == .voice || held == .note || held == .spoken {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            try activate(configurations(for: .silent)[0], on: session)
        case .spoken:
            // iOS refuses to turn an active mixable session into a ducking one
            // in the background ('!int', cannot interrupt others), but lets an
            // inactive one activate ducking (RR-578, on device).
            if held == .silent { try? session.setActive(false) }
            var refused: Error?
            for configuration in configurations(for: .spoken) {
                do {
                    try activate(configuration, on: session)
                    if let refused {
                        LifecycleLog.note("audio session spoken \(configuration.options.rawValue) after \((refused as NSError).code)")
                    }
                    return
                } catch {
                    refused = error
                }
            }
            // Keep the hold, so the app is not suspended: the reply plays
            // mixed with other audio instead.
            try? activate(configurations(for: .silent)[0], on: session)
            if let refused { throw refused }
        case nil:
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated private static func activate(_ configuration: Configuration, on session: AVAudioSession) throws {
        try session.setCategory(configuration.category, mode: configuration.mode, options: configuration.options)
        try session.setActive(true)
    }

    /// A recording configuration: record and play, interrupting other audio,
    /// or (for talking) ducking it when iOS refuses to interrupt.
    nonisolated private static func applyRecording(_ hold: Hold, _ session: AVAudioSession) throws {
        var refused: Error?
        for voice in configurations(for: hold) {
            do {
                try session.setCategory(voice.category, mode: voice.mode, options: voice.options)
                // iOS mutes haptics while recording unless asked, which left
                // the tap that sends with no feedback.
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                try session.setActive(true)
                if let refused {
                    LifecycleLog.note("audio session \(name(hold)) \(voice.options.rawValue) after \(describe(refused))")
                }
                return
            } catch {
                LifecycleLog.note("audio session \(name(hold)) \(voice.options.rawValue) refused: \(describe(error))")
                refused = error
            }
        }
        if let refused { throw refused }
    }

    private func updateSilence() {
        guard hold == .silent else {
            stopSilence()
            return
        }
        guard !silence.isRunning else { return }
        if silenceSource == nil {
            let source = Self.makeSilenceSource()
            silence.attach(source)
            silence.connect(source, to: silence.mainMixerNode, format: source.outputFormat(forBus: 0))
            silenceSource = source
        }
        silence.prepare()
        do {
            try silence.start()
        } catch {
            LifecycleLog.note("silent hold failed to start: \((error as NSError).code)")
        }
    }

    nonisolated static func name(_ hold: Hold?) -> String {
        hold.map { "\($0)" } ?? "inactive"
    }

    private func stopSilence() {
        if silence.isRunning { silence.stop() }
    }

    /// Renders zeros on the audio thread, so it is built outside the main actor.
    private nonisolated static func makeSilenceSource() -> AVAudioSourceNode {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        return AVAudioSourceNode(format: format) { _, _, _, bufferList in
            for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            return noErr
        }
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            LifecycleLog.note("audio interruption began: reason \(reason.map(String.init) ?? "none") hold \(Self.name(hold))")
            onInterruption?(.began)
            onNoteInterruption?(.began)
        case .ended:
            let raw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: raw)
            LifecycleLog.note("audio interruption ended: resume \(options.contains(.shouldResume))")
            onInterruption?(.ended(shouldResume: options.contains(.shouldResume)))
            onNoteInterruption?(.ended(shouldResume: options.contains(.shouldResume)))
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        if reason == .oldDeviceUnavailable {
            LifecycleLog.note("audio route lost")
            onRouteLost?()
        }
    }
}
