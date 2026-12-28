import AVFoundation
import Foundation
import RelayRemoteProtocol

/// RR-672: recordings made with the phone's Notetaker (docs/specs/relay-remote.md,
/// "Recordings from the phone"). Each arrives in parts, is stored whole, and
/// becomes a note in the global library through the transcriber the Mac's own
/// Notetaker uses after Stop. It never touches the agents, the microphone or
/// `startNoteTaker`.
///
/// A recording has a folder under `remote-recordings`, readable only by the
/// user, and what is in it says how far it has got, so a restart needs nothing
/// else: `audio.part` while it arrives, `audio.m4a` once it is whole and
/// checked, `note.json` once it is transcribed. When the note is saved only
/// `recording.json` stays, naming the note, so the same recording sent again
/// is answered with that note.
final class RelayRemoteRecordings: @unchecked Sendable {
    static let unavailable = "This Mac cannot take recordings from the phone right now."
    static let tooLong = "This recording is too long for your Mac. It can be \(RelayRemoteProtocol.maxRecordingBytes >> 20) MB at most."
    static let badTimes = "The recording does not say when it was made."
    static let reused = "Your Mac already has a different recording under this name."
    static let damaged = "The recording did not arrive whole. Try again."
    static let notStored = "Your Mac could not store the recording. Check its free space, then try again."
    static let unreadable = "The recording could not be read on your Mac."
    static let noModel = "The speech model is not installed on your Mac. Set up transcription in Relay Runner, then try again."
    static let modelFailed = "The speech model could not be loaded on your Mac. Try again."
    static let notTranscribed = "Your Mac could not transcribe the recording. Try again."
    static let notSaved = "Your Mac could not save the note. Try again."

    /// A reason to show on the phone.
    struct Refusal: Error { let message: String }

    /// Where the audio goes once it is stored.
    struct Pipeline: Sendable {
        /// The Mac's own Notetaker is recording or making a note.
        var notetakerIsBusy: @Sendable () async -> Bool
        /// Throws a `Refusal` when there is no speech model to transcribe with.
        var transcriber: @Sendable () async throws -> any MeetingRecordingTranscribing
        /// The provider that writes the title and summary.
        var provider: @Sendable () async -> String?
        /// Creates the note, or finds the one this request already created,
        /// and returns its id in the library.
        var saveNote: @Sendable (RelayProjectNoteCreateRequest) async throws -> String
        var busyPoll: TimeInterval = 1
    }

    static let defaultDirectory = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/relay-runner/remote-recordings", isDirectory: true)
    /// A recording that stopped arriving this long ago is dropped at launch.
    /// The phone still has it, and starts again.
    static let partialLifetime: TimeInterval = 7 * 24 * 60 * 60

    /// `recording.json`.
    private struct Entry: Codable {
        var offer: RecordingOffer
        var noteID: String?
    }

    private struct Folder {
        let url: URL
        var entry: URL { url.appendingPathComponent("recording.json") }
        var part: URL { url.appendingPathComponent("audio.part") }
        var audio: URL { url.appendingPathComponent("audio.m4a") }
        var note: URL { url.appendingPathComponent("note.json") }
        var hasAudio: Bool { FileManager.default.fileExists(atPath: audio.path) }

        func read() -> Entry? {
            (try? Data(contentsOf: entry)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
        }

        func write(_ entry: Entry) throws { try write(entry, to: self.entry) }

        func write<Value: Encodable>(_ value: Value, to url: URL) throws {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        /// The note is saved: nothing the user said stays here.
        func removeAudio() {
            for url in [part, audio, note] { try? FileManager.default.removeItem(at: url) }
        }
    }

    private let directory: URL
    private let pipeline: Pipeline
    private let queue = DispatchQueue(label: "com.relayrunner.remote-recordings", qos: .utility)
    /// Where every change goes; called on this object's queue. Set before `resume()`.
    var onStatus: ((RecordingStatus) -> Void)?
    // Confined to `queue`.
    /// The recordings offered since launch that are still arriving.
    private var arriving: [String: RecordingOffer] = [:]
    /// Stored recordings waiting for their turn, oldest first.
    private var waiting: [String] = []
    private var processing: String?
    private var processingState = RecordingTransferState.received

    init(directory: URL = defaultDirectory, pipeline: Pipeline) {
        self.directory = directory
        self.pipeline = pipeline
    }

    // MARK: From the phone

    func receive(_ offer: RecordingOffer) {
        queue.async { [self] in take(offer) }
    }

    func receive(_ chunk: RecordingChunk) {
        queue.async { [self] in take(chunk) }
    }

    private func take(_ offer: RecordingOffer) {
        let id = Self.key(offer.recordingId)
        guard offer.byteSize <= RelayRemoteProtocol.maxRecordingBytes else { return refuse(id, Self.tooLong) }
        guard Self.times(of: offer) != nil else { return refuse(id, Self.badTimes) }
        let folder = folder(id)
        // The audio first: `makeNote` names the note and then removes the audio,
        // off this queue, so a recording without audio already names its note.
        let hasAudio = folder.hasAudio
        let entry = folder.read()
        if let entry, entry.noteID != nil || hasAudio {
            guard entry.offer.sha256 == offer.sha256 else { return refuse(id, Self.reused) }
            if let noteID = entry.noteID { return send(id, .saved, noteID: noteID) }
            if processing == id { return send(id, processingState) }
            if waiting.contains(id) { return send(id, .received) }
            return enqueue(id)
        }
        do {
            if entry?.offer != offer {
                try? FileManager.default.removeItem(at: folder.url)
                try MeetingCompressedAudioRecorder.prepareDirectory(directory)
                try MeetingCompressedAudioRecorder.prepareDirectory(folder.url)
                try folder.write(Entry(offer: offer))
            }
        } catch {
            return refuse(id, Self.notStored)
        }
        arriving[id] = offer
        let held = Self.size(folder.part)
        guard held < offer.byteSize else { return finish(id, offer) }
        send(id, .receiving, nextPart: held / RelayRemoteProtocol.mediaChunkBytes)
    }

    /// Takes the one part wanted next. Any other is a repeat, or follows one
    /// that was lost, and is ignored: the phone offers the recording again
    /// when it hears nothing.
    private func take(_ chunk: RecordingChunk) {
        let id = Self.key(chunk.recordingId)
        let size = RelayRemoteProtocol.mediaChunkBytes
        guard let offer = arriving[id], chunk.parts == offer.parts else { return }
        let folder = folder(id)
        guard chunk.part == Self.size(folder.part) / size else { return }
        let start = chunk.part * size
        guard let bytes = Data(base64Encoded: chunk.data), bytes.count == min(size, offer.byteSize - start) else {
            return refuse(id, Self.damaged)
        }
        do {
            if chunk.part == 0 {
                guard FileManager.default.createFile(atPath: folder.part.path, contents: nil,
                                                     attributes: [.posixPermissions: 0o600]) else {
                    return refuse(id, Self.notStored)
                }
            }
            let file = try FileHandle(forWritingTo: folder.part)
            defer { try? file.close() }
            // A part cut short by a crash is written again.
            try file.truncate(atOffset: UInt64(start))
            try file.seek(toOffset: UInt64(start))
            try file.write(contentsOf: bytes)
        } catch {
            return refuse(id, Self.notStored)
        }
        guard chunk.part + 1 == offer.parts else { return send(id, .receiving, nextPart: chunk.part + 1) }
        finish(id, offer)
    }

    /// Every byte is here: check them, and only then tell the phone, which may
    /// delete its own copy.
    private func finish(_ id: String, _ offer: RecordingOffer) {
        let folder = folder(id)
        guard Self.size(folder.part) == offer.byteSize,
              (try? RelayRemoteMediaFile.sha256(of: folder.part)) == offer.sha256 else {
            try? FileManager.default.removeItem(at: folder.url)
            return refuse(id, Self.damaged)
        }
        do {
            let file = try FileHandle(forWritingTo: folder.part)
            try file.synchronize()
            try file.close()
            try FileManager.default.moveItem(at: folder.part, to: folder.audio)
        } catch {
            return refuse(id, Self.notStored)
        }
        arriving[id] = nil
        enqueue(id)
    }

    // MARK: The note

    /// Picks up what an earlier run left: a stored recording that has no note
    /// yet is transcribed.
    func resume() {
        queue.async { [self] in
            let ids = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            var stored: [(id: String, startedAt: String)] = []
            for id in ids where UUID(uuidString: id) != nil && processing != id && !waiting.contains(id) {
                let folder = folder(id)
                guard let entry = folder.read() else { continue }
                if entry.noteID != nil {
                    folder.removeAudio()
                } else if folder.hasAudio {
                    stored.append((id, entry.offer.startedAt))
                } else if Self.size(folder.part) == entry.offer.byteSize {
                    finish(id, entry.offer)
                } else if let changed = Self.modified(folder.part) ?? Self.modified(folder.entry),
                          Date().timeIntervalSince(changed) > Self.partialLifetime {
                    try? FileManager.default.removeItem(at: folder.url)
                }
            }
            for recording in stored.sorted(by: { $0.startedAt < $1.startedAt }) { enqueue(recording.id) }
        }
    }

    private func enqueue(_ id: String) {
        waiting.append(id)
        send(id, .received)
        processNext()
    }

    /// One recording at a time, and none while the Mac's Notetaker is busy.
    private func processNext() {
        guard processing == nil, !waiting.isEmpty else { return }
        let id = waiting.removeFirst()
        processing = id
        processingState = .received
        Task(priority: .utility) { [self] in
            while await pipeline.notetakerIsBusy() {
                try? await Task.sleep(nanoseconds: UInt64(pipeline.busyPoll * 1_000_000_000))
            }
            queue.async { [self] in
                processingState = .transcribing
                send(id, .transcribing)
            }
            let result: Result<String, Error>
            do { result = .success(try await makeNote(id)) } catch { result = .failure(error) }
            queue.async { [self] in
                processing = nil
                switch result {
                case .success(let noteID): send(id, .saved, noteID: noteID)
                case .failure(let error): send(id, .failed, error: Self.message(for: error))
                }
                processNext()
            }
        }
    }

    /// The request is kept before it is sent, so a retry or a restart sends
    /// the same one, which the library answers with the same note.
    private func makeNote(_ id: String) async throws -> String {
        let folder = folder(id)
        guard var entry = folder.read() else { throw Refusal(message: Self.unreadable) }
        let request: RelayProjectNoteCreateRequest
        if let data = try? Data(contentsOf: folder.note),
           let kept = try? JSONDecoder().decode(RelayProjectNoteCreateRequest.self, from: data) {
            request = kept
        } else {
            request = try await transcribe(id, entry.offer, folder)
            try folder.write(request, to: folder.note)
        }
        let noteID = try await pipeline.saveNote(request)
        entry.noteID = noteID
        try folder.write(entry)
        folder.removeAudio()
        return noteID
    }

    private func transcribe(_ id: String, _ offer: RecordingOffer, _ folder: Folder) async throws -> RelayProjectNoteCreateRequest {
        guard let times = Self.times(of: offer) else { throw Refusal(message: Self.badTimes) }
        let audio = try Audio(folder.audio, sessionID: id)
        let collector = MeetingNoteRevisionCollector()
        _ = try await pipeline.transcriber().transcribe(audio, sessionID: id) { event in
            if case .revision(let revision) = event { collector.append(revision) }
        }
        let now = Self.timestamp(Date())
        return RelayProjectNoteCreateRequest(
            requestID: "note-create-phone-\(id)",
            createdAt: times.start,
            captureStartedAt: times.start,
            capturedAt: now,
            recordingState: .completed,
            checkpointReason: .complete,
            segments: collector.values.sorted(by: MeetingNoteCoordinator.revisionOrder)
                .map { $0.projectNoteSegment(capturedAt: now) },
            captureEndedAt: times.end,
            provider: await pipeline.provider()
        )
    }

    /// The phone's file as the transcriber reads one of the Mac's recordings:
    /// one microphone track with no gaps.
    private struct Audio: MeetingRecordedAudioReading {
        let timingEpochs: [MeetingTimingEpoch]
        let totalMilliseconds: Int
        private let recording: MeetingCompressedAudioRecording

        init(_ url: URL, sessionID: String) throws {
            let rate = MeetingCompressedAudioRecorder.sampleRate
            guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate == Double(rate),
                  file.fileFormat.channelCount == 1 else { throw Refusal(message: RelayRemoteRecordings.unreadable) }
            let samples = Int(file.length)
            let epoch = MeetingTimingEpoch(epochID: "\(sessionID)-\(MeetingAudioSourceID.microphone.rawValue)-E0",
                                           sourceID: .microphone, sequence: 0, startSample: 0, startMilliseconds: 0,
                                           sampleRate: rate)
            timingEpochs = [epoch]
            totalMilliseconds = samples * 1_000 / rate
            recording = MeetingCompressedAudioRecording(
                directory: url.deletingLastPathComponent(),
                segments: [MeetingCompressedAudioSegment(
                    sourceID: .microphone, timingEpochID: epoch.epochID, startSample: 0, startMilliseconds: 0,
                    sampleCount: samples, fileName: url.lastPathComponent, byteCount: RelayRemoteRecordings.size(url))],
                lostSegmentCount: 0)
        }

        func chunks(for source: MeetingAudioSourceID) -> AsyncThrowingStream<MeetingAcceptedAudio, Error> {
            let cursor = MeetingNoteRecordingCursor(legacy: [], recorded: recording.chunks(for: source).makeAsyncIterator())
            return AsyncThrowingStream { try await cursor.next() }
        }
    }

    // MARK: Helpers

    private func send(_ id: String, _ state: RecordingTransferState, nextPart: Int? = nil, noteID: String? = nil, error: String? = nil) {
        if state != .receiving { NSLog("[RelayRemoteRecordings] %@ %@%@", id, state.rawValue, error.map { ": " + $0 } ?? "") }
        onStatus?(RecordingStatus(recordingId: id, state: state, nextPart: nextPart, noteId: noteID, error: error))
    }

    private func refuse(_ id: String, _ reason: String) {
        arriving[id] = nil
        send(id, .refused, error: reason)
    }

    private func folder(_ id: String) -> Folder {
        Folder(url: directory.appendingPathComponent(id, isDirectory: true))
    }

    /// The codec has checked that an id is a UUID, so it is safe as a folder's name.
    static func key(_ id: String) -> String { id.lowercased() }

    private static func size(_ url: URL) -> Int { (try? RelayRemoteMediaFile.fileSize(url)) ?? 0 }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// The recording's start and end as the Mac's Notetaker writes them: UTC,
    /// whole seconds. The library sorts notes by that text.
    static func times(of offer: RecordingOffer) -> (start: String, end: String)? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let start = fractional.date(from: offer.startedAt) ?? ISO8601DateFormatter().date(from: offer.startedAt) else {
            return nil
        }
        let whole = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))
        return (timestamp(whole), timestamp(whole.addingTimeInterval((Double(offer.durationMs) / 1_000).rounded())))
    }

    private static func timestamp(_ date: Date) -> String { date.ISO8601Format(.iso8601) }

    private static func message(for error: Error) -> String {
        switch error {
        case let refusal as Refusal: return refusal.message
        case MeetingRecordingTranscriptionError.modelUnavailable: return modelFailed
        case MeetingRecordingTranscriptionError.invalidRecording: return unreadable
        case is MeetingRecordingTranscriptionError: return notTranscribed
        default: return OrchestratorClient.isTransientDaemonConnectionError(error) ? RelayRemoteNotesFeed.daemonDown : notSaved
        }
    }
}

extension RelayRemoteRecordings.Pipeline {
    /// The app's own: the speech model in Settings, only if it is already on
    /// this Mac, and the daemon's global notes library. `model` and `provider`
    /// are read when a recording's turn comes.
    static func live(notetakerIsBusy: @escaping @Sendable () async -> Bool, model: @escaping @Sendable () async -> String,
                     provider: @escaping @Sendable () async -> String?) -> Self {
        Self(
            notetakerIsBusy: notetakerIsBusy,
            transcriber: {
                let name = await model()
                guard let model = try? STTModel.resolve(name), STTModelPreparation.isInstalled(model) else {
                    throw RelayRemoteRecordings.Refusal(message: RelayRemoteRecordings.noModel)
                }
                return MeetingRecordingTranscriber(transcriber: FluidAudioMeetingTranscriber(modelName: name))
            },
            provider: provider,
            saveNote: { request in
                // At launch the daemon may still be starting.
                var attempts = 10
                while true {
                    do {
                        return try await OrchestratorClient.createProjectNote(
                            request, repoPath: GlobalNoteStore.repositoryPath, projectScopeToken: nil).note.identity.artifactID
                    } catch where attempts > 1 && OrchestratorClient.isTransientDaemonConnectionError(error) {
                        attempts -= 1
                        try await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
            })
    }
}
