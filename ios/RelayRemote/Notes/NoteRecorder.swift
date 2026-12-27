import AVFoundation
import RelayRemoteKit
import SwiftUI
import UIKit

/// RR-671: records a note with the phone's microphone, from Start Notetaker to
/// Save or Cancel. It needs no Mac. The audio is on disk as it is heard
/// (`RecordingStore`), so a recording the app did not live to save is offered
/// at the next launch.
@MainActor
@Observable
final class NoteRecorder {
    enum Phase: Equatable {
        case idle
        case recording
        case paused(PauseReason)
        /// The last run was killed while it recorded: Save or Cancel.
        case recovered
    }

    enum PauseReason: Equatable {
        case user
        /// A phone call or another app has the microphone.
        case interrupted
        /// The microphone or the storage failed, or the recording is as long as it can be.
        case stopped
    }

    /// Why Start Notetaker did not record, or left nothing.
    enum Notice: Equatable { case microphoneOff, microphoneUnavailable, nothingRecorded }

    private(set) var phase = Phase.idle
    /// What has been recorded, without the pauses.
    private(set) var seconds = 0
    private(set) var notice: Notice?
    /// When the recording under way began, pauses included; nil once it is
    /// saved or cancelled.
    var startedAt: Date? {
        switch phase {
        case .recording, .paused: return recording?.startedAt
        case .idle, .recovered: return nil
        }
    }

    /// `startedAt` or the use of the microphone changed.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onLevel: (VoiceLevel) -> Void = { _ in }
    /// Saved, its audio not yet one file.
    @ObservationIgnored var onSaved: (StoredRecording) -> Void = { _ in }
    /// Ends whatever else has the microphone.
    @ObservationIgnored var beforeStart: () async -> Void = {}

    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let microphone: NoteMicrophone
    @ObservationIgnored private let permission: () async -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var recording: StoredRecording?
    @ObservationIgnored private var sink: Sink?
    /// When the last of a recovered recording was heard.
    @ObservationIgnored private var recoveredEnd: Date?
    /// Handed to `onSaved` in this run. One whose end could not be written, the
    /// storage being full, still looks unsaved on disk and is not offered again.
    @ObservationIgnored private var handedOver: Set<UUID> = []
    /// Each press waits for the one before it, so none meets a microphone half started.
    @ObservationIgnored private var work: Task<Void, Never>?

    init(store: RecordingStore, microphone: NoteMicrophone,
         permission: @escaping () async -> Bool = { await AVAudioApplication.requestRecordPermission() },
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.microphone = microphone
        self.permission = permission
        self.now = now
        microphone.onLost = { [weak self] in self?.pause(.stopped) }
    }

    @discardableResult
    private func run(_ step: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = work
        let task = Task {
            await before?.value
            await step()
        }
        work = task
        return task
    }

    // MARK: The dock's buttons

    @discardableResult
    func start() -> Task<Void, Never> {
        run { [self] in
            guard phase == .idle else { return }
            notice = nil
            guard await permission() else { return refuse(.microphoneOff) }
            // First, so that nothing is speaking when the microphone opens (RR-673).
            guard let (recording, writer) = try? store.create(at: now()) else { return refuse(.microphoneUnavailable) }
            self.recording = recording
            seconds = 0
            phase = .recording
            onChange()
            await beforeStart()
            let sink = Sink(writer: writer)
            self.sink = sink
            guard await listen(sink) else {
                clear()
                store.discard(recording.id)
                return refuse(.microphoneUnavailable)
            }
            announce("Recording")
        }
    }

    @discardableResult
    func pause(_ reason: PauseReason = .user) -> Task<Void, Never> {
        run { [self] in
            guard phase == .recording else { return }
            phase = .paused(reason)
            await microphone.stop(keepingSession: reason == .interrupted)
            sink?.pause()
            onChange()
            announce(reason == .user ? "Paused" : reason == .interrupted ? "Paused by another app" : "Recording stopped")
            if reason == .stopped { RelayHaptics.failure() }
        }
    }

    /// `reason` resumes only what was paused for it.
    @discardableResult
    func resume(from reason: PauseReason? = nil) -> Task<Void, Never> {
        run { [self] in
            guard case .paused(let paused) = phase, reason == nil || paused == reason, let sink else { return }
            phase = .recording
            guard await listen(sink) else {
                phase = .paused(.interrupted)
                onChange()
                RelayHaptics.failure()
                return announce("The microphone is in use")
            }
            onChange()
            announce("Recording")
        }
    }

    @discardableResult
    func save() -> Task<Void, Never> {
        run { [self] in
            guard var saved = recording else { return }
            if phase == .recovered {
                saved.endedAt = recoveredEnd
            } else {
                await microphone.stop(keepingSession: false)
                saved.endedAt = now()
                sink?.finish()
            }
            clear()
            guard store.hasSegments(saved.id) else {
                store.discard(saved.id)
                return refuse(.nothingRecorded)
            }
            // Written first: killed from here on, it is sent without asking. If
            // it cannot be written, the next launch offers it.
            try? store.write(saved)
            handedOver.insert(saved.id)
            onSaved(saved)
            announce("Saved")
        }
    }

    /// Discards the recording and its files. The dock asks first.
    @discardableResult
    func cancel() -> Task<Void, Never> {
        run { [self] in
            guard let recording else { return }
            if phase != .recovered { await microphone.stop(keepingSession: false) }
            sink?.finish()
            clear()
            store.discard(recording.id)
            announce("Recording cancelled")
        }
    }

    // MARK: Around it

    /// Offers what an earlier run recorded and never saved.
    @discardableResult
    func recover() -> Task<Void, Never> {
        run { [self] in
            guard phase == .idle else { return }
            for unsaved in store.all() where unsaved.endedAt == nil && !handedOver.contains(unsaved.id) {
                let store = store
                guard let kept = await Task.detached(operation: { store.kept(unsaved.id) }).value else {
                    store.discard(unsaved.id)
                    continue
                }
                recording = unsaved
                recoveredEnd = kept.endedAt
                seconds = Int(kept.seconds)
                phase = .recovered
                return
            }
        }
    }

    /// A phone call, or another app taking the microphone: it pauses, and
    /// goes on by itself only when iOS says it may.
    func interrupted(_ interruption: AudioSessionController.Interruption) {
        switch interruption {
        case .began:
            pause(.interrupted)
        case .ended(let shouldResume):
            if shouldResume {
                resume(from: .interrupted)
            } else {
                run { [self] in
                    guard phase == .paused(.interrupted) else { return }
                    await microphone.stop(keepingSession: false)
                    onChange()
                }
            }
        }
    }

    /// The app was opened: the microphone may have been allowed since.
    func appBecameActive() {
        if notice == .microphoneOff, AVAudioApplication.shared.recordPermission == .granted { notice = nil }
    }

    private func listen(_ sink: Sink) async -> Bool {
        sink.report = { [weak self, weak sink] heard in
            Task { @MainActor in
                guard let self, let sink, self.sink === sink else { return }
                switch heard {
                case .level(let level): if self.phase == .recording { self.onLevel(level) }
                case .seconds(let seconds): self.seconds = seconds
                case .failed: self.pause(.stopped)
                }
            }
        }
        sink.open()
        do {
            try await microphone.start { sink.hear($0) }
            return true
        } catch {
            return false
        }
    }

    private func clear() {
        phase = .idle
        recording = nil
        sink = nil
        onChange()
        // Another one may be waiting to be offered.
        recover()
    }

    private func refuse(_ notice: Notice) {
        self.notice = notice
        RelayHaptics.failure()
        announce(notice.text)
    }

    private func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    /// Where the microphone's buffers go, off the main actor.
    private final class Sink: @unchecked Sendable {
        enum Report { case level(VoiceLevel), seconds(Int), failed }

        private let lock = NSLock()
        private let writer: RecordingSegmentWriter
        private var seconds = 0
        /// False from a pause or a failure until the microphone starts again,
        /// so a last buffer on its way opens no new segment.
        private var isOpen = false
        /// Set before the microphone starts.
        var report: @Sendable (Report) -> Void = { _ in }

        init(writer: RecordingSegmentWriter) { self.writer = writer }

        func open() { lock.withLock { isOpen = true } }

        func hear(_ buffer: AVAudioPCMBuffer) {
            report(.level(VoiceLevelAnalysis.analyse(buffer)))
            lock.withLock {
                guard isOpen else { return }
                do {
                    try writer.append(buffer)
                    let heard = writer.frames / RecordingSegmentWriter.sampleRate
                    guard heard != seconds else { return }
                    seconds = heard
                    report(.seconds(heard))
                } catch {
                    isOpen = false
                    report(.failed)
                }
            }
        }

        func pause() {
            lock.withLock {
                isOpen = false
                try? writer.closeSegment()
            }
        }

        func finish() {
            lock.withLock {
                isOpen = false
                try? writer.finish()
            }
        }
    }
}

extension NoteRecorder.Notice {
    var text: String {
        switch self {
        case .microphoneOff: return "Microphone access is off"
        case .microphoneUnavailable: return "The microphone is in use"
        case .nothingRecorded: return "Nothing was recorded"
        }
    }
}
