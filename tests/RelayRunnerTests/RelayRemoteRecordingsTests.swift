import AVFoundation
import CryptoKit
import RelayRemoteProtocol
import XCTest
@testable import relay_runner

/// A notes library that answers a create as the daemon does: one note for
/// each request id, however often it is sent (RR-672).
private final class RecordingLibrary: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [RelayProjectNoteCreateRequest] = []
    private var storedCreates = 0
    private var storedFailure: Error?
    private var storedLosesAnswer = false

    var notes: [RelayProjectNoteCreateRequest] { lock.withLock { stored } }
    var creates: Int { lock.withLock { storedCreates } }
    var failure: Error? {
        get { lock.withLock { storedFailure } }
        set { lock.withLock { storedFailure = newValue } }
    }
    /// The next create is stored, but its answer never arrives.
    func loseNextAnswer() { lock.withLock { storedLosesAnswer = true } }

    func create(_ request: RelayProjectNoteCreateRequest) throws -> String {
        try lock.withLock {
            storedCreates += 1
            if let storedFailure { throw storedFailure }
            if let known = stored.first(where: { $0.requestID == request.requestID }) {
                XCTAssertEqual(known, request, "the daemon refuses a request id used for something else")
            } else {
                stored.append(request)
            }
            if storedLosesAnswer {
                storedLosesAnswer = false
                throw URLError(.networkConnectionLost)
            }
            return "note-\(request.requestID)"
        }
    }
}

/// Hears "Part N." in each window, or nothing.
private struct ScriptedTranscriber: MeetingWindowTranscribing {
    var hearsSpeech = true

    func prepare(onState: @escaping @Sendable (MeetingLocalModelState) -> Void) async throws {}

    func transcribe(_ request: MeetingTranscriptionRequest) async throws -> MeetingTranscriptionResult {
        XCTAssertTrue(request.samples.contains { abs($0) > 0.05 }, "the audio itself reaches the transcriber")
        return MeetingTranscriptionResult(text: hearsSpeech ? "Part \(request.windowSequence)." : "", tokens: [],
                                          processingMilliseconds: 1)
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ on: Bool) { stored = on }
    var isOn: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// RR-672: a recording from the phone becomes a note, against the real
/// session-control socket, a temporary folder and a library in memory.
@MainActor
final class RelayRemoteRecordingsTests: XCTestCase {
    private var directory: URL!
    private var library: RecordingLibrary!
    private let busy = Switch(false)
    private let modelInstalled = Switch(true)
    private let hearsSpeech = Switch(true)
    private var servers: [RelaySessionControlServer] = []

    override func setUp() async throws {
        // A Unix socket's path has to be short.
        directory = URL(fileURLWithPath: "/tmp/rr672-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        library = RecordingLibrary()
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: directory)
    }

    private var root: URL { directory.appendingPathComponent("remote-recordings", isDirectory: true) }

    private func files(_ id: String) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(id).path)) ?? [])
    }

    private func recordings() -> RelayRemoteRecordings {
        RelayRemoteRecordings(directory: root, pipeline: .init(
            notetakerIsBusy: { [busy] in busy.isOn },
            transcriber: { [modelInstalled, hearsSpeech] in
                guard modelInstalled.isOn else { throw RelayRemoteRecordings.Refusal(message: RelayRemoteRecordings.noModel) }
                return MeetingRecordingTranscriber(transcriber: ScriptedTranscriber(hearsSpeech: hearsSpeech.isOn))
            },
            provider: { "claude" },
            saveNote: { [library] in try library!.create($0) },
            busyPoll: 0.02))
    }

    /// Relay Runner as it starts: on the same folder, after a restart.
    @discardableResult
    private func launch(host: RelaySessionControlHost? = nil, notes: RelayRemoteNotesFeed? = nil,
                        recordings: RelayRemoteRecordings?) throws -> RelaySessionControlServer {
        servers.forEach { $0.stop() }
        let host = host ?? RelaySessionControlHost(projects: { [] }, snapshot: { .init() }, start: { _, _ in false },
                                                   stop: {}, message: { nil })
        let server = RelaySessionControlServer(
            control: RelaySessionControl(host: host), notes: notes, recordings: recordings,
            path: directory.appendingPathComponent("c.sock").path,
            bridgePath: directory.appendingPathComponent("b.sock").path, tickInterval: 0.05, notesInterval: 0.2)
        try server.start()
        servers = [server]
        return server
    }

    private func phone() async throws -> PhoneClient {
        let phone = try PhoneClient(path: directory.appendingPathComponent("c.sock").path)
        phone.send(raw: #"{"device_id":"phone-1","type":"identify"}"#)
        guard case .sessionState(let state) = try await phone.next({ $0.typeName == "session_state" }) else { return phone }
        XCTAssertEqual(state.recordings, true, "the phone can tell this Mac takes recordings")
        return phone
    }

    /// `seconds` of a tone, as the phone's recorder writes it.
    private func recording(seconds: Double) throws -> Data {
        let url = directory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = Double(MeetingCompressedAudioRecorder.sampleRate)
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: MeetingCompressedAudioRecorder.bitRate,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let count = AVAudioFrameCount(seconds * rate)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
            buffer.frameLength = count
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<Int(count) { samples[index] = 0.4 * sinf(Float(index) * 0.17) }
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func offer(_ data: Data, durationMs: Int = 90_000) -> RecordingOffer {
        RecordingOffer(recordingId: UUID().uuidString.lowercased(), byteSize: data.count,
                       sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                       startedAt: "2026-12-27T20:00:00.400+11:00", durationMs: durationMs)
    }

    private func chunk(_ offer: RecordingOffer, _ data: Data, _ part: Int) -> Frame {
        let size = RelayRemoteProtocol.mediaChunkBytes
        return .recordingChunk(RecordingChunk(
            recordingId: offer.recordingId, part: part, parts: offer.parts,
            data: data[part * size..<min(data.count, (part + 1) * size)].base64EncodedString()))
    }

    private func status(_ phone: PhoneClient, timeout: Double = 20) async throws -> RecordingStatus {
        guard case .recordingStatus(let status) = try await phone.next(timeout: timeout, { $0.typeName == "recording_status" })
        else { throw POSIXError(.EINVAL) }
        return status
    }

    /// Offers and sends as the phone does, up to and without `stop`; returns
    /// the first part the Mac asked for.
    @discardableResult
    private func send(_ offer: RecordingOffer, _ data: Data, to phone: PhoneClient, stop: Int = .max) async throws -> Int {
        phone.send(.recordingOffer(offer))
        let first = try await status(phone)
        XCTAssertEqual(first.state, .receiving)
        var sent = first.nextPart ?? 0
        var wanted = sent
        let end = min(stop, offer.parts)
        while wanted < end {
            while sent < min(wanted + RelayRemoteProtocol.mediaWindow, end) {
                try await phone.sendAll(FrameCodec.encode(chunk(offer, data, sent)))
                sent += 1
            }
            if sent == offer.parts, wanted == offer.parts - 1 { break }
            let next = try await status(phone)
            XCTAssertEqual(next, RecordingStatus(recordingId: offer.recordingId, state: .receiving, nextPart: wanted + 1))
            wanted += 1
        }
        return first.nextPart ?? 0
    }

    /// Every state up to the one that ends it.
    private func outcome(_ phone: PhoneClient) async throws -> [RecordingStatus] {
        var all: [RecordingStatus] = []
        while true {
            all.append(try await status(phone))
            if [.saved, .refused, .failed].contains(all.last!.state) { return all }
        }
    }

    // MARK: A note

    func testARecordingBecomesOneNoteWithItsOwnTimes() async throws {
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 40)
        let offer = offer(data)
        XCTAssertGreaterThan(offer.parts, RelayRemoteProtocol.mediaWindow, "longer than the window")
        let first = try await send(offer, data, to: phone)
        XCTAssertEqual(first, 0)
        let states = try await outcome(phone)
        XCTAssertEqual(states.map(\.state), [.received, .transcribing, .saved])

        XCTAssertEqual(library.notes.count, 1)
        let note = try XCTUnwrap(library.notes.first)
        XCTAssertEqual(states.last?.noteId, "note-\(note.requestID)")
        XCTAssertEqual(note.captureStartedAt, "2026-12-27T09:00:00Z")
        XCTAssertEqual(note.createdAt, note.captureStartedAt)
        XCTAssertEqual(note.captureEndedAt, "2026-12-27T09:01:30Z", "the phone's duration, pauses included, not the audio's")
        XCTAssertEqual(note.recordingState, .completed)
        XCTAssertEqual(note.provider, "claude")
        XCTAssertGreaterThan(note.segments.count, 1)
        XCTAssertEqual(note.segments.map(\.text), note.segments.indices.map { "Part \($0)." })
        XCTAssertEqual(note.segments.first?.startMilliseconds, 0)
        XCTAssertEqual(try XCTUnwrap(note.segments.last?.endMilliseconds), 40_000, accuracy: 300)
        XCTAssertEqual(files(offer.recordingId), ["recording.json"], "the audio and the transcript are gone")
    }

    func testARecordingWithNoSpeechIsAnEmptyNote() async throws {
        hearsSpeech.isOn = false
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 2)
        try await send(offer(data), data, to: phone)
        let states = try await outcome(phone)
        XCTAssertEqual(states.last?.state, .saved)
        XCTAssertEqual(library.notes.map(\.segments), [[]])
        XCTAssertEqual(library.notes.first?.recordingState, .completed)
    }

    // MARK: Receiving

    func testATransferCutOffResumesFromThePartItReached() async throws {
        try launch(recordings: recordings())
        let data = try recording(seconds: 40)
        let offer = offer(data)
        try await send(offer, data, to: try await phone(), stop: 3)
        XCTAssertEqual(files(offer.recordingId), ["recording.json", "audio.part"])
        for name in ["", "/recording.json", "/audio.part"] {
            let path = root.appendingPathComponent(offer.recordingId).path + name
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, name.isEmpty ? 0o700 : 0o600, "only the user can read \(name)")
        }

        // A lost connection, then a restart that also cut a part short.
        let again = try await phone()
        again.send(.recordingOffer(offer))
        let reached = try await status(again)
        XCTAssertEqual(reached.nextPart, 3)
        let part = try FileHandle(forWritingTo: root.appendingPathComponent(offer.recordingId + "/audio.part"))
        try part.seekToEnd()
        try part.write(contentsOf: Data([1, 2, 3]))
        try part.close()
        try launch(recordings: recordings())
        let last = try await phone()
        // A part nobody offered here, a repeat and one past a gap are ignored.
        try await last.sendAll(FrameCodec.encode(chunk(offer, data, 3)))
        let resumed = try await send(offer, data, to: last)
        XCTAssertEqual(resumed, 3)
        let states = try await outcome(last)
        XCTAssertEqual(states.last?.state, .saved)
        XCTAssertEqual(library.notes.count, 1)
    }

    func testADamagedOrOversizedRecordingIsRefusedWithAReason() async throws {
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 2)
        var wrong = offer(data)
        wrong.sha256 = String(repeating: "0", count: 64)
        try await send(wrong, data, to: phone)
        let refused = try await status(phone)
        XCTAssertEqual(refused, RecordingStatus(recordingId: wrong.recordingId, state: .refused, error: RelayRemoteRecordings.damaged))
        XCTAssertEqual(files(wrong.recordingId), [], "a Retry starts again from the first part")

        var large = offer(data)
        large.byteSize = RelayRemoteProtocol.maxRecordingBytes + 1
        phone.send(.recordingOffer(large))
        let tooLong = try await status(phone)
        XCTAssertEqual(tooLong, RecordingStatus(recordingId: large.recordingId, state: .refused, error: RelayRemoteRecordings.tooLong))
        XCTAssertEqual(RelayRemoteProtocol.maxRecordingBytes, MeetingCompressedAudioRecorder.defaultBudgetBytes)

        var undated = offer(data)
        undated.startedAt = "yesterday"
        phone.send(.recordingOffer(undated))
        let noDate = try await status(phone)
        XCTAssertEqual(noDate.error, RelayRemoteRecordings.badTimes)

        var short = offer(data)
        short.recordingId = UUID().uuidString.lowercased()
        phone.send(.recordingOffer(short))
        _ = try await status(phone)
        phone.send(.recordingChunk(RecordingChunk(recordingId: short.recordingId, part: 0, parts: short.parts, data: "AAAA")))
        let damaged = try await status(phone)
        XCTAssertEqual(damaged.error, RelayRemoteRecordings.damaged)

        phone.send(raw: #"{"type":"recording_offer","recording_id":"../../x"}"#)
        guard case .error(let error) = try await phone.next({ $0.typeName == "error" }) else { return }
        XCTAssertEqual(error.code, "invalid_field")
        XCTAssertTrue(library.notes.isEmpty)
    }

    /// The Mac answers a list between two parts, however long the recording is.
    func testAListIsNotHeldBehindALargeRecording() async throws {
        let page = RelayProjectNoteListResponse(
            notes: [], artifactCommit: "c", limit: 100, hasMore: false, nextCursor: nil, totalCount: 0,
            sync: RelayProjectNoteSyncState(mode: "local_only", state: "local_only", recovery: nil))
        let feed = RelayRemoteNotesFeed(fetchPage: { _, _ in page }, fetchNote: { _ in throw URLError(.unknown) },
                                        deleteNote: { _ in }, answer: { _, _ in "" })
        try launch(notes: feed, recordings: recordings())
        let phone = try await phone()
        let data = Data(repeating: 0x5A, count: 4 * 1024 * 1024)
        let offer = offer(data)
        XCTAssertEqual(offer.parts, 171)
        phone.send(.recordingOffer(offer))
        _ = try await status(phone)
        var sent = 0, wanted = 0, askedAt: Int?, answeredAt: Int?
        while wanted < offer.parts - 1 {
            while sent < min(wanted + RelayRemoteProtocol.mediaWindow, offer.parts) {
                try await phone.sendAll(FrameCodec.encode(chunk(offer, data, sent)))
                sent += 1
            }
            if wanted == 60, askedAt == nil {
                askedAt = wanted
                phone.send(.notesCommand(NotesCommand(clientId: UUID().uuidString.lowercased())))
            }
            switch try await phone.next(timeout: 30, { ["recording_status", "notes_state"].contains($0.typeName) }) {
            case .notesState: answeredAt = answeredAt ?? wanted
            case .recordingStatus(let status): wanted = try XCTUnwrap(status.nextPart)
            default: break
            }
        }
        XCTAssertEqual(askedAt, 60)
        XCTAssertLessThan(try XCTUnwrap(answeredAt) - 60, 60, "the list came while the recording was still arriving")

        // It is not audio, so it fails and is kept for a Retry.
        let states = try await outcome(phone)
        XCTAssertEqual(states.last?.error, RelayRemoteRecordings.unreadable)
        XCTAssertTrue(files(offer.recordingId).contains("audio.m4a"))
        XCTAssertTrue(library.notes.isEmpty)
    }

    // MARK: Exactly one note

    func testTheSameRecordingSentAgainGivesTheSameNote() async throws {
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 3)
        let offer = offer(data)
        try await send(offer, data, to: phone)
        let first = try await outcome(phone)

        // The phone did not hear `saved`, so it offers it again, in capitals too.
        for launchAgain in [false, true] {
            if launchAgain { try launch(recordings: recordings()) }
            let again = try await self.phone()
            var repeated = offer
            repeated.recordingId = offer.recordingId.uppercased()
            again.send(.recordingOffer(repeated))
            let answer = try await status(again)
            XCTAssertEqual(answer, first.last)
        }
        XCTAssertEqual(library.creates, 1)

        // Its name cannot stand for anything else, which would be lost.
        var other = offer
        other.sha256 = String(repeating: "0", count: 64)
        let last = try await self.phone()
        last.send(.recordingOffer(other))
        let reused = try await status(last)
        XCTAssertEqual(reused.error, RelayRemoteRecordings.reused)
    }

    func testARestartBeforeTheTranscriptionGivesOneNote() async throws {
        busy.isOn = true
        try launch(recordings: recordings())
        let data = try recording(seconds: 3)
        let offer = offer(data)
        let before = try await phone()
        try await send(offer, data, to: before)
        let stored = try await status(before)
        XCTAssertEqual(stored.state, .received)

        // The first one stays held at the busy Notetaker, as if it had ended.
        let relaunched = RelayRemoteRecordings(directory: root, pipeline: .init(
            notetakerIsBusy: { false },
            transcriber: { MeetingRecordingTranscriber(transcriber: ScriptedTranscriber()) },
            provider: { nil }, saveNote: { [library] in try library!.create($0) }))
        try launch(recordings: relaunched)
        try await eventually("the note without the phone") { self.library.notes.count == 1 && self.files(offer.recordingId) == ["recording.json"] }
        let after = try await phone()
        after.send(.recordingOffer(offer))
        let answer = try await status(after)
        XCTAssertEqual(answer.state, .saved)
        XCTAssertEqual(library.notes.count, 1)
    }

    /// The library made the note but its answer was lost: the retry sends the
    /// very same request, which the library answers with that note.
    func testALostAnswerFromTheLibraryDoesNotMakeASecondNote() async throws {
        library.loseNextAnswer()
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 3)
        let offer = offer(data)
        try await send(offer, data, to: phone)
        let failed = try await outcome(phone)
        XCTAssertEqual(failed.last?.state, .failed)
        phone.send(.recordingOffer(offer))
        let retried = try await outcome(phone)
        XCTAssertEqual(retried.last?.state, .saved)
        XCTAssertEqual(library.creates, 2)
        XCTAssertEqual(library.notes.count, 1)
    }

    // MARK: Failure and waiting

    func testTheAudioStaysAfterAFailureAndRetryNeedsNoUpload() async throws {
        modelInstalled.isOn = false
        try launch(recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 3)
        let offer = offer(data)
        try await send(offer, data, to: phone)
        let noModel = try await outcome(phone)
        XCTAssertEqual(noModel.last, RecordingStatus(recordingId: offer.recordingId, state: .failed, error: RelayRemoteRecordings.noModel))
        XCTAssertEqual(files(offer.recordingId), ["recording.json", "audio.m4a"])

        modelInstalled.isOn = true
        library.failure = OrchestratorClientError.badStatus(500, #"{"error":"failed in /secret/path"}"#)
        phone.send(.recordingOffer(offer))
        let notSaved = try await outcome(phone)
        XCTAssertEqual(notSaved.map(\.state), [.received, .transcribing, .failed])
        XCTAssertEqual(notSaved.last?.error, RelayRemoteRecordings.notSaved, "the daemon's own text stays on the Mac")
        XCTAssertTrue(files(offer.recordingId).contains("audio.m4a"))

        library.failure = nil
        phone.send(.recordingOffer(offer))
        let saved = try await outcome(phone)
        XCTAssertEqual(saved.last?.state, .saved)
        XCTAssertEqual(files(offer.recordingId), ["recording.json"])
        XCTAssertEqual(library.notes.count, 1)
    }

    /// Two recordings arrive while the Mac takes notes itself: both wait, then
    /// each is made in turn. The agents run on throughout.
    func testRecordingsWaitForTheNotetakerAndLeaveTheAgentsRunning() async throws {
        busy.isOn = true
        let ended = LockedList()
        let live = RelaySessionControlHost.LiveSession(projectID: "p", name: "relay-runner", agent: .puck)
        let host = RelaySessionControlHost(
            projects: { [] }, snapshot: { .init(live: [live], activeAgent: .puck) },
            start: { _, _ in ended.append("start"); return false }, stop: { ended.append("stop") }, message: { nil })
        try launch(host: host, recordings: recordings())
        let phone = try await phone()
        let data = try recording(seconds: 3)
        let offers = [offer(data), offer(data)]
        for offer in offers {
            try await send(offer, data, to: phone)
            let stored = try await status(phone)
            XCTAssertEqual(stored.state, .received)
        }
        do {
            _ = try await status(phone, timeout: 0.5)
            XCTFail("nothing is transcribed while the Notetaker is busy")
        } catch {}
        XCTAssertTrue(library.notes.isEmpty)

        busy.isOn = false
        var states: [RecordingStatus] = []
        for _ in 0..<2 { states += try await outcome(phone) }
        XCTAssertEqual(states.map(\.recordingId), offers.flatMap { [$0.recordingId, $0.recordingId] })
        XCTAssertEqual(states.map(\.state), [.transcribing, .saved, .transcribing, .saved])
        XCTAssertEqual(library.notes.count, 2)
        XCTAssertEqual(ended.items, [], "no agent was started or stopped")
        phone.send(.sessionCommand(SessionCommand(clientId: UUID().uuidString.lowercased(), action: .state)))
        guard case .sessionState(let state) = try await phone.next({ $0.typeName == "session_state" }) else { return }
        XCTAssertEqual(state.runningAgents, ["puck"])
    }

    func testOnlyCaptureAndTranscriptionHoldARecordingBack() {
        let busy: [MeetingNoteCoordinatorPhase] = [.preparing, .recording, .paused, .transcribing, .stopping, .cancelling]
        let free: [MeetingNoteCoordinatorPhase] = [.idle, .saved, .interrupted, .error]
        XCTAssertTrue(busy.allSatisfy(\.isMakingANote))
        XCTAssertFalse(free.contains(where: \.isMakingANote), "a failed note may wait for the user for days")
    }

    func testOnlyAnOldPartialIsDroppedAtLaunch() async throws {
        try launch(recordings: recordings())
        let data = try recording(seconds: 40)
        let offers = [offer(data), offer(data)]
        let phone = try await phone()
        for offer in offers { try await send(offer, data, to: phone, stop: 2) }
        let old = Date().addingTimeInterval(-RelayRemoteRecordings.partialLifetime - 60)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: root.appendingPathComponent(offers[0].recordingId + "/audio.part").path)
        try launch(recordings: recordings())
        try await eventually("the old partial to go") { self.files(offers[0].recordingId).isEmpty }
        XCTAssertEqual(files(offers[1].recordingId), ["recording.json", "audio.part"])
    }

    func testAMacThatCannotTakeThemSaysSo() async throws {
        try launch(recordings: nil)
        let phone = try await phone()
        phone.send(.recordingOffer(offer(Data([1]))))
        let refused = try await status(phone)
        XCTAssertEqual(refused.error, RelayRemoteRecordings.unavailable)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Real speech

    /// The whole path with the Mac's speech model and a real daemon: set
    /// RR672_DAEMON_PORT to a throwaway daemon with a library of its own, and
    /// RR672_SPEECH to an AAC `.m4a` from `say`.
    func testRealSpeechBecomesANoteInATestLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let port = environment["RR672_DAEMON_PORT"].flatMap(Int.init), let speech = environment["RR672_SPEECH"] else {
            throw XCTSkip("Set RR672_DAEMON_PORT and RR672_SPEECH to transcribe real speech into a throwaway library")
        }
        let users = try? String(contentsOfFile: "/tmp/relay_orchestrator-\(getuid()).port", encoding: .utf8)
        XCTAssertNotEqual(port, users.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 7634,
                          "never the user's own daemon")
        let model = STTModel.phonon2.rawValue
        let live = RelayRemoteRecordings.Pipeline.live(notetakerIsBusy: { false }, model: { model }, provider: { nil })
        try launch(recordings: RelayRemoteRecordings(directory: root, pipeline: .init(
            notetakerIsBusy: { false }, transcriber: live.transcriber, provider: { nil },
            saveNote: { request in
                let post = try XCTUnwrap(OrchestratorClient.projectNoteCreateRequest(
                    request, repoPath: "", projectScopeToken: nil, port: port))
                let (body, response) = try await URLSession.shared.data(for: post)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201, String(decoding: body, as: UTF8.self))
                return try JSONDecoder().decode(RelayProjectNoteResponse.self, from: body).note.identity.artifactID
            })))
        let phone = try await phone()
        let data = try Data(contentsOf: URL(fileURLWithPath: speech))
        let offer = offer(data, durationMs: 125_000)
        try await send(offer, data, to: phone)
        var last: RecordingStatus
        repeat { last = try await status(phone, timeout: 120) } while last.state == .received || last.state == .transcribing
        XCTAssertEqual(last.state, .saved, last.error ?? "")

        let (list, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/v1/artifacts/notes?limit=50&repo_path=")!)
        let notes = try JSONDecoder().decode(RelayProjectNoteListResponse.self, from: list).notes
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.artifactID, last.noteId)
        XCTAssertEqual(notes.first?.createdAt, "2026-12-27T09:00:00Z")
        XCTAssertEqual(notes.first?.durationSeconds, 125)
        XCTAssertEqual(notes.first?.recordingState, .completed)
        let id = try XCTUnwrap(notes.first?.noteID)
        let (body, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/v1/artifacts/notes/\(id)?repo_path=")!)
        let markdown = try XCTUnwrap(JSONDecoder().decode(RelayProjectNoteResponse.self, from: body).markdown)
        for word in (environment["RR672_WORDS"] ?? "").split(separator: ",") {
            XCTAssertTrue(markdown.localizedCaseInsensitiveContains(word), "\(word) in the transcript")
        }
    }
}
