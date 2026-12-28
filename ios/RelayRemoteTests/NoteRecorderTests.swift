import AVFoundation
import RelayRemoteKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// RR-671: recording a note on the phone, and the recording on its way to
/// being a note on the Mac. The audio is synthetic and nothing sounds.
@MainActor
final class NoteRecorderTests: XCTestCase {
    /// Hears what the test says, at once.
    private final class Microphone: NoteMicrophone {
        var onLost: (() -> Void)?
        var hear: ((AVAudioPCMBuffer) -> Void)?
        var isRefused = false
        var starts = 0
        var keptSession = false
        private var frame = 0

        func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
            starts += 1
            if isRefused { throw CocoaError(.fileNoSuchFile) }
            self.hear = hear
        }

        func stop(keepingSession: Bool) async {
            hear = nil
            keptSession = keepingSession
        }

        func say(_ seconds: Double) {
            for _ in 0..<Int(seconds * 10) {
                hear?(SyntheticMicrophone.tone(from: frame, count: 4_800))
                frame += 4_800
            }
        }
    }

    private var directory: URL!
    private var store: RecordingStore!
    private var microphone: Microphone!
    private var recorder: NoteRecorder!
    private var time = Date(timeIntervalSince1970: 1_798_362_000)
    private var saved: [StoredRecording] = []
    private var changes: [Date?] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("NoteRecorderTests-\(UUID().uuidString)")
        store = RecordingStore(directory: directory)
        recorder = launch()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    /// The app starting with what is on disk.
    private func launch(allowed: Bool = true) -> NoteRecorder {
        microphone = Microphone()
        let recorder = NoteRecorder(store: store, microphone: microphone, permission: { allowed }, now: { [unowned self] in time })
        recorder.onSaved = { [unowned self] in saved.append($0) }
        recorder.onChange = { [unowned self, unowned recorder] in changes.append(recorder.startedAt) }
        return recorder
    }

    private var folders: [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }

    // MARK: The dock's buttons

    func testStartPauseResumeSaveGiveOneRecordingAsLongAsTheTimeShown() async throws {
        let start = time
        await recorder.start().value
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertEqual(recorder.startedAt, start)
        // The resampler holds back the last few milliseconds.
        microphone.say(12.1)
        await eventually { self.recorder.seconds == 12 }
        await recorder.pause().value
        XCTAssertEqual(recorder.phase, .paused(.user))
        XCTAssertEqual(recorder.startedAt, start, "a pause is still a recording: agents stay quiet")
        XCTAssertFalse(microphone.keptSession)
        microphone.say(5)
        await recorder.resume().value
        microphone.say(8)
        await eventually { self.recorder.seconds == 20 }
        time += 60
        await recorder.save().value

        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertNil(recorder.startedAt)
        XCTAssertEqual(changes, [start, start, start, nil])
        let ready = try store.prepare(try XCTUnwrap(saved.first))
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(Double(try AVAudioFile(forReading: store.audio(ready.id)).length) / 16_000, 20, accuracy: 0.2)
        XCTAssertEqual(ready.offer?.durationMs, 60_000, "the note runs from start to Save")
    }

    func testCancelRemovesTheRecordingAndItsFiles() async {
        await recorder.start().value
        microphone.say(3)
        XCTAssertEqual(folders.count, 1)
        await recorder.cancel().value
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertEqual(folders, [])
        XCTAssertEqual(saved, [])
        XCTAssertEqual(changes.last, .some(nil))
    }

    func testQuickPressesAreTakenInOrder() async {
        recorder.start()
        recorder.start()
        recorder.pause()
        await recorder.resume().value
        XCTAssertEqual(recorder.phase, .recording)
        XCTAssertEqual(microphone.starts, 2, "started once, resumed once")
        await recorder.save().value
        XCTAssertEqual(recorder.notice, .nothingRecorded)
        XCTAssertEqual(folders, [])
    }

    func testNoMicrophoneSaysSoAndLeavesNothing() async {
        recorder = launch(allowed: false)
        await recorder.start().value
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertEqual(recorder.notice, .microphoneOff)
        XCTAssertEqual(changes, [], "no agent was silenced")

        recorder = launch()
        microphone.isRefused = true
        await recorder.start().value
        XCTAssertEqual(recorder.notice, .microphoneUnavailable)
        XCTAssertEqual(changes.last, .some(nil))
        XCTAssertEqual(folders, [])
        microphone.isRefused = false
        await recorder.start().value
        XCTAssertNil(recorder.notice)
        await recorder.cancel().value
    }

    // MARK: Interruptions

    func testACallPausesItAndItGoesOnWhenIOSAllows() async {
        await recorder.start().value
        microphone.say(2.1)
        recorder.interrupted(.began)
        await eventually { self.recorder.phase == .paused(.interrupted) }
        await recorder.recover().value
        XCTAssertTrue(microphone.keptSession, "so iOS lets it go on from the background")
        XCTAssertNotNil(recorder.startedAt)
        recorder.interrupted(.ended(shouldResume: true))
        await eventually { self.recorder.phase == .recording && self.microphone.hear != nil }
        microphone.say(2)
        await eventually { self.recorder.seconds == 4 }

        // Not allowed: it waits for Resume, and lets the audio session go.
        recorder.interrupted(.began)
        recorder.interrupted(.ended(shouldResume: false))
        await eventually { self.recorder.phase == .paused(.interrupted) && !self.microphone.keptSession }
        // Still in use when the user tries.
        microphone.isRefused = true
        await recorder.resume().value
        XCTAssertEqual(recorder.phase, .paused(.interrupted))
        microphone.isRefused = false
        await recorder.resume().value
        XCTAssertEqual(recorder.phase, .recording)
        await recorder.cancel().value
    }

    func testAnInterruptionDoesNotEndTheUsersOwnPause() async {
        await recorder.start().value
        await recorder.pause().value
        recorder.interrupted(.began)
        recorder.interrupted(.ended(shouldResume: true))
        await recorder.recover().value
        XCTAssertEqual(recorder.phase, .paused(.user))
        await recorder.cancel().value
    }

    func testAMicrophoneThatStopsPausesIt() async {
        await recorder.start().value
        microphone.say(1)
        microphone.onLost?()
        await eventually { self.recorder.phase == .paused(.stopped) }
        await recorder.save().value
        XCTAssertEqual(saved.count, 1, "what was heard can still be saved")
    }

    /// The phone's microphone when its route changes (AirPods coming or going).
    func testARouteChangeStartsTheMicrophoneAgainOrReportsItLost() async throws {
        let format = { AVAudioFormat(standardFormatWithSampleRate: $0, channels: 1)! }
        let input = FakeSpeechInput(format: format(48_000))
        let audio = AudioSessionController()
        let phone = PhoneMicrophone(audio: audio, input: input)
        var losses = 0
        phone.onLost = { losses += 1 }
        try await phone.start { _ in }
        XCTAssertTrue(audio.isActive)
        XCTAssertTrue(input.isRunning)
        input.format = format(24_000)
        input.onConfigurationChange?()
        XCTAssertEqual(input.tapFormats.map(\.sampleRate), [48_000, 24_000])
        XCTAssertEqual(input.starts, 2)
        XCTAssertFalse(input.tappedTwice)
        input.startError = CocoaError(.fileNoSuchFile)
        input.onConfigurationChange?()
        XCTAssertEqual(losses, 1)

        await phone.stop(keepingSession: true)
        XCTAssertTrue(audio.isActive, "held through an interruption")
        await phone.stop(keepingSession: false)
        XCTAssertFalse(audio.isActive)
        XCTAssertFalse(input.isRunning)
        input.onConfigurationChange?()
        XCTAssertEqual(losses, 1, "stopped, it does not start again")
        do {
            try await phone.start { _ in }
            XCTFail("the microphone refused")
        } catch {
            XCTAssertFalse(audio.isActive, "nothing is left holding the session")
        }
    }

    // MARK: A killed app

    func testAKilledAppOffersWhatWasRecorded() async throws {
        for saves in [true, false] {
            saved = []
            await recorder.start().value
            let start = try XCTUnwrap(recorder.startedAt)
            microphone.say(65)
            // Killed: the same files, a new recorder.
            recorder = launch()
            await recorder.recover().value
            XCTAssertEqual(recorder.phase, .recovered)
            XCTAssertEqual(Double(recorder.seconds), 60, accuracy: 1, "at most the open segment is lost")
            XCTAssertNil(recorder.startedAt, "nothing is being recorded now")
            await recorder.start().value
            XCTAssertEqual(recorder.phase, .recovered, "it is answered first")
            if saves {
                await recorder.save().value
                XCTAssertEqual(saved.map(\.startedAt), [start])
                XCTAssertNotNil(saved.first?.endedAt)
                store.discard(saved[0].id)
            } else {
                await recorder.cancel().value
                XCTAssertEqual(saved, [])
                XCTAssertEqual(folders, [])
            }
            XCTAssertEqual(recorder.phase, .idle)
        }
    }

    // MARK: Talking meanwhile

    func testHoldToTalkIsRefusedWhileANoteIsRecorded() async throws {
        let model = AppModel(recordingStore: store, noteMicrophone: Microphone())
        await model.recorder.start().value
        XCTAssertNotNil(model.recordingStartedAt)
        await model.recorder.pause().value
        XCTAssertNotNil(model.recordingStartedAt, "a pause included")

        let (session, _) = try connection()
        let voice = VoiceController(session: session)
        voice.isRecordingNote = true
        voice.pressToTalkBegan(agent: "puck")
        XCTAssertFalse(voice.isListening)
        XCTAssertFalse(voice.isAudioActive)
        XCTAssertTrue(voice.isTalkRefused, "the button says Taking notes")
        voice.beginSystemTalk(agent: "puck")
        XCTAssertFalse(voice.isListening, "nor from the ring")
        voice.isRecordingNote = false
        voice.syncQuiet()
        XCTAssertFalse(voice.isTalkRefused)
        XCTAssertTrue(voice.admitTalk())

        await model.recorder.cancel().value
        XCTAssertNil(model.recordingStartedAt)
    }

    // MARK: To the Mac

    /// A recording saved on the phone, a second or so long.
    private func record() async throws -> StoredRecording {
        await recorder.start().value
        microphone.say(20)
        time += 20
        await recorder.save().value
        return try XCTUnwrap(saved.last)
    }

    private func connection() throws -> (RemoteSession, ScriptedLink) {
        let keychain = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
        let key = try DeviceKeyStore.loadOrCreate(in: keychain)
        addTeardownBlock {
            try? keychain.delete("device-key.ed25519")
            try? keychain.delete("device-key.secure-enclave-p256")
        }
        let link = ScriptedLink()
        let environment = SessionEnvironment(
            now: { 0 }, sleep: { _, _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            random: { $0.upperBound }, wallClock: { 0 })
        let session = RemoteSession(
            configuration: SessionConfiguration(
                deviceID: "phone-1", deviceName: "iPhone", appVersion: "0.1",
                credentials: SSHCredentials(user: "me", privateKey: key.privateKey,
                                            pinnedHostKeys: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"])),
            transport: link, endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]),
            environment: environment, log: .silent)
        return (session, link)
    }

    private func connect(_ session: RemoteSession, _ link: ScriptedLink) async {
        session.start()
        await eventually { link.sentFrames.contains { if case .hello = $0 { true } else { false } } }
        link.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, resumedFrom: nil, dropped: false)))
        link.deliver(.sessionState(SessionState(appRunning: true, session: .ready, notes: true, recordings: true)))
    }

    private func offers(_ link: ScriptedLink) -> [RecordingOffer] {
        link.sentFrames.compactMap { if case .recordingOffer(let offer) = $0 { offer } else { nil } }
    }

    private func parts(_ link: ScriptedLink) -> [Int] {
        link.sentFrames.compactMap { if case .recordingChunk(let chunk) = $0 { chunk.part } else { nil } }
    }

    func testARecordingWaitsForTheMacIsSentAndBecomesItsNoteWithNoSecondCard() async throws {
        let recording = try await record()
        let id = recording.id.name
        let recordings = RecordingsModel(store: store)
        recordings.add(recording)
        XCTAssertEqual(recordings.cards(beside: nil).map(\.id), [id], "a card at once")
        let (session, link) = try connection()
        recordings.attach(session)
        await eventually { recordings.saved.first?.offer != nil }
        XCTAssertEqual(recordings.cards(beside: nil).map(\.status), [.waiting(macIsTooOld: false)])

        await connect(session, link)
        await eventually { self.offers(link).count == 1 }
        XCTAssertGreaterThan(offers(link)[0].parts, 2)
        // It has the first part from before: the phone goes on from the second.
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .receiving, nextPart: 1)))
        await eventually { !self.parts(link).isEmpty }
        XCTAssertEqual(parts(link).first, 1)
        await eventually { if case .sending = recordings.cards(beside: nil).first?.status { true } else { false } }
        XCTAssertTrue(store.hasAudio(recording.id), "kept until the Mac has confirmed the whole file")

        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .received)))
        await eventually { !self.store.hasAudio(recording.id) }
        XCTAssertEqual(recordings.cards(beside: nil).map(\.status), [.queued])
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .transcribing)))
        await eventually { recordings.cards(beside: nil).map(\.status) == [.transcribing] }

        // The Mac's list can come before it says the note is saved.
        let note = NoteEntry(id: "note-1", code: "N20", title: "Meeting transcript",
                             startedAt: "2026-12-27T09:00:00.000Z", durationSeconds: 20, recordingState: .completed)
        link.deliver(.notesState(NotesState(notes: [note])))
        await eventually { session.notes != nil }
        XCTAssertEqual(recordings.cards(beside: session.notes), [], "the note has taken its place")
        XCTAssertEqual(recordings.rowID(of: note), id, "in the same row")
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .saved, noteId: "note-1")))
        await eventually { recordings.saved.isEmpty }
        XCTAssertEqual(recordings.rowID(of: note), id)
        XCTAssertEqual(folders, [])
        session.stop()
    }

    func testAFailureKeepsTheAudioAndRetrySendsItAgain() async throws {
        let recording = try await record()
        let id = recording.id.name
        // Saved, then the app was closed before the Mac was reached.
        let recordings = RecordingsModel(store: store)
        recordings.load()
        let (session, link) = try connection()
        recordings.attach(session)
        await eventually { recordings.saved.first?.offer != nil }
        await connect(session, link)
        await eventually { self.offers(link).count == 1 }
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .refused, error: "No room.")))
        await eventually { recordings.cards(beside: nil).map(\.status) == [.failed("No room.")] }
        XCTAssertEqual(recordings.cards(beside: nil).first?.reason, "No room.")
        XCTAssertTrue(store.hasAudio(recording.id))
        recordings.retry(id)
        await eventually { self.offers(link).count == 2 }
        XCTAssertEqual(offers(link)[1], offers(link)[0], "the same recording, so never a second note")

        // The Mac has the file now but could not make the note.
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .received)))
        await eventually { !self.store.hasAudio(recording.id) }
        link.deliver(.recordingStatus(RecordingStatus(recordingId: id, state: .failed, error: "No model.")))
        await eventually { recordings.cards(beside: nil).map(\.status) == [.failed("No model.")] }
        recordings.retry(id)
        await eventually { self.offers(link).count == 3 }
        XCTAssertEqual(store.all().map(\.isOnMac), [true])
        session.stop()
    }

    /// The app relaunched with recordings an earlier run made ready: `bootstrap`
    /// attaches the Mac's session before it loads them.
    func testARelaunchSendsWhatWasReadyWhicheverComesFirst() async throws {
        let waiting = try store.prepare(try await record())
        let onMac = store.handedOver(try store.prepare(try await record()))
        for loadsFirst in [false, true] {
            let recordings = RecordingsModel(store: store)
            let (session, link) = try connection()
            if loadsFirst { recordings.load() }
            recordings.attach(session)
            if !loadsFirst { recordings.load() }
            await connect(session, link)
            await eventually { self.offers(link).count == 2 }
            XCTAssertEqual(Set(offers(link).map(\.recordingId)), [waiting.id.name, onMac.id.name])
            link.deliver(.recordingStatus(RecordingStatus(recordingId: onMac.id.name, state: .transcribing)))
            await eventually { recordings.cards(beside: nil).contains { $0.id == onMac.id.name && $0.status == .transcribing } }
            link.deliver(.recordingStatus(RecordingStatus(recordingId: waiting.id.name, state: .receiving, nextPart: 0)))
            await eventually { !self.parts(link).isEmpty }
            session.stop()
        }
    }

    /// The storage is full at Save: its end cannot be written.
    func testARecordingWhoseEndCannotBeWrittenIsSavedOnceAndNotOfferedAgain() async throws {
        let recordings = RecordingsModel(store: store)
        recorder.onSaved = { [unowned self] in
            saved.append($0)
            recordings.add($0)
        }
        await recorder.start().value
        microphone.say(65)
        await recorder.pause().value
        let folder = directory.appendingPathComponent(try XCTUnwrap(folders.first))
        let allowWrites = { (allowed: Bool) in
            try FileManager.default.setAttributes([.posixPermissions: allowed ? 0o755 : 0o555], ofItemAtPath: folder.path)
        }
        try allowWrites(false)
        defer { try? allowWrites(true) }
        await recorder.save().value
        // Save looks for others to offer once it is done, and so does every later one.
        await recorder.recover().value
        XCTAssertEqual(recorder.phase, .idle)
        XCTAssertEqual(saved.count, 1)
        XCTAssertNil(store.all().first?.endedAt, "its end is not on disk")
        let id = try XCTUnwrap(saved.first).id
        await eventually { recordings.cards(beside: nil).map(\.status) == [.failed(RecordingsModel.notPrepared)] }
        XCTAssertTrue(store.hasSegments(id), "the audio is kept")

        // Closed before there was room: it is offered, and is not a card as well.
        let next = launch()
        await next.recover().value
        XCTAssertEqual(next.phase, .recovered)
        let relaunched = RecordingsModel(store: store)
        relaunched.load()
        XCTAssertEqual(relaunched.cards(beside: nil), [])

        // There is room again: Retry makes it ready, whole.
        try allowWrites(true)
        recordings.retry(id.name)
        await eventually { recordings.saved.first?.offer != nil }
        XCTAssertEqual(recordings.saved.count, 1)
        XCTAssertEqual(Double(try AVAudioFile(forReading: store.audio(id)).length) / 16_000, 65, accuracy: 0.3)
    }

    func testCardsStayWhateverTheMacSays() {
        let card = RecordingsModel.Card(id: "a", startedAt: time, seconds: 724, status: .waiting(macIsTooOld: false))
        XCTAssertEqual(NotetakerPhase.loading.showing([card], isUnreachable: true).kind, 1)
        XCTAssertEqual(NotetakerPhase.error("No.").showing([card], isUnreachable: false).kind, 1)
        XCTAssertEqual(NotetakerPhase.unsupported.showing([card], isUnreachable: false).kind, 1)
        XCTAssertEqual(NotetakerPhase.loading.showing([card], isUnreachable: false), .loading)
        XCTAssertEqual(NotetakerPhase.error("No.").showing([], isUnreachable: false), .error("No."))
        XCTAssertEqual(card.eyebrow(timeZone: .gmt), "Sun 27 Dec · 12 min")
    }

    func testTheTimeShown() {
        XCTAssertEqual([0, 7, 724, 3_729, 14_400].map(NotetakerDockState.clock), ["0:00", "0:07", "12:04", "1:02:09", "4:00:00"])
    }

    private func eventually(timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met in \(timeout)s", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}
