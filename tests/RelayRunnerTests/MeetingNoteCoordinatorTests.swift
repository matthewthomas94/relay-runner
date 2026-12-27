import Foundation
import XCTest
@testable import relay_runner

final class MeetingNoteCoordinatorTests: XCTestCase {
    func testEventBufferDropsDuplicateSourcesAndPreservesTransitionsAndFailure() async {
        let sourceChanged = expectation(description: "source transition")
        sourceChanged.expectedFulfillmentCount = 6
        let terminalFailure = expectation(description: "terminal failure")
        let issue = MeetingCaptureIssue(
            code: .checkpointFailed,
            sourceID: .microphone,
            message: "Fixture recording failure",
            recoverable: true
        )
        let events = MeetingNoteEventBuffer(
            terminalFailureSink: {
                XCTAssertEqual($0, issue)
                terminalFailure.fulfill()
            },
            sourceStateSink: { sourceChanged.fulfill() }
        )
        for _ in 0..<100 {
            events.append(.source(.microphone, .capturing))
            events.append(.source(.systemAudio, .capturing))
        }
        XCTAssertEqual(events.drain(), [
            .source(.microphone, .capturing), .source(.systemAudio, .capturing),
        ])
        // Draining does not forget source state or turn the next chunk into a change.
        events.append(.source(.microphone, .capturing))
        events.append(.source(.systemAudio, .interrupted))
        events.append(.source(.systemAudio, .interrupted))
        XCTAssertEqual(events.unhealthySources(), [.systemAudio])
        events.append(.source(.systemAudio, .capturing))
        XCTAssertTrue(events.unhealthySources().isEmpty)
        events.append(.source(.microphone, .paused))
        events.append(.source(.microphone, .paused))
        events.append(.source(.microphone, .capturing))
        events.append(.issue(issue))
        events.append(.source(.microphone, .capturing))
        events.append(.state(.failed))
        XCTAssertEqual(events.drain(), [
            .source(.systemAudio, .interrupted), .source(.systemAudio, .capturing),
            .source(.microphone, .paused), .source(.microphone, .capturing),
            .issue(issue), .state(.failed),
        ])
        await fulfillment(of: [sourceChanged, terminalFailure], timeout: 1)
    }

    func testRecorderPresentationUsesExactOwnedLabelsAndNoStaleListeningState() {
        let recording = snapshot(phase: .recording).notchPresentation
        let paused = snapshot(phase: .paused).notchPresentation

        XCTAssertEqual(recording?.status, .listening)
        XCTAssertEqual(recording?.label, "Taking notes")
        XCTAssertEqual(paused?.status, .paused)
        XCTAssertEqual(paused?.label, "Paused")
        XCTAssertEqual(snapshot(phase: .transcribing).notchPresentation?.label, "Transcribing notes")
        XCTAssertEqual(snapshot(phase: .transcribing).notchPresentation?.pinsLabel, true)
        XCTAssertEqual(snapshot(phase: .stopping).notchPresentation?.label, "Saving notes")
        XCTAssertEqual(snapshot(phase: .stopping).notchPresentation?.pinsLabel, true)
        XCTAssertEqual(snapshot(phase: .cancelling).notchPresentation?.label, "Cancelling note")
        XCTAssertEqual(snapshot(phase: .error).notchPresentation?.label, "Note save failed")
        XCTAssertEqual(snapshot(phase: .error).notchPresentation?.status, .notWorking)
        for phase in [
            MeetingNoteCoordinatorPhase.preparing,
            .interrupted,
        ] {
            let presentation = snapshot(phase: phase).notchPresentation
            XCTAssertNotEqual(presentation?.status, .listening)
            XCTAssertNil(presentation?.label)
        }
        XCTAssertNil(snapshot(phase: .saved).notchPresentation)
        XCTAssertEqual(
            MeetingNoteCheckpointPolicy.default.maximumUnfinalizedAudioSecondsPerSource,
            30
        )
        XCTAssertEqual(
            MeetingNoteCheckpointPolicy.default.maximumRecordingSecondsAtTwoSources,
            25_165
        )
        XCTAssertEqual(
            MeetingNoteCheckpointPolicy.default.maximumRecordingSecondsAtOneSource,
            50_331
        )
    }

    /// RR-673: speech is silent from the start, through a pause, until Save or Cancel.
    func testOnlyARecordingOrPausedNoteKeepsRelayQuiet() {
        XCTAssertTrue(MeetingNoteCoordinatorPhase.recording.isRecordingNote)
        XCTAssertTrue(MeetingNoteCoordinatorPhase.paused.isRecordingNote)
        for phase in [MeetingNoteCoordinatorPhase.idle, .preparing, .stopping, .transcribing, .cancelling, .saved,
                      .interrupted, .error] {
            XCTAssertFalse(phase.isRecordingNote, "\(phase)")
        }
        XCTAssertEqual(AppState.noteRecordingMessage(true), #"__NOTE_RECORDING__:{"recording":true}"#)
        XCTAssertEqual(AppState.noteRecordingMessage(false), #"__NOTE_RECORDING__:{"recording":false}"#)
    }

    func testInterruptedSystemSourceShowsDegradedNoteStatusUntilRecovery() {
        let events = MeetingNoteEventBuffer()
        events.append(.source(.systemAudio, .capturing))
        XCTAssertTrue(events.unhealthySources().isEmpty)
        events.append(.source(.systemAudio, .interrupted))
        var recording = snapshot(phase: .recording)
        recording.unhealthySourceIDs = events.unhealthySources()
        XCTAssertEqual(
            recording.notchPresentation?.label,
            "Computer audio interrupted"
        )
        XCTAssertNotEqual(recording.notchPresentation?.status, .listening)
        XCTAssertEqual(recording.notchPresentation?.status, .notWorking)
        events.append(.source(.systemAudio, .capturing))
        recording.unhealthySourceIDs = events.unhealthySources()
        XCTAssertEqual(recording.notchPresentation?.label, "Taking notes")
    }

    func testSourceInterruptionPublishesDegradedStatusForActiveNote() async throws {
        let captures = FakeMeetingNoteCaptureFactory()
        let updates = MeetingNoteSnapshotRecorder()
        let coordinator = makeCoordinator(
            writer: FakeMeetingNoteWriter(),
            store: InMemoryMeetingNoteRecoveryStore(),
            captures: captures,
            snapshotSink: { updates.append($0) }
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        await capture.emitSource(.systemAudio, state: .interrupted)
        for _ in 0..<200 {
            if updates.snapshots.last?.captureStatusMessage ==
                "Computer audio interrupted" { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(
            updates.snapshots.last?.notchPresentation?.label,
            "Computer audio interrupted"
        )

        await capture.emitSource(.systemAudio, state: .capturing)
        for _ in 0..<200 {
            if updates.snapshots.last?.notchPresentation?.label == "Taking notes" { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(updates.snapshots.last?.notchPresentation?.label, "Taking notes")
        _ = try await coordinator.stop()
    }

    func testStopDrainsFinalTailPreservesUTF8AndGenuineRepeatedSpeech() async throws {
        let writer = FakeMeetingNoteWriter(syncState: "pending")
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "microphone-E0-S0", start: 0, text: "Same words — café", final: true),
            revision(id: "microphone-E0-S10", start: 1_000, text: "Same words — café", final: true),
        ])
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )

        let started = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let saved = try await coordinator.stop()
        let repeated = try await coordinator.stop()

        XCTAssertEqual(started.phase, .recording)
        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(saved.noteID, "RR-N1")
        XCTAssertEqual(saved.durableSegmentCount, 2)
        XCTAssertEqual(saved.syncState, "pending")
        XCTAssertEqual(repeated, saved)
        let updates = await writer.updates
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates[0].update.recordingState, .completed)
        XCTAssertEqual(updates[0].update.checkpointReason, .complete)
        XCTAssertEqual(
            updates[0].update.segments.map(\.text),
            ["Same words — café", "Same words — café"]
        )
        XCTAssertNotNil(updates[0].update.captureEndedAt)
        let capture = try XCTUnwrap(captures.latest())
        let stopCount = await capture.stopCount
        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(transcriber.callCount, 1)
        XCTAssertTrue(storeIsEmpty)
    }

    func testFirstStopRetriesTransientFinalTranscriptionAndClearsRecovery() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = DurableMeetingNoteCaptureFactory(batchFailureCount: 1)
        let coordinator = makeDurableCoordinator(
            writer: writer,
            store: store,
            captures: captures
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )

        let saved = try await coordinator.stop()
        let updates = await writer.updates
        let storeIsEmpty = await store.isEmpty
        let capture = try XCTUnwrap(captures.firstCapture)

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(capture.stopCount, 1)
        XCTAssertEqual(captures.liveTranscriber.prepareCount, 0)
        XCTAssertEqual(captures.liveTranscriber.attemptCount, 0)
        XCTAssertEqual(captures.batchTranscriber.prepareCount, 1)
        XCTAssertEqual(captures.batchTranscriber.attemptCount, 2)
        XCTAssertEqual(updates.map(\.update.recordingState), [.completed])
        XCTAssertEqual(updates.first?.update.segments.map(\.text), ["recovered tail"])
        XCTAssertTrue(storeIsEmpty)
    }

    func testFailedFinalSaveKeepsRecoveryAndRetryUsesSameRequestID() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "system-E0-S0", start: 0, text: "durable tail", final: true),
        ])
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        try await XCTUnwrap(captures.latest()).emitAudio(sampleCount: 1_600)
        await writer.failNextUpdate()

        do {
            _ = try await coordinator.stop()
            XCTFail("expected the local artifact save to block completion")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("saved locally"))
        }

        let failed = await coordinator.snapshot()
        let offers = try await coordinator.recoveryOffers()
        let failedAttempts = await writer.attemptedRequestIDs
        let recordedSegments = await store.recordedSegmentCount(sessionID: try XCTUnwrap(offers.first?.sessionID))
        XCTAssertEqual(failed.phase, .error)
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(failedAttempts.count, 1)
        XCTAssertEqual(recordedSegments, 1, "a failed save keeps the recording")

        let recovered = try await coordinator.resolveRecovery(
            sessionID: try XCTUnwrap(offers.first?.sessionID),
            projectScopeToken: "scope-original",
            resolution: .finalize
        )

        let attempted = await writer.attemptedRequestIDs
        XCTAssertGreaterThanOrEqual(attempted.count, 2)
        XCTAssertEqual(attempted[0], attempted[1])
        XCTAssertEqual(recovered.phase, .saved)
        let storeIsEmpty = await store.isEmpty
        XCTAssertTrue(storeIsEmpty)
    }

    func testStopDrainsFailedPauseCheckpointBeforePublishingCompletion() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        await writer.failNextUpdate()

        await coordinator.setPaused(true)
        let failedPause = await coordinator.snapshot()
        XCTAssertEqual(failedPause.phase, .error)

        let saved = try await coordinator.stop()
        let attempts = await writer.attemptedRequestIDs
        let updates = await writer.updates
        let storeIsEmpty = await store.isEmpty

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(attempts.count, 3)
        XCTAssertEqual(attempts[0], attempts[1])
        XCTAssertNotEqual(attempts[1], attempts[2])
        XCTAssertEqual(updates.map(\.update.recordingState), [.paused, .completed])
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.pause, .complete])
        XCTAssertNil(updates[0].update.captureEndedAt)
        XCTAssertNotNil(updates[1].update.captureEndedAt)
        XCTAssertTrue(storeIsEmpty)
    }

    func testFailedResumeCheckpointStopsCaptureBeforeDiscardingRecovery() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        let firstCapture = try XCTUnwrap(captures.latest())
        await writer.failNextUpdate()

        await coordinator.setPaused(false)

        let failed = await coordinator.snapshot()
        let offers = try await coordinator.recoveryOffers()
        let firstStopCount = await firstCapture.stopCount
        let firstIsRecording = await firstCapture.isRecording
        XCTAssertEqual(failed.phase, .error)
        XCTAssertEqual(firstStopCount, 1)
        XCTAssertFalse(firstIsRecording)
        XCTAssertEqual(offers.count, 1)

        let recovered = try await coordinator.resolveRecovery(
            sessionID: try XCTUnwrap(offers.first?.sessionID),
            projectScopeToken: "scope-original",
            resolution: .discardIncompleteTail
        )
        XCTAssertEqual(recovered.phase, .saved)
        XCTAssertEqual(captures.count, 1)

        let restarted = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let secondCapture = try XCTUnwrap(captures.latest())
        let firstStillRecording = await firstCapture.isRecording
        let secondIsRecording = await secondCapture.isRecording
        XCTAssertEqual(restarted.phase, .recording)
        XCTAssertEqual(captures.count, 2)
        XCTAssertFalse(firstStillRecording)
        XCTAssertTrue(secondIsRecording)
    }

    func testCancelDiscardsRecordingAndPausedNotesWithoutTranscribingOrSaving() async throws {
        for paused in [false, true] {
            let writer = FakeMeetingNoteWriter()
            let store = InMemoryMeetingNoteRecoveryStore()
            let captures = FakeMeetingNoteCaptureFactory()
            let transcriber = FakeMeetingRecordingTranscriber()
            let coordinator = makeCoordinator(
                writer: writer, store: store, captures: captures, recordingTranscriber: transcriber
            )
            let started = try await coordinator.start(
                project: project, projectScopeToken: "scope-original", initiallyPaused: false
            )
            let capture = try XCTUnwrap(captures.latest())
            try await capture.emitAudio(sampleCount: 1_600)
            if paused { await coordinator.setPaused(true) }
            let cancelled = try await coordinator.cancel()
            let ingressClosed = await capture.ingressClosed
            let stopCount = await capture.stopCount
            let updates = await writer.updates
            let identities = await writer.cancelledIdentities
            let storeIsEmpty = await store.isEmpty

            XCTAssertEqual(cancelled.phase, .idle)
            XCTAssertFalse(cancelled.phase.ownsForeground)
            XCTAssertNil(cancelled.noteID)
            XCTAssertTrue(ingressClosed)
            XCTAssertEqual(stopCount, 0, "Cancel does not finalize the producer for transcription")
            XCTAssertEqual(transcriber.callCount, 0)
            XCTAssertFalse(updates.contains { $0.update.recordingState == .completed })
            XCTAssertEqual(identities.map(\.noteID), [started.noteID])
            XCTAssertEqual(identities.map(\.artifactID), ["note-artifact-1"])
            XCTAssertTrue(storeIsEmpty, "Cancel removes the journal and compressed audio")
            let restarted = try await coordinator.start(
                project: project, projectScopeToken: "scope-original", initiallyPaused: false
            )
            XCTAssertEqual(restarted.phase, .recording)
            _ = try await coordinator.cancel()
        }
    }

    func testCancelClosesIngressAndWaitsForInFlightPauseCheckpointBeforeDeleting() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber()
        let coordinator = makeCoordinator(
            writer: writer, store: store, captures: captures, recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project, projectScopeToken: "scope-original", initiallyPaused: true
        )
        await writer.suspendNextUpdate()
        let resumeTask = Task { await coordinator.setPaused(false) }
        await writer.waitForSuspendedUpdate()
        let cancelTask = Task { try await coordinator.cancel() }
        let capture = try XCTUnwrap(captures.latest())
        for _ in 0..<200 {
            if await capture.ingressClosed,
               try await store.loadAll().first?.phase == .cancelling { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let ingressClosed = await capture.ingressClosed
        let persistedPhase = try await store.loadAll().first?.phase
        let pending = await coordinator.snapshot()
        let deletionsWhileWriting = await writer.cancelledIdentities
        XCTAssertTrue(ingressClosed)
        XCTAssertEqual(pending.phase, .cancelling)
        XCTAssertEqual(persistedPhase, .cancelling)
        XCTAssertTrue(deletionsWhileWriting.isEmpty)

        await writer.resumeSuspendedUpdate()
        await resumeTask.value
        let cancelled = try await cancelTask.value
        let updates = await writer.updates
        let identities = await writer.cancelledIdentities
        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(cancelled.phase, .idle)
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.resume])
        XCTAssertEqual(identities.count, 1)
        XCTAssertEqual(transcriber.callCount, 0)
        XCTAssertTrue(storeIsEmpty, "The late checkpoint cannot recreate the cancelled journal")
    }

    func testFailedCancelCanRetryButCannotSaveOrTranscribe() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber()
        let coordinator = makeCoordinator(
            writer: writer, store: store, captures: captures, recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project, projectScopeToken: "scope-original", initiallyPaused: false
        )
        await writer.failNextCancel()
        do {
            _ = try await coordinator.cancel()
            XCTFail("Expected cancellation failure")
        } catch { XCTAssertEqual(error as? FakeMeetingNoteError, .injectedSaveFailure) }
        let failed = await coordinator.snapshot()
        XCTAssertEqual(failed.phase, .cancelling)
        XCTAssertEqual(failed.notchPresentation?.label, "Note cancellation failed")
        do {
            _ = try await coordinator.stop()
            XCTFail("A cancelled note must not become a save")
        } catch { XCTAssertEqual(error as? MeetingNoteCoordinatorError, .foregroundBusy) }

        let cancelled = try await coordinator.cancel()
        let requests = await writer.cancelRequestIDs
        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(cancelled.phase, .idle)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(Set(requests).count, 1)
        XCTAssertEqual(transcriber.callCount, 0)
        XCTAssertTrue(storeIsEmpty)
    }

    func testRelaunchRetainsCancellationIntentAndNeverRecoversAudioForTranscription() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber()
        let coordinator = makeCoordinator(
            writer: writer, store: store, captures: captures, recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project, projectScopeToken: "scope-original", initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        try await capture.emitAudio(sampleCount: 1_600)
        await writer.failNextCancel()
        _ = try? await coordinator.cancel()
        let relaunched = makeCoordinator(
            writer: writer, store: store, captures: captures, recordingTranscriber: transcriber
        )
        let offers = try await relaunched.recoveryOffers()
        let offer = try XCTUnwrap(offers.first)
        XCTAssertEqual(offer.phase, .cancelling)
        XCTAssertFalse(offer.requiresTranscriptionModelChoice)
        // Even an old Finalize action cannot override the persisted cancel intent.
        let cancelled = try await relaunched.resolveRecovery(
            sessionID: offer.sessionID, projectScopeToken: "scope-original", resolution: .finalize
        )
        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(cancelled.phase, .idle)
        XCTAssertEqual(captures.count, 1)
        XCTAssertEqual(transcriber.callCount, 0)
        XCTAssertTrue(storeIsEmpty)
    }

    func testStopSerializesCompletionAfterInFlightPauseCheckpoint() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        await writer.suspendNextUpdate()

        let pauseTask = Task { await coordinator.setPaused(true) }
        await writer.waitForSuspendedUpdate()
        let stopTask = Task { try await coordinator.stop() }
        for _ in 0..<200 {
            if await coordinator.snapshot().phase == .stopping { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        let attemptsWhilePauseIsSuspended = await writer.attemptedRequestIDs
        let stopping = await coordinator.snapshot()
        XCTAssertEqual(stopping.phase, .stopping)
        XCTAssertEqual(attemptsWhilePauseIsSuspended.count, 1)
        let capture = try XCTUnwrap(captures.latest())
        let ingressClosed = await capture.ingressClosed
        XCTAssertTrue(ingressClosed)

        await writer.resumeSuspendedUpdate()
        await pauseTask.value
        let saved = try await stopTask.value
        let updates = await writer.updates
        let storeIsEmpty = await store.isEmpty

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(updates.map(\.update.recordingState), [.paused, .completed])
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.pause, .complete])
        XCTAssertNotEqual(updates[0].requestID, updates[1].requestID)
        XCTAssertNil(updates[0].update.captureEndedAt)
        XCTAssertNotNil(updates[1].update.captureEndedAt)
        XCTAssertTrue(storeIsEmpty)
    }

    func testStopClosesRecordingIngressBeforeHeldResumeWriterFinishes() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        await writer.suspendNextUpdate()
        let resumeTask = Task { await coordinator.setPaused(false) }
        await writer.waitForSuspendedUpdate()
        let capture = try XCTUnwrap(captures.latest())
        let recordingBeforeStop = await capture.isRecording
        XCTAssertTrue(recordingBeforeStop)

        let stopTask = Task { try await coordinator.stop() }
        for _ in 0..<200 {
            if await coordinator.snapshot().phase == .stopping { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let ingressClosedDuringWriter = await capture.ingressClosed
        XCTAssertTrue(ingressClosedDuringWriter)
        let stopping = await coordinator.snapshot()
        XCTAssertEqual(stopping.notchPresentation?.label, "Saving notes")

        await writer.resumeSuspendedUpdate()
        await resumeTask.value
        let saved = try await stopTask.value
        XCTAssertEqual(saved.phase, .saved)
        let updates = await writer.updates
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.resume, .complete])
    }

    func testRealStoreLoadsLegacyFloat32AudioAndExcludesRecordingFromBackup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-legacy-\(UUID().uuidString)", isDirectory: true)
        let store = MeetingNoteRecoveryStore(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = "legacy-float32"
        let descriptor = audioDescriptor(chunkID: "microphone-E0-A704")
        let timestamp = "2026-09-21T00:00:00Z"
        let journal = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-legacy-float32",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .interrupted,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                acceptedChunkCount: 1,
                pendingAudio: [descriptor]
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(journal)
        try writeLegacyFloat32Audio(root: root, sessionID: sessionID, chunkID: descriptor.chunkID, samples: [1, 2])

        let relaunchedStore = MeetingNoteRecoveryStore(root: root)
        let recovered = try await relaunchedStore.loadAudio(
            sessionID: sessionID,
            descriptors: [descriptor]
        )
        XCTAssertEqual(recovered.first?.samples, [1, 2])
        let recording = try await relaunchedStore.recordingDirectory(sessionID: sessionID)
        let values = try recording.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        try await relaunchedStore.removeSession(sessionID: sessionID)
        do {
            _ = try await relaunchedStore.loadAudio(sessionID: sessionID, descriptors: [descriptor])
            XCTFail("removing the session should delete legacy audio")
        } catch let error as MeetingNoteRecoveryStoreError {
            XCTAssertEqual(error, .missingAudio(descriptor.chunkID))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: recording.path))
    }

    func testStaleJournalSaveCannotRestoreFinalizedAudioDescriptor() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-cursor-\(UUID().uuidString)", isDirectory: true)
        let store = MeetingNoteRecoveryStore(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = "finalized-cursor"
        let descriptor = audioDescriptor(chunkID: "microphone-E0-A704")
        let timestamp = "2026-09-21T00:00:00Z"
        let stale = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-finalized-cursor",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .recording,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                acceptedChunkCount: 1,
                pendingAudio: [descriptor]
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(stale)
        try await store.saveProducerCheckpoint(
            sessionID: sessionID,
            checkpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                acceptedChunkCount: 1
            )
        )
        try await store.save(stale)

        let restored = try await store.load(sessionID: sessionID)
        XCTAssertTrue(restored?.producerCheckpoint?.pendingAudio.isEmpty == true)
    }

    func testCrashBeforeEventDrainRecoversFinalTextThroughHeldWriter() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-revision-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingNoteRecoveryStore(root: root)
        let writer = FakeMeetingNoteWriter()
        let repeated = [
            revision(id: "microphone-E0-S0", start: 0, text: "Repeat this sentence", final: true),
            revision(id: "microphone-E0-S10", start: 1_000, text: "Repeat this sentence", final: true),
            revision(id: "microphone-E0-S20", start: 2_000, text: "quiet harbor sunset", final: true),
        ]
        var checkpoint = producerCheckpoint(
            sessionID: "crash-before-drain",
            state: .recording,
            acceptedChunkCount: 3
        )
        checkpoint.durableRevisions = repeated
        let timestamp = "2026-09-21T00:00:00Z"
        let journal = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: "crash-before-drain",
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-crash-before-drain",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .interrupted,
            producerCheckpoint: checkpoint,
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(journal)
        let reloadedStore = MeetingNoteRecoveryStore(root: root)
        let beforeRecovery = try await reloadedStore.load(sessionID: journal.sessionID)
        XCTAssertTrue(beforeRecovery?.revisions.isEmpty == true)
        XCTAssertTrue(beforeRecovery?.producerCheckpoint?.pendingAudio.isEmpty == true)

        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: reloadedStore,
            now: { "2026-09-21T00:00:01Z" },
            recordingTranscriber: FakeMeetingRecordingTranscriber()
        ) { sessionID, acceptedAudio, _, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                eventSink: events
            )
        }
        await writer.suspendNextUpdate()
        let recovery = Task {
            try await coordinator.resolveRecovery(
                sessionID: journal.sessionID,
                projectScopeToken: "scope-original",
                resolution: .finalize
            )
        }
        await writer.waitForSuspendedUpdate()
        let held = try await reloadedStore.load(sessionID: journal.sessionID)
        XCTAssertEqual(held?.pendingUpdate?.update.segments.map(\.text), repeated.map(\.text))
        XCTAssertEqual(held?.pendingUpdate?.update.segments.map(\.segmentID), repeated.map(\.segmentID))
        await writer.resumeSuspendedUpdate()
        let saved = try await recovery.value
        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(saved.noteID, "RR-N1")
        let updates = await writer.updates
        XCTAssertEqual(updates.count, 1)
        let removed = try await reloadedStore.load(sessionID: journal.sessionID)
        XCTAssertNil(removed)
    }

    func testAcknowledgedRevisionTextLeavesProducerCheckpoint() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-ack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingNoteRecoveryStore(root: root)
        let final = revision(
            id: "microphone-E0-S0",
            start: 0,
            text: "Repeat this sentence",
            final: true
        )
        var checkpoint = producerCheckpoint(sessionID: "ack-revision", state: .recording)
        checkpoint.durableRevisions = [final]
        let timestamp = "2026-09-21T00:00:00Z"
        var journal = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: "ack-revision",
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-ack-revision",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .recording,
            producerCheckpoint: checkpoint,
            revisions: [final],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(journal)
        journal.canonicalSegments = [final.projectNoteSegment(capturedAt: timestamp)]
        try await store.save(journal)

        let acknowledged = try await store.load(sessionID: journal.sessionID)
        XCTAssertEqual(acknowledged?.revisions, [final])
        XCTAssertEqual(acknowledged?.producerCheckpoint?.durableRevisions, [])
    }

    func testOptionTogglesUseDesiredStateDuringHeldPersistence() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        await writer.suspendNextUpdate()

        let first = Task { await coordinator.togglePause() }
        await writer.waitForSuspendedUpdate()
        let second = Task { await coordinator.togglePause() }
        let resumedPromptly = await waitForCaptureCounts(capture, pauseCount: 1, resumeCount: 1)
        XCTAssertTrue(resumedPromptly)
        let third = Task { await coordinator.togglePause() }
        let repausedPromptly = await waitForCaptureCounts(capture, pauseCount: 2, resumeCount: 1)
        XCTAssertTrue(repausedPromptly)
        let phase = await coordinator.snapshot().phase
        XCTAssertEqual(phase, .paused)

        await writer.resumeSuspendedUpdate()
        await first.value
        await second.value
        await third.value
        let updates = await writer.updates
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.pause, .resume, .pause])
        let finalPhase = await coordinator.snapshot().phase
        XCTAssertEqual(finalPhase, .paused)
    }

    func testHeldPauseWriterDoesNotDelaySubsequentResumeAndPauseGates() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let snapshots = MeetingNoteSnapshotRecorder()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            snapshotSink: { snapshots.append($0) }
        )
        let started = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        await writer.suspendNextUpdate()

        let pauseTask = Task { await coordinator.setPaused(true) }
        await writer.waitForSuspendedUpdate()

        let paused = await coordinator.snapshot()
        let captureIsRecording = await capture.isRecording
        let committedWhileDelayed = await writer.updates
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertEqual(paused.noteID, started.noteID)
        XCTAssertFalse(captureIsRecording)
        XCTAssertTrue(snapshots.snapshots.contains { $0.phase == .paused })
        XCTAssertTrue(committedWhileDelayed.isEmpty)

        let resumeTask = Task { await coordinator.setPaused(false) }
        let resumedPromptly = await waitForCaptureCounts(
            capture,
            pauseCount: 1,
            resumeCount: 1
        )
        let pauseAgainTask = Task { await coordinator.setPaused(true) }
        let repausedPromptly = await waitForCaptureCounts(
            capture,
            pauseCount: 2,
            resumeCount: 1
        )
        let finalWhileDelayed = await coordinator.snapshot()

        await writer.resumeSuspendedUpdate()
        await pauseTask.value
        await resumeTask.value
        await pauseAgainTask.value

        let final = await coordinator.snapshot()
        let updates = await writer.updates
        let pauseCount = await capture.pauseCount
        let resumeCount = await capture.resumeCount
        XCTAssertTrue(resumedPromptly)
        XCTAssertTrue(repausedPromptly)
        XCTAssertEqual(finalWhileDelayed.phase, .paused)
        XCTAssertEqual(final.phase, .paused)
        XCTAssertEqual(final.noteID, started.noteID)
        XCTAssertEqual(pauseCount, 2)
        XCTAssertEqual(resumeCount, 1)
        XCTAssertEqual(
            updates.map(\.update.checkpointReason),
            [.pause, .resume, .pause]
        )
        XCTAssertEqual(
            updates.map(\.update.recordingState),
            [.paused, .recording, .paused]
        )
        XCTAssertEqual(
            snapshots.snapshots.map(\.phase),
            [.paused, .recording, .paused]
        )
    }

    func testPauseDoesNotPublishBeforeCaptureAcknowledgement() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let snapshots = MeetingNoteSnapshotRecorder()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            snapshotSink: { snapshots.append($0) }
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        await capture.suspendNextPause()

        let pauseTask = Task { await coordinator.setPaused(true) }
        await capture.waitForSuspendedPause()

        let beforeAcknowledgement = await coordinator.snapshot()
        XCTAssertEqual(beforeAcknowledgement.phase, .recording)
        XCTAssertFalse(snapshots.snapshots.contains { $0.phase == .paused })

        await capture.resumeSuspendedPause()
        await pauseTask.value

        let paused = await coordinator.snapshot()
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertEqual(snapshots.snapshots.map(\.phase), [.paused])
    }

    func testHeldResumeWriterDoesNotDelaySubsequentPauseGate() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let snapshots = MeetingNoteSnapshotRecorder()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            snapshotSink: { snapshots.append($0) }
        )
        let started = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        let capture = try XCTUnwrap(captures.latest())
        await writer.suspendNextUpdate()

        let resumeTask = Task { await coordinator.setPaused(false) }
        await writer.waitForSuspendedUpdate()

        let resumed = await coordinator.snapshot()
        let captureIsRecording = await capture.isRecording
        let committedWhileDelayed = await writer.updates
        XCTAssertEqual(resumed.phase, .recording)
        XCTAssertEqual(resumed.noteID, started.noteID)
        XCTAssertTrue(captureIsRecording)
        XCTAssertTrue(snapshots.snapshots.contains { $0.phase == .recording })
        XCTAssertTrue(committedWhileDelayed.isEmpty)

        let pauseTask = Task { await coordinator.setPaused(true) }
        let pausedPromptly = await waitForCaptureCounts(
            capture,
            pauseCount: 1,
            resumeCount: 1
        )
        let pausedWhileDelayed = await coordinator.snapshot()

        await writer.resumeSuspendedUpdate()
        await resumeTask.value
        await pauseTask.value
        let updates = await writer.updates
        let final = await coordinator.snapshot()
        XCTAssertTrue(pausedPromptly)
        XCTAssertEqual(pausedWhileDelayed.phase, .paused)
        XCTAssertEqual(final.phase, .paused)
        XCTAssertEqual(final.noteID, started.noteID)
        XCTAssertEqual(updates.map(\.update.checkpointReason), [.resume, .pause])
        XCTAssertEqual(updates.map(\.update.recordingState), [.recording, .paused])
        XCTAssertEqual(snapshots.snapshots.map(\.phase), [.recording, .paused])
    }

    func testRemoteSyncFailureDoesNotBlockCompletedLocalSave() async throws {
        let writer = FakeMeetingNoteWriter(syncState: "failure")
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )

        let saved = try await coordinator.stop()
        let storeIsEmpty = await store.isEmpty

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(saved.syncState, "failure")
        XCTAssertTrue(storeIsEmpty)
    }

    func testBenignSameProjectScopeRefreshRenewsOnceAcrossLiveCheckpoints() async throws {
        let writer = ScopeAwareMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let refreshes = ScopeRefreshRecorder()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            scopeTokenRefresher: { project in
                refreshes.record(project)
                return "scope-refreshed"
            },
            recordingTranscriber: FakeMeetingRecordingTranscriber(revisions: [
                revision(id: "microphone-E0-S0", start: 0, text: "saved once", final: true),
            ])
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        await writer.invalidateOriginalScope()

        await coordinator.setPaused(true)
        let paused = await coordinator.snapshot()
        XCTAssertEqual(paused.phase, .paused)
        await coordinator.setPaused(false)
        let resumed = await coordinator.snapshot()
        XCTAssertEqual(resumed.phase, .recording)
        let saved = try await coordinator.stop()
        XCTAssertEqual(saved.phase, .saved)

        let attempts = await writer.attemptedRequestIDs
        let tokens = await writer.attemptedScopeTokens
        let updates = await writer.updates
        XCTAssertEqual(refreshes.projects, [project])
        XCTAssertEqual(tokens, [
            "scope-original",
            "scope-refreshed",
            "scope-refreshed",
            "scope-refreshed",
        ])
        XCTAssertEqual(attempts[0], attempts[1], "scope retry must preserve the request ID")
        XCTAssertEqual(
            updates.map(\.update.checkpointReason),
            [.pause, .resume, .complete]
        )
        XCTAssertEqual(
            updates.map(\.update.recordingState),
            [.paused, .recording, .completed]
        )
        let savedTexts = await writer.savedSegments.map(\.text)
        XCTAssertEqual(savedTexts, ["saved once"])
    }

    func testRecoveryRenewsStaleScopeAndReconcilesLostCommittedResponseExactlyOnce() async throws {
        let writer = ScopeAwareMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let refreshes = ScopeRefreshRecorder()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            scopeTokenRefresher: { project in
                refreshes.record(project)
                return "scope-refreshed"
            },
            recordingTranscriber: FakeMeetingRecordingTranscriber(revisions: [
                revision(id: "microphone-E0-S0", start: 0, text: "committed tail", final: true),
            ])
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        await writer.loseNextCommittedUpdateResponse()

        do {
            _ = try await coordinator.stop()
            XCTFail("expected the committed response to be lost")
        } catch {
            let failed = await coordinator.snapshot()
            XCTAssertEqual(failed.phase, .error)
        }
        let offers = try await coordinator.recoveryOffers()
        let offer = try XCTUnwrap(offers.first)
        await writer.invalidateOriginalScope()

        let recovered = try await coordinator.resolveRecovery(
            sessionID: offer.sessionID,
            projectScopeToken: "scope-original",
            resolution: .finalize
        )

        let attempts = await writer.attemptedRequestIDs
        let tokens = await writer.attemptedScopeTokens
        XCTAssertEqual(recovered.phase, .saved)
        XCTAssertEqual(Set(attempts).count, 1, "recovery must reuse the pending request ID")
        XCTAssertEqual(tokens, ["scope-original", "scope-original", "scope-refreshed"])
        XCTAssertEqual(refreshes.projects, [project])
        let committedUpdateCount = await writer.updates.count
        let recoveredTexts = await writer.savedSegments.map(\.text)
        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(committedUpdateCount, 1, "the committed checkpoint stays exactly once")
        XCTAssertEqual(recoveredTexts, ["committed tail"])
        XCTAssertTrue(storeIsEmpty)
        XCTAssertEqual(captures.count, 1, "completed recovery must not create a second capture owner")
    }

    @MainActor
    func testNoteToWorkBlocksOnFailedFinalASRAndRecoveryWritesTailExactlyOnce() async throws {
        for pauseBeforeSwitch in [false, true] {
            let writer = FakeMeetingNoteWriter()
            let store = InMemoryMeetingNoteRecoveryStore()
            // Both attempts of the first Stop fail; recovery's batch succeeds.
            let captures = DurableMeetingNoteCaptureFactory(batchFailureCount: 2)
            let coordinator = makeDurableCoordinator(
                writer: writer,
                store: store,
                captures: captures
            )
            let started = try await coordinator.start(
                project: project,
                projectScopeToken: "scope-original",
                initiallyPaused: false
            )
            let originalNoteID = try XCTUnwrap(started.noteID)
            if pauseBeforeSwitch {
                await coordinator.setPaused(true)
                let paused = await coordinator.snapshot()
                XCTAssertEqual(paused.phase, .paused)
            }

            var launchCount = 0
            do {
                _ = try await AppState.finalizeMeetingNoteBeforeWorkSession(
                    coordinator: coordinator
                ) { _ in
                    launchCount += 1
                    return true
                }
                XCTFail("unresolved accepted audio must block the work session")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Local transcription failed"))
            }

            let failed = await coordinator.snapshot()
            let offers = try await coordinator.recoveryOffers()
            let firstCapture = try XCTUnwrap(captures.firstCapture)
            let failedUpdates = await writer.updates
            XCTAssertEqual(failed.phase, .error)
            XCTAssertEqual(failed.noteID, originalNoteID)
            XCTAssertEqual(failed.project, project)
            XCTAssertEqual(offers.count, 1)
            XCTAssertEqual(offers.first?.noteID, originalNoteID)
            XCTAssertEqual(offers.first?.project, project)
            XCTAssertEqual(offers.first?.pendingAudioChunkCount, 1)
            XCTAssertEqual(firstCapture.stopCount, 1)
            XCTAssertFalse(firstCapture.isRunning)
            XCTAssertEqual(launchCount, 0)
            XCTAssertFalse(failedUpdates.contains { $0.update.recordingState == .completed })

            let recovered = try await coordinator.resolveRecovery(
                sessionID: try XCTUnwrap(offers.first?.sessionID),
                projectScopeToken: "scope-original",
                resolution: .finalize
            )
            let repeated = try await coordinator.stop()
            let completed = await writer.updates.filter {
                $0.update.recordingState == .completed
            }
            let repositories = await writer.repositories
            let storeIsEmpty = await store.isEmpty

            XCTAssertEqual(recovered.phase, .saved)
            XCTAssertEqual(recovered.noteID, originalNoteID)
            XCTAssertEqual(recovered.project, project)
            XCTAssertEqual(repeated, recovered)
            XCTAssertEqual(completed.count, 1)
            XCTAssertEqual(completed.first?.update.segments.map(\.text), ["recovered tail"])
            XCTAssertTrue(repositories.allSatisfy { $0 == project.repositoryPath })
            XCTAssertTrue(storeIsEmpty)
        }
    }

    @MainActor
    func testNoteToWorkLaunchesAfterLocalSaveWhenRemoteSyncRemainsPending() async throws {
        for initiallyPaused in [false, true] {
            let writer = FakeMeetingNoteWriter(syncState: "pending")
            let store = InMemoryMeetingNoteRecoveryStore()
            let captures = FakeMeetingNoteCaptureFactory()
            let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
            _ = try await coordinator.start(
                project: project,
                projectScopeToken: "scope-original",
                initiallyPaused: initiallyPaused
            )
            var launchedDestination: String?

            let launched = try await AppState.finalizeMeetingNoteBeforeWorkSession(
                coordinator: coordinator
            ) { saved in
                XCTAssertEqual(saved.phase, .saved)
                XCTAssertEqual(saved.syncState, "pending")
                launchedDestination = "/tmp/destination-project"
                return true
            }

            let repositories = await writer.repositories
            XCTAssertTrue(launched)
            XCTAssertEqual(launchedDestination, "/tmp/destination-project")
            XCTAssertTrue(repositories.allSatisfy { $0 == project.repositoryPath })
        }
    }

    func testRecoverPausedKeepsLegacyAudioAndStopTranscribesBeforeAndAfter() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "microphone-E0-S0", start: 0, text: "recovered tail", final: true),
        ])
        let sessionID = "interrupted-session"
        let descriptor = audioDescriptor(chunkID: "chunk-1")
        let identity = noteIdentity()
        let timestamp = "2026-09-21T00:00:00Z"
        let create = RelayProjectNoteCreateRequest(
            requestID: "note-create-\(sessionID)",
            createdAt: timestamp,
            captureStartedAt: timestamp,
            capturedAt: timestamp,
            recordingState: .recording,
            checkpointReason: .checkpoint,
            segments: [],
            captureEndedAt: nil,
            provider: "codex"
        )
        let checkpoint = producerCheckpoint(
            sessionID: sessionID,
            state: .recording,
            pendingAudio: [descriptor]
        )
        try await store.save(MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: create,
            identity: identity,
            phase: .interrupted,
            producerCheckpoint: checkpoint,
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        ))
        await store.persistAudio(
            sessionID: sessionID,
            audio: MeetingAcceptedAudio(descriptor: descriptor, samples: [0.1, 0.2])
        )
        await writer.seed(identity: identity, segments: [])
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )

        let recovered = try await coordinator.resolveRecovery(
            sessionID: sessionID,
            projectScopeToken: "scope-original",
            resolution: .recoverPaused
        )
        let capture = try XCTUnwrap(captures.latest())
        let startInitiallyPaused = await capture.startInitiallyPaused
        let startCount = await capture.startCount
        let resumeCount = await capture.resumeCount
        let recoveryUpdates = await writer.updates

        XCTAssertEqual(recovered.phase, .paused)
        XCTAssertEqual(startInitiallyPaused, true)
        XCTAssertEqual(startCount, 1)
        XCTAssertEqual(resumeCount, 0)
        XCTAssertEqual(transcriber.callCount, 0, "recovering paused must not transcribe")
        XCTAssertEqual(recoveryUpdates.map(\.update.checkpointReason), [.pause])
        XCTAssertTrue(recoveryUpdates.allSatisfy { $0.update.segments.isEmpty })

        let resumed = try await coordinator.resumeRecoveredCapture()
        let resumedCount = await capture.resumeCount
        XCTAssertEqual(resumed.phase, .recording)
        XCTAssertEqual(resumedCount, 1)
        try await capture.emitAudio(sampleCount: 1_600)
        let saved = try await coordinator.stop()
        let completed = await writer.updates.last
        let storeIsEmpty = await store.isEmpty

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(transcriber.callCount, 1)
        XCTAssertEqual(transcriber.readChunkIDs.first, "chunk-1")
        XCTAssertEqual(transcriber.readChunkIDs.count, 2, "Stop reads audio from before and after recovery")
        XCTAssertEqual(completed?.update.recordingState, .completed)
        XCTAssertEqual(completed?.update.segments.map(\.text), ["recovered tail"])
        XCTAssertTrue(storeIsEmpty)
    }

    func testFinalizeTranscribesLegacyFloat32JournalFromDisk() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-legacy-finalize-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingNoteRecoveryStore(root: root)
        let writer = FakeMeetingNoteWriter()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "microphone-E0-S0", start: 0, text: "final words", final: true),
        ])
        let sessionID = "residual-tail"
        let first = audioDescriptor(chunkID: "first")
        let last = audioDescriptor(chunkID: "last")
        let timestamp = "2026-09-21T00:00:00Z"
        let identity = noteIdentity()
        try await store.save(MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "note-create-\(sessionID)",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: identity,
            phase: .interrupted,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID, state: .failed, pendingAudio: [first, last]
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        ))
        try writeLegacyFloat32Audio(root: root, sessionID: sessionID, chunkID: "first", samples: [1, 2])
        try writeLegacyFloat32Audio(root: root, sessionID: sessionID, chunkID: "last", samples: [3, 4])
        await writer.seed(identity: identity, segments: [])
        let coordinator = MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            now: { timestamp },
            recordingTranscriber: transcriber
        ) { sessionID, acceptedAudio, _, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                eventSink: events
            )
        }

        let offers = try await coordinator.recoveryOffers()
        XCTAssertEqual(offers.first?.pendingAudioChunkCount, 2)
        let result = try await coordinator.resolveRecovery(
            sessionID: sessionID,
            projectScopeToken: "scope-original",
            resolution: .finalize
        )

        XCTAssertEqual(result.phase, .saved)
        XCTAssertEqual(result.durableSegmentCount, 1)
        XCTAssertEqual(transcriber.callCount, 1)
        XCTAssertEqual(transcriber.readChunkIDs, ["first", "last"])
        XCTAssertEqual(captures.count, 0, "finalize must not start capture")
        let journals = try await store.loadAll()
        XCTAssertTrue(journals.isEmpty)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(remaining.isEmpty, "the legacy audio must be deleted after the save")
        let updates = await writer.updates
        XCTAssertEqual(updates.last?.update.segments.map(\.text), ["final words"])
    }

    func testStartFailureFromTheDaemonKeepsItsCauseInTheSnapshot() async throws {
        let writer = FakeMeetingNoteWriter()
        let conflict = "materialized .orchestrator was edited manually (added: .DS_Store); use explicit Save/import"
        await writer.failNextCreate(OrchestratorClientError.badStatus(
            409, #"{"error":"\#(conflict)","error_code":"materialization_conflict","retryable":false}"#
        ))
        let coordinator = makeCoordinator(
            writer: writer,
            store: InMemoryMeetingNoteRecoveryStore(),
            captures: FakeMeetingNoteCaptureFactory()
        )
        do {
            _ = try await coordinator.start(project: project, projectScopeToken: nil, initiallyPaused: false)
            XCTFail("A rejected note create must fail the start")
        } catch {
            XCTAssertNotNil(error as? OrchestratorClientError, "The daemon failure is rethrown unchanged")
        }
        let snapshot = await coordinator.snapshot()
        XCTAssertEqual(snapshot.phase, .error)
        XCTAssertNil(snapshot.noteID)
        XCTAssertEqual(snapshot.errorMessage, conflict)
        XCTAssertEqual(
            ProgramNoteStartFailurePresentation.message(for: snapshot),
            "Notetaker could not start: \(conflict)."
        )
    }

    func testStartPersistsTranscriptionIdentityAndLegacyJournalDecodesWithoutIt() async throws {
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let identity = MeetingTranscriptionIdentity.current(for: .parakeetV3)
        let coordinator = MeetingNoteCoordinator(
            writer: FakeMeetingNoteWriter(),
            recoveryStore: store,
            now: { "2026-09-21T00:00:00Z" },
            recordingTranscriber: FakeMeetingRecordingTranscriber(),
            transcriptionIdentity: identity
        ) { sessionID, acceptedAudio, _, events in
            captures.make(sessionID: sessionID, acceptedAudioSink: acceptedAudio, eventSink: events)
        }
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let journals = await store.loadAll()
        let journal = try XCTUnwrap(journals.first)
        XCTAssertEqual(journal.transcriptionIdentity, identity)
        XCTAssertEqual(identity.modelRevision, nil, "the legacy Parakeet cache is unpinned")
        XCTAssertEqual(
            MeetingTranscriptionIdentity.current(for: .phonon2).modelRevision,
            STTModelPreparation.phononRevision
        )

        let encoded = try JSONEncoder().encode(journal)
        XCTAssertEqual(try JSONDecoder().decode(MeetingNoteRecoveryJournal.self, from: encoded), journal)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(legacy.removeValue(forKey: "transcription_identity"))
        let decoded = try JSONDecoder().decode(
            MeetingNoteRecoveryJournal.self,
            from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertNil(decoded.transcriptionIdentity)
        XCTAssertEqual(decoded.sessionID, journal.sessionID)
        _ = try await coordinator.stop()
    }

    func testPendingTailReplaysWithRecordingIdentityAfterSettingsChange() async throws {
        let recorded = MeetingTranscriptionIdentity.current(for: .parakeetV3)
        let fixture = try await pendingTailFixture(identity: recorded)
        defer { fixture.cleanUp() }
        let probe = RecordingTranscriberFactoryProbe()
        // The relaunched app is now configured for a different model.
        let coordinator = fixture.coordinator(
            configured: .current(for: .parakeetV2),
            probe: probe
        )

        let offerCandidate = try await coordinator.recoveryOffers().first
        let offer = try XCTUnwrap(offerCandidate)
        XCTAssertEqual(offer.transcriptionIdentity, recorded)
        XCTAssertFalse(offer.requiresTranscriptionModelChoice)
        let result = try await coordinator.resolveRecovery(
            sessionID: fixture.sessionID,
            projectScopeToken: "scope-original",
            resolution: .finalize
        )

        XCTAssertEqual(result.phase, .saved)
        XCTAssertEqual(probe.identities, [recorded])
        XCTAssertEqual(probe.transcriber.callCount, 1)
    }

    func testLegacyTailWithoutIdentityRequiresModelChoiceBeforeReplay() async throws {
        let fixture = try await pendingTailFixture(identity: nil)
        defer { fixture.cleanUp() }
        let probe = RecordingTranscriberFactoryProbe()
        let coordinator = fixture.coordinator(configured: .current(for: .parakeetV2), probe: probe)

        let offerCandidate = try await coordinator.recoveryOffers().first
        let offer = try XCTUnwrap(offerCandidate)
        XCTAssertNil(offer.transcriptionIdentity)
        XCTAssertTrue(offer.requiresTranscriptionModelChoice)
        XCTAssertTrue(offer.transcriptionModelChoices.contains(.parakeetV2))
        XCTAssertTrue(offer.transcriptionModelChoices.contains(.parakeetV3))
        for resolution in [MeetingNoteRecoveryResolution.finalize, .recoverPaused] {
            do {
                _ = try await coordinator.resolveRecovery(
                    sessionID: fixture.sessionID,
                    projectScopeToken: "scope-original",
                    resolution: resolution
                )
                XCTFail("an unidentified tail must not replay with an implicit model")
            } catch let error as MeetingNoteCoordinatorError {
                XCTAssertEqual(error, .transcriptionModelRequired)
            }
        }
        XCTAssertTrue(probe.identities.isEmpty)
        XCTAssertEqual(fixture.captures.count, 0)
        let untouchedCandidate = try await fixture.store.loadAll().first
        let untouched = try XCTUnwrap(untouchedCandidate)
        XCTAssertNil(untouched.transcriptionIdentity)
        XCTAssertEqual(untouched.producerCheckpoint?.pendingAudio.count, 2)

        let result = try await coordinator.resolveRecovery(
            sessionID: fixture.sessionID,
            projectScopeToken: "scope-original",
            resolution: .finalize,
            transcriptionModel: .parakeetV3
        )
        XCTAssertEqual(result.phase, .saved)
        XCTAssertEqual(probe.identities, [.current(for: .parakeetV3)])
        let updates = await fixture.writer.updates
        XCTAssertEqual(updates.last?.update.segments.map(\.text), ["final words"])
    }

    func testUnreproducibleIdentityRequiresChoiceAndModelFailureStaysRecoverable() async throws {
        let current = MeetingTranscriptionIdentity.current(for: .parakeetV3)
        let stale = MeetingTranscriptionIdentity(
            backend: current.backend,
            model: current.model,
            runtimeRevision: "retired-runtime",
            modelRevision: current.modelRevision,
            decoding: current.decoding
        )
        XCTAssertThrowsError(try stale.reproducibleModel())
        XCTAssertEqual(try current.reproducibleModel(), .parakeetV3)
        XCTAssertThrowsError(
            try MeetingTranscriptionIdentity.current(for: .phonon2)
                .reproducibleModel(operatingSystem: OperatingSystemVersion(
                    majorVersion: 14, minorVersion: 0, patchVersion: 0
                ))
        )
        let fixture = try await pendingTailFixture(identity: stale)
        defer { fixture.cleanUp() }
        let probe = RecordingTranscriberFactoryProbe()
        probe.failure = MeetingRecordingTranscriptionError.modelUnavailable("assets missing")
        let coordinator = fixture.coordinator(configured: current, probe: probe)

        let offerCandidate = try await coordinator.recoveryOffers().first
        let offer = try XCTUnwrap(offerCandidate)
        XCTAssertTrue(offer.requiresTranscriptionModelChoice)
        do {
            _ = try await coordinator.resolveRecovery(
                sessionID: fixture.sessionID,
                projectScopeToken: "scope-original",
                resolution: .finalize,
                transcriptionModel: .parakeetV3
            )
            XCTFail("missing model assets must not complete the note")
        } catch {}

        // The recording and its chosen identity survive for a later retry.
        let journalCandidate = try await fixture.store.loadAll().first
        let journal = try XCTUnwrap(journalCandidate)
        XCTAssertEqual(journal.transcriptionIdentity, current)
        XCTAssertEqual(journal.producerCheckpoint?.pendingAudio.count, 2)
        probe.failure = nil
        let retriedCandidate = try await coordinator.recoveryOffers().first
        let retried = try XCTUnwrap(retriedCandidate)
        XCTAssertFalse(retried.requiresTranscriptionModelChoice)
        let result = try await coordinator.resolveRecovery(
            sessionID: fixture.sessionID,
            projectScopeToken: "scope-original",
            resolution: .finalize
        )
        XCTAssertEqual(result.phase, .saved)
        XCTAssertEqual(probe.identities, [current, current])
    }

    func testNoteRecordingAndRecoveryNeverReachVoicePipelineProvidersOrDispatch() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let forbidden = [
            "FIFOWriter", "ProcessManager", "STTEngine(", "writeVoiceOutput(",
            "dispatchTicket", "sweepReadyTickets", "sweepProgramReadyTickets",
            "writeArtifactTicket", "claimArtifactTicketID",
        ]
        for name in [
            "MeetingNoteCoordinator.swift",
            "MeetingRecordingTranscriber.swift",
            "MeetingTranscriptionIdentity.swift",
            "MeetingNoteRecoveryStore.swift",
            "FluidAudioMeetingTranscriber.swift",
        ] {
            let source = try String(
                contentsOf: root.appendingPathComponent("Sources/relay-runner/Notes/\(name)"),
                encoding: .utf8
            )
            for symbol in forbidden {
                XCTAssertFalse(source.contains(symbol), "\(name) must not reference \(symbol)")
            }
            // Notes reach the daemon only through the project-note writer.
            let calls = Set(source.components(separatedBy: "OrchestratorClient.").dropFirst().map {
                String($0.prefix { $0.isLetter })
            })
            XCTAssertTrue(
                calls.isSubset(of: ["createProjectNote", "updateProjectNote", "fetchProjectNote", "cancelProjectNote"]),
                "\(name) calls \(calls.sorted())"
            )
        }
    }

    func testSingleStopRecoversFailedCaptureAndTranscribesItsRecording() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        captures.firstStopFailure = .backpressureExceeded
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "microphone-E0-S0", start: 0, text: "accepted tail", final: true),
        ])
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        try await capture.emitAudio(sampleCount: 1_600)
        let emitted = await capture.emittedChunkIDs

        let result = try await coordinator.stop()

        XCTAssertEqual(result.phase, .saved)
        XCTAssertEqual(result.durableSegmentCount, 1)
        XCTAssertEqual(captures.count, 1, "finalize must not start a second capture")
        XCTAssertEqual(transcriber.callCount, 1)
        XCTAssertEqual(transcriber.readChunkIDs.count, emitted.count)
        let storeIsEmpty = await store.isEmpty
        XCTAssertTrue(storeIsEmpty)
        let updates = await writer.updates
        XCTAssertEqual(updates.last?.update.segments.map(\.text), ["accepted tail"])
    }

    func testRecordOnlyCaptureRunsNoASRAndPublishesTextOnlyAfterStop() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = ControllableMeetingNoteCaptureFactory()
        let updates = MeetingNoteSnapshotRecorder()
        let batch = DurableFinalWindowTranscriber(failureCount: 0)
        let coordinator = makeRecordOnlyCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            snapshotSink: { updates.append($0) },
            recordingTranscriber: MeetingRecordingTranscriber(transcriber: batch)
        )
        let chunk = (0..<1_600).map { Float(sin(Double($0) / 8)) * 0.25 }

        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        for _ in 0..<3 { XCTAssertTrue(captures.capture.emit(samples: chunk)) }
        await coordinator.setPaused(true)
        await coordinator.setPaused(false)
        for _ in 0..<200 where !captures.capture.isRunning {
            try await Task.sleep(for: .milliseconds(5))
        }
        for _ in 0..<2 { XCTAssertTrue(captures.capture.emit(samples: chunk)) }
        await coordinator.setPaused(true)

        let journals = await store.loadAll()
        let journal = try XCTUnwrap(journals.first)
        let sessionID = journal.sessionID
        let recording = try await store.loadRecording(sessionID: sessionID)
        let checkpointWrites = await store.producerCheckpointWriteCount
        let epochs = try XCTUnwrap(journal.producerCheckpoint?.timingEpochs)
        let sessionDirectory = try await store.recordingDirectory(sessionID: sessionID)
            .deletingLastPathComponent()
        let files = FileManager.default.enumerator(at: sessionDirectory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []

        XCTAssertEqual(captures.liveTranscriber.prepareCount, 0)
        XCTAssertEqual(captures.liveTranscriber.attemptCount, 0)
        XCTAssertEqual(batch.prepareCount, 0, "no model is resident while recording")
        XCTAssertEqual(batch.attemptCount, 0)
        XCTAssertEqual(checkpointWrites, 2, "one producer checkpoint per timing epoch, not per chunk")
        XCTAssertTrue(journal.revisions.isEmpty)
        XCTAssertEqual(journal.producerCheckpoint?.pendingAudio, [])
        XCTAssertEqual(recording.segments.map(\.sampleCount).reduce(0, +), 8_000)
        XCTAssertEqual(Set(recording.segments.map(\.timingEpochID)), Set(epochs.map(\.epochID)))
        XCTAssertEqual(epochs.count, 2)
        XCTAssertFalse(files.contains { $0.pathExtension == "f32" })
        XCTAssertFalse(updates.snapshots.contains { $0.liveHypothesisCount > 0 })

        let saved = try await coordinator.stop()
        let requests = await writer.updates
        let creates = await writer.createRequests
        let labels = updates.snapshots.compactMap(\.notchPresentation?.label)
        let transcribing = try XCTUnwrap(labels.firstIndex(of: "Transcribing notes"))
        let saving = try XCTUnwrap(labels.firstIndex(of: "Saving notes"))
        let storeIsEmpty = await store.isEmpty
        let recordingRemains = await store.hasRecording(sessionID: sessionID)

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertLessThan(transcribing, saving)
        XCTAssertEqual(batch.prepareCount, 1)
        XCTAssertEqual(captures.liveTranscriber.attemptCount, 0)
        XCTAssertTrue(creates.allSatisfy { $0.segments.isEmpty })
        XCTAssertEqual(
            requests.map(\.update.checkpointReason),
            [.pause, .resume, .pause, .complete]
        )
        XCTAssertTrue(requests.dropLast().allSatisfy { $0.update.segments.isEmpty })
        let segments = try XCTUnwrap(requests.last?.update.segments)
        XCTAssertEqual(segments.map(\.segmentID), epochs.map { "\($0.epochID)-S0" })
        XCTAssertEqual(segments.map(\.startMilliseconds), epochs.map(\.startMilliseconds))
        XCTAssertEqual(
            segments.map(\.endMilliseconds),
            zip(epochs, [4_800, 3_200]).map { ($0.startSample + $1) * 1_000 / 16_000 }
        )
        XCTAssertEqual(segments.map(\.speaker), ["microphone", "microphone"])
        XCTAssertEqual(segments.map(\.text), ["recovered tail", "recovered tail"])
        XCTAssertFalse(recordingRemains)
        XCTAssertTrue(storeIsEmpty)
    }

    func testFailedTranscriptionKeepsRecordingAndDiscardCompletesWithCanonicalSegments() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = ControllableMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(failureCount: 1)
        let coordinator = makeRecordOnlyCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        XCTAssertTrue(captures.capture.emit(samples: [Float](repeating: 0.25, count: 1_600)))

        do {
            _ = try await coordinator.stop()
            XCTFail("expected the injected transcription failure to block completion")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Local transcription failed"))
        }

        let journals = await store.loadAll()
        let sessionID = try XCTUnwrap(journals.first?.sessionID)
        let recordedSegments = await store.recordedSegmentCount(sessionID: sessionID)
        let offers = try await coordinator.recoveryOffers()
        XCTAssertEqual(recordedSegments, 1, "the recording survives a failed transcription")
        XCTAssertEqual(offers.map(\.sessionID), [sessionID])
        XCTAssertEqual(offers.first?.pendingAudioChunkCount, recordedSegments)
        XCTAssertEqual(transcriber.callCount, 1, "building offers must not transcribe")
        XCTAssertEqual(captures.liveTranscriber.prepareCount, 0, "building offers must not load a model")
        XCTAssertFalse(captures.capture.isRunning, "building offers must not capture")

        let discarded = try await coordinator.resolveRecovery(
            sessionID: sessionID,
            projectScopeToken: "scope-original",
            resolution: .discardIncompleteTail
        )
        let completed = await writer.updates.last
        let recordingRemains = await store.hasRecording(sessionID: sessionID)
        let storeIsEmpty = await store.isEmpty

        XCTAssertEqual(discarded.phase, .saved)
        XCTAssertEqual(transcriber.callCount, 1, "discard deletes the audio without transcribing it")
        XCTAssertEqual(completed?.update.recordingState, .completed)
        XCTAssertEqual(completed?.update.segments, [])
        XCTAssertFalse(recordingRemains)
        XCTAssertTrue(storeIsEmpty)
    }

    @MainActor
    func testWorkSessionWaitsForPendingRecoveryThenFinalizesLatePausedResult() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let transcriber = FakeMeetingRecordingTranscriber(revisions: [
            revision(id: "microphone-E0-S0", start: 0, text: "recovered tail", final: true),
        ])
        let sessionID = "pending-recovery-session"
        let descriptor = audioDescriptor(chunkID: "pending-recovery-chunk")
        let identity = noteIdentity()
        let timestamp = "2026-09-21T00:00:00Z"
        try await store.save(MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "note-create-\(sessionID)",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: identity,
            phase: .interrupted,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                pendingAudio: [descriptor]
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        ))
        await store.persistAudio(
            sessionID: sessionID,
            audio: MeetingAcceptedAudio(descriptor: descriptor, samples: [0.1, 0.2])
        )
        await writer.seed(identity: identity, segments: [])
        await writer.suspendNextUpdate()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: transcriber
        )

        let recoveryTask = Task {
            try await coordinator.resolveRecovery(
                sessionID: sessionID,
                projectScopeToken: "scope-original",
                resolution: .recoverPaused
            )
        }
        await writer.waitForSuspendedUpdate()
        var launchCount = 0
        var launchedPhase: MeetingNoteCoordinatorPhase?
        let workTask = Task { @MainActor in
            try await AppState.finalizeMeetingNoteBeforeWorkSession(
                pendingRecovery: recoveryTask,
                coordinator: coordinator
            ) { snapshot in
                launchCount += 1
                launchedPhase = snapshot.phase
                return true
            }
        }

        await Task.yield()
        let pending = await coordinator.snapshot()
        XCTAssertEqual(pending.phase, .paused)
        XCTAssertEqual(launchCount, 0)

        await writer.resumeSuspendedUpdate()
        let launched = try await workTask.value
        let recovered = try await recoveryTask.value
        let final = await coordinator.snapshot()
        let capture = try XCTUnwrap(captures.latest())
        let startInitiallyPaused = await capture.startInitiallyPaused
        let resumeCount = await capture.resumeCount
        let stopCount = await capture.stopCount
        let updates = await writer.updates
        let storeIsEmpty = await store.isEmpty

        XCTAssertTrue(launched)
        XCTAssertEqual(recovered.phase, .paused)
        XCTAssertEqual(final.phase, .saved)
        XCTAssertEqual(launchCount, 1)
        XCTAssertEqual(launchedPhase, .saved)
        XCTAssertEqual(startInitiallyPaused, true)
        XCTAssertEqual(resumeCount, 0)
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(updates.map(\.update.recordingState), [.paused, .completed])
        XCTAssertEqual(updates.last?.update.segments.map(\.text), ["recovered tail"])
        XCTAssertEqual(updates.filter { $0.update.recordingState == .completed }.count, 1)
        XCTAssertTrue(storeIsEmpty)
    }

    func testRecoveryDoesNotRecreateAlreadyFinalizedCanonicalNote() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let sessionID = "already-finalized"
        let timestamp = "2026-09-21T00:00:00Z"
        await writer.setFetchState(.completed)
        try await store.save(MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-already-finalized",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .stopping,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .stopping
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 2,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        ))
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)

        let result = try await coordinator.resolveRecovery(
            sessionID: sessionID,
            projectScopeToken: "scope-original",
            resolution: .recoverPaused
        )

        let storeIsEmpty = await store.isEmpty
        XCTAssertEqual(result.phase, .saved)
        XCTAssertNil(captures.latest())
        XCTAssertTrue(storeIsEmpty)
    }

    func testCapsLockChangesAreIdempotentAndKeepOneNoteIdentity() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        let started = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        let duplicate = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        do {
            _ = try await coordinator.start(
                project: MeetingNoteProjectBinding(
                    repositoryPath: "/tmp/changed-project",
                    expectedProjectID: "project-2",
                    provider: "claude"
                ),
                projectScopeToken: "scope-changed",
                initiallyPaused: false
            )
            XCTFail("an active note must reject a changed project")
        } catch let error as MeetingNoteCoordinatorError {
            XCTAssertEqual(error, .foregroundBusy)
        }

        await coordinator.setPaused(true)
        await coordinator.setPaused(false)
        await coordinator.setPaused(false)
        await coordinator.setPaused(true)
        await coordinator.setPaused(true)
        let paused = await coordinator.snapshot()
        let capture = try XCTUnwrap(captures.latest())
        let resumeCount = await capture.resumeCount
        let pauseCount = await capture.pauseCount
        let createCount = await writer.createCount

        XCTAssertEqual(started.noteID, paused.noteID)
        XCTAssertEqual(duplicate.noteID, started.noteID)
        XCTAssertEqual(paused.phase, .paused)
        XCTAssertEqual(resumeCount, 1)
        XCTAssertEqual(pauseCount, 1)
        XCTAssertEqual(createCount, 1)
    }

    func testDelayedCaptureStartupFailurePreservesOriginalProjectAndRecoversWithoutRestart() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        captures.startError = FakeMeetingNoteError.injectedCaptureFailure
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)

        do {
            _ = try await coordinator.start(
                project: project,
                projectScopeToken: "scope-original",
                initiallyPaused: false
            )
            XCTFail("expected capture startup to fail")
        } catch {
            XCTAssertEqual(error as? FakeMeetingNoteError, .injectedCaptureFailure)
        }

        let failed = await coordinator.snapshot()
        let offers = try await coordinator.recoveryOffers()
        let firstCapture = try XCTUnwrap(captures.latest())
        let implicitResumeCount = await firstCapture.resumeCount
        XCTAssertEqual(failed.phase, .error)
        XCTAssertEqual(failed.project?.repositoryPath, "/tmp/original-project")
        XCTAssertEqual(offers.first?.project.repositoryPath, "/tmp/original-project")
        XCTAssertEqual(implicitResumeCount, 0)

        captures.startError = nil
        let recovered = try await coordinator.resolveRecovery(
            sessionID: try XCTUnwrap(offers.first?.sessionID),
            projectScopeToken: "scope-original",
            resolution: .discardIncompleteTail
        )
        let createCount = await writer.createCount
        XCTAssertEqual(recovered.phase, .saved)
        XCTAssertEqual(recovered.project?.repositoryPath, "/tmp/original-project")
        XCTAssertEqual(createCount, 1)
    }

    func testInitialJournalDiskFullIsVisibleAndDirectRetryStartsCleanly() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        await store.failNextSaveWithDiskFull()

        do {
            _ = try await coordinator.start(
                project: project,
                projectScopeToken: "scope-original",
                initiallyPaused: false
            )
            XCTFail("expected the initial recovery journal save to fail")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteOutOfSpace.rawValue)
        }

        let failed = await coordinator.snapshot()
        let offers = try await coordinator.recoveryOffers()
        let createCountAfterFailure = await writer.createCount
        XCTAssertEqual(failed.phase, .error)
        XCTAssertEqual(failed.errorMessage, "Local recovery storage is full.")
        XCTAssertEqual(failed.project, project)
        XCTAssertTrue(offers.isEmpty)
        XCTAssertEqual(createCountAfterFailure, 0)
        XCTAssertNil(captures.latest())

        let retried = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let createCountAfterRetry = await writer.createCount
        XCTAssertEqual(retried.phase, .recording)
        XCTAssertEqual(createCountAfterRetry, 1)
        XCTAssertNotNil(captures.latest())
        let saved = try await coordinator.stop()
        XCTAssertEqual(saved.phase, .saved)
    }

    func testStopReleasesForegroundAfterInitialJournalDiskFull() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(writer: writer, store: store, captures: captures)
        await store.failNextSaveWithDiskFull()

        do {
            _ = try await coordinator.start(
                project: project,
                projectScopeToken: "scope-original",
                initiallyPaused: false
            )
            XCTFail("expected the initial recovery journal save to fail")
        } catch {}

        let released = try await coordinator.stop()
        XCTAssertEqual(released.phase, .idle)
        XCTAssertFalse(released.phase.ownsForeground)
        XCTAssertNil(released.project)
        XCTAssertNil(captures.latest())

        let restarted = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: true
        )
        XCTAssertEqual(restarted.phase, .paused)
    }

    func testRuntimeCheckpointDiskFullStopsCaptureAndClearsTakingNotes() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = ControllableMeetingNoteCaptureFactory()
        let updates = MeetingNoteSnapshotRecorder()
        let coordinator = MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            now: { "2026-09-21T00:00:00Z" },
            snapshotSink: { updates.append($0) },
            recordingTranscriber: FakeMeetingRecordingTranscriber()
        ) { sessionID, acceptedAudio, durableCheckpoint, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                durableCheckpointSink: durableCheckpoint,
                eventSink: events
            )
        }

        let started = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        XCTAssertEqual(started.notchPresentation?.status, .listening)
        XCTAssertEqual(started.notchPresentation?.label, "Taking notes")

        await store.failNextProducerCheckpointWithDiskFull()
        XCTAssertTrue(captures.capture.emit(samples: [0.25, 0.5]))

        let failed = try await waitForRuntimeFailure(
            coordinator: coordinator,
            capture: captures.capture
        )
        let offers = try await coordinator.recoveryOffers()

        XCTAssertEqual(failed.phase, .error)
        XCTAssertEqual(failed.errorMessage, "Local recovery storage is full.")
        XCTAssertNotEqual(failed.notchPresentation?.status, .listening)
        XCTAssertEqual(failed.notchPresentation?.label, "Recording interrupted")
        XCTAssertFalse(updates.snapshots.contains { $0.notchPresentation?.label == "Saving notes" })
        XCTAssertEqual(captures.capture.stopCount, 1)
        XCTAssertFalse(captures.capture.isRunning)
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(offers.first?.pendingAudioChunkCount, 1)
        XCTAssertTrue(updates.snapshots.contains { snapshot in
            snapshot.phase == .error && snapshot.notchPresentation?.status != .listening
        })
    }

    func testInterruptedCapturePresentationIsNotASave() {
        var stopping = snapshot(phase: .stopping)
        stopping.captureInterrupted = true
        var failed = snapshot(phase: .error)
        failed.captureInterrupted = true

        XCTAssertEqual(stopping.notchPresentation?.label, "Recording interrupted")
        XCTAssertEqual(stopping.notchPresentation?.status, .notWorking)
        XCTAssertEqual(failed.notchPresentation?.label, "Recording interrupted")
    }

    func testStopDuringFailureTeardownFinalizesOnceAndClearsRecovery() async throws {
        let writer = FakeMeetingNoteWriter()
        let store = InMemoryMeetingNoteRecoveryStore()
        let captures = FakeMeetingNoteCaptureFactory()
        let coordinator = makeCoordinator(
            writer: writer,
            store: store,
            captures: captures,
            recordingTranscriber: FakeMeetingRecordingTranscriber(revisions: [
                revision(id: "microphone-E0-S0", start: 0, text: "before the failure", final: true)
            ])
        )
        _ = try await coordinator.start(
            project: project,
            projectScopeToken: "scope-original",
            initiallyPaused: false
        )
        let capture = try XCTUnwrap(captures.latest())
        await capture.suspendNextStop()
        await capture.emitTerminalFailure(.backpressureExceeded)
        await capture.waitForSuspendedStop()
        let interrupted = await coordinator.snapshot()
        XCTAssertEqual(interrupted.notchPresentation?.label, "Recording interrupted")

        let stopTask = Task { try await coordinator.stop() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await capture.resumeSuspendedStop()
        let saved = try await stopTask.value
        // A Stop that raced the teardown would be overwritten here.
        try await Task.sleep(nanoseconds: 100_000_000)
        let settled = await coordinator.snapshot()
        let storeIsEmpty = await store.isEmpty
        let updates = await writer.updates

        XCTAssertEqual(saved.phase, .saved)
        XCTAssertEqual(settled.phase, .saved)
        XCTAssertTrue(storeIsEmpty)
        XCTAssertEqual(updates.last?.update.recordingState, .completed)
        XCTAssertEqual(updates.last?.update.segments.map(\.text), ["before the failure"])
    }

    func testProducerCheckpointWritesStayIndependentOfTranscriptLength() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-long-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MeetingNoteRecoveryStore(root: root)
        let sessionID = "long-meeting"
        let timestamp = "2026-09-21T00:00:00Z"
        let saved = (0..<2_000).map {
            revision(
                id: "microphone-E0-S\($0 * 10)",
                start: $0 * 1_000,
                text: "words spoken during a long meeting \($0)",
                final: true
            )
        }
        let unsaved = revision(id: "microphone-E0-S20000", start: 2_000_000, text: "newest words", final: true)
        let journal = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-long-meeting",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .recording,
            producerCheckpoint: producerCheckpoint(sessionID: sessionID, state: .recording),
            revisions: saved,
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(journal)
        let directory = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first
        )
        let journalURL = directory.appendingPathComponent("journal.json")
        let journalBefore = try Data(contentsOf: journalURL)

        // The producer may still hold finals the journal already saved.
        var checkpoint = producerCheckpoint(sessionID: sessionID, state: .recording, acceptedChunkCount: 2_001)
        checkpoint.durableRevisions = saved + [unsaved]
        try await store.saveProducerCheckpoint(sessionID: sessionID, checkpoint: checkpoint)

        XCTAssertEqual(try Data(contentsOf: journalURL), journalBefore)
        let checkpointBytes = try Data(
            contentsOf: directory.appendingPathComponent("producer-checkpoint.json")
        ).count
        XCTAssertLessThan(checkpointBytes, 4_096)

        let relaunched = MeetingNoteRecoveryStore(root: root)
        let restored = try await relaunched.load(sessionID: sessionID)
        XCTAssertEqual(restored?.producerCheckpoint?.metrics.acceptedChunkCount, 2_001)
        XCTAssertEqual(restored?.producerCheckpoint?.durableRevisions, [unsaved])
        XCTAssertEqual(restored?.revisions.count, saved.count)
    }

    func testArtifactResponseCannotRegressCursorPersistedDuringWriterDelay() async throws {
        let store = InMemoryMeetingNoteRecoveryStore()
        let sessionID = "cursor-race"
        let timestamp = "2026-09-21T00:00:00Z"
        let stale = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "create-cursor-race",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .recording,
            producerCheckpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                acceptedChunkCount: 1
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp
        )
        try await store.save(stale)
        try await store.saveProducerCheckpoint(
            sessionID: sessionID,
            checkpoint: producerCheckpoint(
                sessionID: sessionID,
                state: .recording,
                acceptedChunkCount: 2
            )
        )

        try await store.save(stale)

        let restored = await store.load(sessionID: sessionID)
        XCTAssertEqual(restored?.producerCheckpoint?.metrics.acceptedChunkCount, 2)
    }

    private var project: MeetingNoteProjectBinding {
        MeetingNoteProjectBinding(
            repositoryPath: "/tmp/original-project",
            expectedProjectID: "project-1",
            provider: "codex"
        )
    }

    private func snapshot(phase: MeetingNoteCoordinatorPhase) -> MeetingNoteCoordinatorSnapshot {
        MeetingNoteCoordinatorSnapshot(
            phase: phase,
            noteID: "RR-N1",
            project: project,
            liveHypothesisCount: 0,
            durableSegmentCount: 0,
            syncState: "local_only",
            errorMessage: nil
        )
    }

    private func makeCoordinator(
        writer: any MeetingNoteArtifactWriting,
        store: InMemoryMeetingNoteRecoveryStore,
        captures: FakeMeetingNoteCaptureFactory,
        policy: MeetingNoteCheckpointPolicy = .default,
        snapshotSink: @escaping MeetingNoteCoordinator.SnapshotSink = { _ in },
        scopeTokenRefresher: MeetingNoteCoordinator.ScopeTokenRefresher? = nil,
        recordingTranscriber: any MeetingRecordingTranscribing = FakeMeetingRecordingTranscriber()
    ) -> MeetingNoteCoordinator {
        MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            policy: policy,
            now: { "2026-09-21T00:00:00Z" },
            snapshotSink: snapshotSink,
            scopeTokenRefresher: scopeTokenRefresher,
            recordingTranscriber: recordingTranscriber
        ) { sessionID, acceptedAudio, _, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                eventSink: events
            )
        }
    }

    private func makeRecordOnlyCoordinator(
        writer: FakeMeetingNoteWriter,
        store: InMemoryMeetingNoteRecoveryStore,
        captures: ControllableMeetingNoteCaptureFactory,
        snapshotSink: @escaping MeetingNoteCoordinator.SnapshotSink = { _ in },
        recordingTranscriber: any MeetingRecordingTranscribing
    ) -> MeetingNoteCoordinator {
        MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            now: { "2026-09-21T00:00:00Z" },
            snapshotSink: snapshotSink,
            recordingTranscriber: recordingTranscriber
        ) { sessionID, acceptedAudio, durableCheckpoint, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                durableCheckpointSink: durableCheckpoint,
                eventSink: events
            )
        }
    }

    private func makeDurableCoordinator(
        writer: FakeMeetingNoteWriter,
        store: InMemoryMeetingNoteRecoveryStore,
        captures: DurableMeetingNoteCaptureFactory,
        snapshotSink: @escaping MeetingNoteCoordinator.SnapshotSink = { _ in }
    ) -> MeetingNoteCoordinator {
        MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            now: { "2026-09-21T00:00:00Z" },
            snapshotSink: snapshotSink,
            recordingTranscriber: MeetingRecordingTranscriber(transcriber: captures.batchTranscriber)
        ) { sessionID, acceptedAudio, durableCheckpoint, events in
            captures.make(
                sessionID: sessionID,
                acceptedAudioSink: acceptedAudio,
                durableCheckpointSink: durableCheckpoint,
                eventSink: events
            )
        }
    }

    private func waitForRuntimeFailure(
        coordinator: MeetingNoteCoordinator,
        capture: ControllableMeetingAudioCapture
    ) async throws -> MeetingNoteCoordinatorSnapshot {
        for _ in 0..<200 {
            let snapshot = await coordinator.snapshot()
            if snapshot.phase == .error, !capture.isRunning {
                return snapshot
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("runtime checkpoint failure did not reach terminal coordinator state")
        return await coordinator.snapshot()
    }

    private func waitForCaptureCounts(
        _ capture: FakeMeetingNoteCapture,
        pauseCount: Int,
        resumeCount: Int
    ) async -> Bool {
        for _ in 0..<200 {
            let counts = await (capture.pauseCount, capture.resumeCount)
            if counts == (pauseCount, resumeCount) { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    private func revision(
        id: String,
        start: Int,
        text: String,
        final: Bool
    ) -> MeetingTranscriptSegmentRevision {
        MeetingTranscriptSegmentRevision(
            segmentID: id,
            sourceID: .microphone,
            timingEpochID: "microphone-E0",
            windowSequence: start / 1_000,
            revision: final ? 2 : 1,
            startMilliseconds: start,
            endMilliseconds: start + 1_000,
            text: text,
            isFinal: final
        )
    }

    private func noteIdentity() -> RelayProjectNoteIdentity {
        RelayProjectNoteIdentity(
            noteID: "RR-N1",
            artifactID: "note-artifact-1",
            projectID: "project-1",
            createdAt: "2026-09-21T00:00:00Z",
            captureStartedAt: "2026-09-21T00:00:00Z"
        )
    }

    private func audioDescriptor(chunkID: String) -> MeetingAcceptedAudioDescriptor {
        MeetingAcceptedAudioDescriptor(
            chunkID: chunkID,
            sourceID: .microphone,
            timingEpochID: "microphone-E0",
            sequence: 0,
            startSample: 0,
            endSample: 2,
            startMilliseconds: 0,
            endMilliseconds: 1,
            sampleRate: 16_000,
            sampleCount: 2
        )
    }

    private func producerCheckpoint(
        sessionID: String,
        state: MeetingProducerState,
        acceptedChunkCount: Int = 0,
        pendingAudio: [MeetingAcceptedAudioDescriptor] = []
    ) -> MeetingProducerCheckpoint {
        var metrics = MeetingProducerMetrics()
        metrics.acceptedChunkCount = acceptedChunkCount
        return MeetingProducerCheckpoint(
            sessionID: sessionID,
            state: state,
            timingEpochs: [],
            timelineOriginNanoseconds: nil,
            timelineSampleBySource: [:],
            nextWindowSequenceByEpoch: [:],
            completedWindowSequencesByEpoch: [:],
            emittedRevisionBySegment: [:],
            finalRevisionBySegment: [:],
            durableRevisions: nil,
            pendingAudio: pendingAudio,
            metrics: metrics
        )
    }

    /// An interrupted note whose two legacy chunks were never transcribed.
    private func pendingTailFixture(
        identity transcriptionIdentity: MeetingTranscriptionIdentity?
    ) async throws -> PendingTailFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-note-identity-\(UUID().uuidString)", isDirectory: true)
        let fixture = PendingTailFixture(root: root, project: project)
        let timestamp = "2026-09-21T00:00:00Z"
        let journal = MeetingNoteRecoveryJournal(
            schemaVersion: MeetingNoteRecoveryJournal.schemaVersion,
            sessionID: fixture.sessionID,
            project: project,
            createRequest: RelayProjectNoteCreateRequest(
                requestID: "note-create-\(fixture.sessionID)",
                createdAt: timestamp,
                captureStartedAt: timestamp,
                capturedAt: timestamp,
                recordingState: .recording,
                checkpointReason: .checkpoint,
                segments: [],
                captureEndedAt: nil,
                provider: "codex"
            ),
            identity: noteIdentity(),
            phase: .interrupted,
            producerCheckpoint: producerCheckpoint(
                sessionID: fixture.sessionID,
                state: .failed,
                pendingAudio: [audioDescriptor(chunkID: "first"), audioDescriptor(chunkID: "last")]
            ),
            revisions: [],
            canonicalSegments: [],
            pendingUpdate: nil,
            nextCheckpointSequence: 1,
            syncState: "local_only",
            captureEndedAt: nil,
            lastError: nil,
            updatedAt: timestamp,
            transcriptionIdentity: transcriptionIdentity
        )
        try await fixture.store.save(journal)
        await fixture.writer.seed(identity: noteIdentity(), segments: [])
        try writeLegacyFloat32Audio(root: root, sessionID: fixture.sessionID, chunkID: "first", samples: [1, 2])
        try writeLegacyFloat32Audio(root: root, sessionID: fixture.sessionID, chunkID: "last", samples: [3, 4])
        return fixture
    }

    /// Writes a raw chunk the way journals from before compressed recording did.
    private func writeLegacyFloat32Audio(
        root: URL,
        sessionID: String,
        chunkID: String,
        samples: [Float]
    ) throws {
        func encoded(_ value: String) -> String {
            Data(value.utf8).base64EncodedString()
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "=", with: "")
        }
        let directory = root
            .appendingPathComponent("session-" + encoded(sessionID), isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try samples.withUnsafeBufferPointer { Data(buffer: $0) }
            .write(to: directory.appendingPathComponent(encoded(chunkID) + ".f32"))
    }
}

private struct PendingTailFixture {
    let root: URL
    let project: MeetingNoteProjectBinding
    let sessionID = "identity-tail"
    let store: MeetingNoteRecoveryStore
    let writer = FakeMeetingNoteWriter()
    let captures = FakeMeetingNoteCaptureFactory()

    init(root: URL, project: MeetingNoteProjectBinding) {
        self.root = root
        self.project = project
        store = MeetingNoteRecoveryStore(root: root)
    }

    func coordinator(
        configured identity: MeetingTranscriptionIdentity,
        probe: RecordingTranscriberFactoryProbe
    ) -> MeetingNoteCoordinator {
        let captures = captures
        return MeetingNoteCoordinator(
            writer: writer,
            recoveryStore: store,
            now: { "2026-09-21T00:00:00Z" },
            recordingTranscriber: FakeMeetingRecordingTranscriber(),
            transcriptionIdentity: identity,
            recordingTranscriberFactory: { try probe.make($0) }
        ) { sessionID, acceptedAudio, _, events in
            captures.make(sessionID: sessionID, acceptedAudioSink: acceptedAudio, eventSink: events)
        }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Records which journal identity each replay asked for.
private final class RecordingTranscriberFactoryProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [MeetingTranscriptionIdentity] = []
    private var configuredFailure: Error?
    let transcriber = FakeMeetingRecordingTranscriber(revisions: [
        MeetingTranscriptSegmentRevision(
            segmentID: "microphone-E0-S0",
            sourceID: .microphone,
            timingEpochID: "microphone-E0",
            windowSequence: 0,
            revision: 0,
            startMilliseconds: 0,
            endMilliseconds: 1_000,
            text: "final words",
            isFinal: true
        ),
    ])

    var identities: [MeetingTranscriptionIdentity] {
        lock.lock(); defer { lock.unlock() }
        return made
    }

    var failure: Error? {
        get { lock.lock(); defer { lock.unlock() }; return configuredFailure }
        set { lock.lock(); configuredFailure = newValue; lock.unlock() }
    }

    func make(_ identity: MeetingTranscriptionIdentity) throws -> any MeetingRecordingTranscribing {
        lock.lock(); defer { lock.unlock() }
        made.append(identity)
        if let configuredFailure { throw configuredFailure }
        return transcriber
    }
}

private actor FakeMeetingNoteWriter: MeetingNoteArtifactWriting {
    private let syncState: String
    private var identity = RelayProjectNoteIdentity(
        noteID: "RR-N1",
        artifactID: "note-artifact-1",
        projectID: "project-1",
        createdAt: "2026-09-21T00:00:00Z",
        captureStartedAt: "2026-09-21T00:00:00Z"
    )
    private var savedSegments: [RelayProjectNoteSegment] = []
    private var shouldFailNextUpdate = false
    private var nextCreateFailure: Error?
    private var shouldFailNextCancel = false
    private var shouldSuspendNextUpdate = false
    private var suspendedUpdate: CheckedContinuation<Void, Never>?
    private var suspendedUpdateWaiters: [CheckedContinuation<Void, Never>] = []
    private var shouldSuspendNextUpdateUntilCancelled = false
    private var cancellableUpdateActive = false
    private var cancellableUpdateWaiters: [CheckedContinuation<Void, Never>] = []
    private var fetchState: RelayProjectNoteRecordingState = .paused
    private(set) var createCount = 0
    private(set) var cancelledIdentities: [RelayProjectNoteIdentity] = []
    private(set) var cancelRequestIDs: [String] = []
    private(set) var createRequests: [RelayProjectNoteCreateRequest] = []
    private(set) var updates: [RelayProjectNoteCheckpointRequest] = []
    private(set) var attemptedRequestIDs: [String] = []
    private(set) var repositories: [String] = []

    init(syncState: String = "local_only") {
        self.syncState = syncState
    }

    func failNextUpdate() {
        shouldFailNextUpdate = true
    }

    func failNextCreate(_ error: Error) { nextCreateFailure = error }

    func failNextCancel() { shouldFailNextCancel = true }

    func cancel(
        _ identity: RelayProjectNoteIdentity, requestID: String,
        repositoryPath: String, projectScopeToken: String?
    ) throws {
        cancelRequestIDs.append(requestID)
        if shouldFailNextCancel {
            shouldFailNextCancel = false
            throw FakeMeetingNoteError.injectedSaveFailure
        }
        cancelledIdentities.append(identity)
    }

    func suspendNextUpdate() {
        shouldSuspendNextUpdate = true
    }

    func waitForSuspendedUpdate() async {
        if suspendedUpdate != nil { return }
        await withCheckedContinuation { continuation in
            suspendedUpdateWaiters.append(continuation)
        }
    }

    func suspendNextUpdateUntilCancelled() {
        shouldSuspendNextUpdateUntilCancelled = true
    }

    func waitForCancellableUpdate() async {
        if cancellableUpdateActive { return }
        await withCheckedContinuation { continuation in
            cancellableUpdateWaiters.append(continuation)
        }
    }

    func resumeSuspendedUpdate() {
        let continuation = suspendedUpdate
        suspendedUpdate = nil
        continuation?.resume()
    }

    func seed(identity: RelayProjectNoteIdentity, segments: [RelayProjectNoteSegment]) {
        self.identity = identity
        savedSegments = segments
    }

    func setFetchState(_ state: RelayProjectNoteRecordingState) {
        fetchState = state
    }

    func create(
        _ request: RelayProjectNoteCreateRequest,
        repositoryPath: String,
        projectScopeToken: String?
    ) throws -> RelayProjectNoteResponse {
        createCount += 1
        createRequests.append(request)
        repositories.append(repositoryPath)
        if let failure = nextCreateFailure {
            nextCreateFailure = nil
            throw failure
        }
        return response(
            state: request.recordingState,
            reason: request.checkpointReason,
            segments: request.segments,
            captureEndedAt: request.captureEndedAt
        )
    }

    func update(
        _ request: RelayProjectNoteCheckpointRequest,
        repositoryPath: String,
        projectScopeToken: String?
    ) async throws -> RelayProjectNoteResponse {
        attemptedRequestIDs.append(request.requestID)
        repositories.append(repositoryPath)
        if shouldFailNextUpdate {
            shouldFailNextUpdate = false
            throw FakeMeetingNoteError.injectedSaveFailure
        }
        if shouldSuspendNextUpdateUntilCancelled {
            shouldSuspendNextUpdateUntilCancelled = false
            cancellableUpdateActive = true
            let waiters = cancellableUpdateWaiters
            cancellableUpdateWaiters.removeAll()
            waiters.forEach { $0.resume() }
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                cancellableUpdateActive = false
                throw URLError(.cancelled)
            }
            cancellableUpdateActive = false
        }
        if shouldSuspendNextUpdate {
            shouldSuspendNextUpdate = false
            await withCheckedContinuation { continuation in
                suspendedUpdate = continuation
                let waiters = suspendedUpdateWaiters
                suspendedUpdateWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        updates.append(request)
        savedSegments = request.update.segments
        return response(
            state: request.update.recordingState,
            reason: request.update.checkpointReason,
            segments: savedSegments,
            captureEndedAt: request.update.captureEndedAt
        )
    }

    func fetch(
        _ noteIdentity: String,
        repositoryPath: String,
        projectScopeToken: String?
    ) -> RelayProjectNoteResponse {
        repositories.append(repositoryPath)
        return response(
            state: fetchState,
            reason: .checkpoint,
            segments: savedSegments,
            captureEndedAt: fetchState == .completed ? "2026-09-21T00:01:00Z" : nil
        )
    }

    private func response(
        state: RelayProjectNoteRecordingState,
        reason: RelayProjectNoteCheckpointReason,
        segments: [RelayProjectNoteSegment],
        captureEndedAt: String?
    ) -> RelayProjectNoteResponse {
        RelayProjectNoteResponse(
            note: RelayProjectNoteUpdate(
                identity: identity,
                capturedAt: "2026-09-21T00:00:00Z",
                recordingState: state,
                checkpointReason: reason,
                segments: segments,
                captureEndedAt: captureEndedAt
            ),
            markdownBase64: "",
            materialized: true,
            artifactCommit: "artifact-commit",
            reference: RelayProjectNoteReference(
                path: ".orchestrator/notes/RR-N1.md",
                artifactRef: "refs/heads/relay/artifacts",
                commit: "artifact-commit",
                revision: "blob",
                historyReference: "artifact-commit:.orchestrator/notes/RR-N1.md",
                verified: true,
                catalogCommit: "artifact-commit"
            ),
            idempotent: false,
            sync: RelayProjectNoteSyncState(
                mode: "artifact_ref",
                state: syncState,
                recovery: nil
            )
        )
    }
}

private actor ScopeAwareMeetingNoteWriter: MeetingNoteArtifactWriting {
    private let identity = RelayProjectNoteIdentity(
        noteID: "RR-N1",
        artifactID: "note-artifact-1",
        projectID: "project-1",
        createdAt: "2026-09-21T00:00:00Z",
        captureStartedAt: "2026-09-21T00:00:00Z"
    )
    private var validScopeToken = "scope-original"
    private var shouldLoseNextCommittedResponse = false
    private var committedResponses: [String: RelayProjectNoteResponse] = [:]
    private(set) var updates: [RelayProjectNoteCheckpointRequest] = []
    private(set) var attemptedRequestIDs: [String] = []
    private(set) var attemptedScopeTokens: [String?] = []
    private(set) var savedSegments: [RelayProjectNoteSegment] = []
    private var recordingState: RelayProjectNoteRecordingState = .recording
    private var checkpointReason: RelayProjectNoteCheckpointReason = .checkpoint
    private var captureEndedAt: String?

    func invalidateOriginalScope() {
        validScopeToken = "scope-refreshed"
    }

    func loseNextCommittedUpdateResponse() {
        shouldLoseNextCommittedResponse = true
    }

    func cancel(
        _ identity: RelayProjectNoteIdentity, requestID: String,
        repositoryPath: String, projectScopeToken: String?
    ) throws {
        try validate(projectScopeToken)
    }

    func create(
        _ request: RelayProjectNoteCreateRequest,
        repositoryPath: String,
        projectScopeToken: String?
    ) throws -> RelayProjectNoteResponse {
        try validate(projectScopeToken)
        recordingState = request.recordingState
        checkpointReason = request.checkpointReason
        savedSegments = request.segments
        captureEndedAt = request.captureEndedAt
        return response(idempotent: false)
    }

    func update(
        _ request: RelayProjectNoteCheckpointRequest,
        repositoryPath: String,
        projectScopeToken: String?
    ) throws -> RelayProjectNoteResponse {
        attemptedRequestIDs.append(request.requestID)
        attemptedScopeTokens.append(projectScopeToken)
        try validate(projectScopeToken)
        if committedResponses[request.requestID] != nil {
            return response(idempotent: true)
        }
        updates.append(request)
        savedSegments = request.update.segments
        recordingState = request.update.recordingState
        checkpointReason = request.update.checkpointReason
        captureEndedAt = request.update.captureEndedAt
        let committed = response(idempotent: false)
        committedResponses[request.requestID] = committed
        if shouldLoseNextCommittedResponse {
            shouldLoseNextCommittedResponse = false
            throw OrchestratorClientError.timedOut
        }
        return committed
    }

    func fetch(
        _ noteIdentity: String,
        repositoryPath: String,
        projectScopeToken: String?
    ) throws -> RelayProjectNoteResponse {
        try validate(projectScopeToken)
        return response(idempotent: false)
    }

    private func validate(_ token: String?) throws {
        guard token == validScopeToken else {
            throw OrchestratorClientError.badStatus(
                422,
                #"{"error":"confirmed project scope token is stale"}"#
            )
        }
    }

    private func response(idempotent: Bool) -> RelayProjectNoteResponse {
        RelayProjectNoteResponse(
            note: RelayProjectNoteUpdate(
                identity: identity,
                capturedAt: "2026-09-21T00:00:00Z",
                recordingState: recordingState,
                checkpointReason: checkpointReason,
                segments: savedSegments,
                captureEndedAt: captureEndedAt
            ),
            markdownBase64: "",
            materialized: true,
            artifactCommit: "artifact-commit",
            reference: RelayProjectNoteReference(
                path: ".orchestrator/notes/RR-N1.md",
                artifactRef: "refs/heads/relay/artifacts",
                commit: "artifact-commit",
                revision: "blob",
                historyReference: "artifact-commit:.orchestrator/notes/RR-N1.md",
                verified: true,
                catalogCommit: "artifact-commit"
            ),
            idempotent: idempotent,
            sync: RelayProjectNoteSyncState(mode: "artifact_ref", state: "local_only", recovery: nil)
        )
    }
}

private final class ScopeRefreshRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [MeetingNoteProjectBinding] = []

    var projects: [MeetingNoteProjectBinding] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func record(_ project: MeetingNoteProjectBinding) {
        lock.lock()
        values.append(project)
        lock.unlock()
    }
}

private enum FakeMeetingNoteError: Error, Equatable {
    case injectedSaveFailure
    case injectedCaptureFailure
    case injectedTranscriptionFailure
}

private final class FakeMeetingNoteCaptureFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var captures: [FakeMeetingNoteCapture] = []
    var firstStopFailure: MeetingProducerError?
    var startError: Error?

    func make(
        sessionID: String,
        acceptedAudioSink: @escaping MeetingTranscriptProducer.AcceptedAudioSink,
        eventSink: @escaping MeetingTranscriptProducer.EventSink
    ) -> FakeMeetingNoteCapture {
        lock.lock()
        let stopFailure = captures.isEmpty ? firstStopFailure : nil
        let startError = self.startError
        let capture = FakeMeetingNoteCapture(
            sessionID: sessionID,
            acceptedAudioSink: acceptedAudioSink,
            eventSink: eventSink,
            stopFailure: stopFailure,
            startError: startError
        )
        captures.append(capture)
        lock.unlock()
        return capture
    }

    func latest() -> FakeMeetingNoteCapture? {
        lock.lock()
        defer { lock.unlock() }
        return captures.last
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return captures.count
    }
}

private actor FakeMeetingNoteCapture: MeetingNoteCaptureControlling {
    let sessionID: String
    private let acceptedAudioSink: MeetingTranscriptProducer.AcceptedAudioSink
    private let eventSink: MeetingTranscriptProducer.EventSink
    private var stopFailure: MeetingProducerError?
    private let startError: Error?
    private(set) var startCount = 0
    private(set) var startInitiallyPaused: Bool?
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var stopCount = 0
    private(set) var emittedChunkIDs: [String] = []
    private(set) var ingressClosed = false
    private var acceptedSamples = 0
    private var shouldSuspendNextPause = false
    private var suspendedPause: CheckedContinuation<Void, Never>?
    private var suspendedPauseWaiters: [CheckedContinuation<Void, Never>] = []
    private var shouldSuspendNextStop = false
    private var suspendedStop: CheckedContinuation<Void, Never>?
    private var suspendedStopWaiters: [CheckedContinuation<Void, Never>] = []
    private var state: MeetingProducerState = .idle
    private var checkpointValue: MeetingProducerCheckpoint?

    var isRecording: Bool { state == .recording }

    /// Hands one 16 kHz microphone chunk to the session recorder, as the
    /// record-only producer does.
    func emitAudio(sampleCount: Int) async throws {
        let rate = MeetingCompressedAudioRecorder.sampleRate
        let start = acceptedSamples
        let descriptor = MeetingAcceptedAudioDescriptor(
            chunkID: "\(sessionID)-microphone-E0-A\(emittedChunkIDs.count)",
            sourceID: .microphone,
            timingEpochID: "\(sessionID)-microphone-E0",
            sequence: emittedChunkIDs.count,
            startSample: start,
            endSample: start + sampleCount,
            startMilliseconds: start * 1_000 / rate,
            endMilliseconds: (start + sampleCount) * 1_000 / rate,
            sampleRate: rate,
            sampleCount: sampleCount
        )
        acceptedSamples += sampleCount
        emittedChunkIDs.append(descriptor.chunkID)
        try await acceptedAudioSink(MeetingAcceptedAudio(
            descriptor: descriptor,
            samples: [Float](repeating: 0.25, count: sampleCount)
        ))
    }

    func emitSource(_ source: MeetingAudioSourceID, state: MeetingCaptureSourceState) {
        eventSink(.source(source, state))
    }

    func emitTerminalFailure(_ code: MeetingCaptureIssueCode) {
        eventSink(.issue(MeetingCaptureIssue(
            code: code,
            sourceID: nil,
            message: "fixture failure",
            recoverable: true
        )))
        eventSink(.state(.failed))
    }

    func suspendNextStop() {
        shouldSuspendNextStop = true
    }

    func waitForSuspendedStop() async {
        if suspendedStop != nil { return }
        await withCheckedContinuation { continuation in
            suspendedStopWaiters.append(continuation)
        }
    }

    func resumeSuspendedStop() {
        let continuation = suspendedStop
        suspendedStop = nil
        continuation?.resume()
    }

    init(
        sessionID: String,
        acceptedAudioSink: @escaping MeetingTranscriptProducer.AcceptedAudioSink,
        eventSink: @escaping MeetingTranscriptProducer.EventSink,
        stopFailure: MeetingProducerError?,
        startError: Error?
    ) {
        self.sessionID = sessionID
        self.acceptedAudioSink = acceptedAudioSink
        self.eventSink = eventSink
        self.stopFailure = stopFailure
        self.startError = startError
    }

    func start(
        initiallyPaused: Bool,
        resume checkpoint: MeetingProducerCheckpoint?
    ) throws {
        startCount += 1
        if let startError { throw startError }
        startInitiallyPaused = initiallyPaused
        state = initiallyPaused ? .paused : .recording
        ingressClosed = initiallyPaused
        checkpointValue = checkpoint
    }

    func suspendNextPause() {
        shouldSuspendNextPause = true
    }

    func waitForSuspendedPause() async {
        if suspendedPause != nil { return }
        await withCheckedContinuation { continuation in
            suspendedPauseWaiters.append(continuation)
        }
    }

    func resumeSuspendedPause() {
        let continuation = suspendedPause
        suspendedPause = nil
        continuation?.resume()
    }

    func pause() async {
        guard state == .recording else { return }
        if shouldSuspendNextPause {
            shouldSuspendNextPause = false
            await withCheckedContinuation { continuation in
                suspendedPause = continuation
                let waiters = suspendedPauseWaiters
                suspendedPauseWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        pauseCount += 1
        state = .paused
        ingressClosed = true
    }

    func resume() {
        guard state == .paused else { return }
        resumeCount += 1
        state = .recording
        ingressClosed = false
    }

    func setPendingAudio(_ descriptors: [MeetingAcceptedAudioDescriptor]) {
        checkpointValue = MeetingProducerCheckpoint(
            sessionID: sessionID,
            state: state,
            timingEpochs: [],
            timelineOriginNanoseconds: nil,
            timelineSampleBySource: [:],
            nextWindowSequenceByEpoch: [:],
            completedWindowSequencesByEpoch: [:],
            emittedRevisionBySegment: [:],
            finalRevisionBySegment: [:],
            durableRevisions: nil,
            pendingAudio: descriptors,
            metrics: MeetingProducerMetrics()
        )
    }

    func stop() async throws -> MeetingProducerFinalBoundary {
        if shouldSuspendNextStop {
            shouldSuspendNextStop = false
            await withCheckedContinuation { continuation in
                suspendedStop = continuation
                let waiters = suspendedStopWaiters
                suspendedStopWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        stopCount += 1
        if let failure = stopFailure {
            stopFailure = nil
            state = .failed
            throw failure
        }
        state = .stopped
        ingressClosed = true
        return MeetingProducerFinalBoundary(
            sessionID: sessionID,
            timingEpochs: [],
            finalSegmentRevisionByID: [:],
            metrics: MeetingProducerMetrics()
        )
    }

    func stopCaptureSourcesForInterruption() {
        ingressClosed = true
        switch state {
        case .preparing, .recording, .paused, .failed:
            stopCount += 1
            state = .stopped
        case .idle, .stopping, .stopped:
            return
        }
    }

    func quiesceCaptureSources() {
        ingressClosed = true
    }

    func checkpoint() -> MeetingProducerCheckpoint {
        let pending = checkpointValue?.pendingAudio ?? []
        return MeetingProducerCheckpoint(
            sessionID: sessionID,
            state: state,
            timingEpochs: checkpointValue?.timingEpochs ?? [],
            timelineOriginNanoseconds: checkpointValue?.timelineOriginNanoseconds,
            timelineSampleBySource: checkpointValue?.timelineSampleBySource ?? [:],
            nextWindowSequenceByEpoch: checkpointValue?.nextWindowSequenceByEpoch ?? [:],
            completedWindowSequencesByEpoch: checkpointValue?.completedWindowSequencesByEpoch ?? [:],
            emittedRevisionBySegment: checkpointValue?.emittedRevisionBySegment ?? [:],
            finalRevisionBySegment: checkpointValue?.finalRevisionBySegment ?? [:],
            durableRevisions: checkpointValue?.durableRevisions,
            pendingAudio: pending,
            metrics: MeetingProducerMetrics()
        )
    }
}

/// Stands in for the RR-405 batch transcriber. It reads the whole recording,
/// so tests can assert what Stop handed it.
private final class FakeMeetingRecordingTranscriber: MeetingRecordingTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var configuredRevisions: [MeetingTranscriptSegmentRevision]
    private var remainingFailures: Int
    private var calls = 0
    private var lastChunkIDs: [String] = []

    init(
        revisions: [MeetingTranscriptSegmentRevision] = [],
        failureCount: Int = 0
    ) {
        configuredRevisions = revisions
        remainingFailures = failureCount
    }

    var revisions: [MeetingTranscriptSegmentRevision] {
        get { withLock { configuredRevisions } }
        set { withLock { configuredRevisions = newValue } }
    }

    var failureCount: Int {
        get { withLock { remainingFailures } }
        set { withLock { remainingFailures = newValue } }
    }

    var callCount: Int { withLock { calls } }

    /// Chunk IDs the most recent call read, in source order.
    var readChunkIDs: [String] { withLock { lastChunkIDs } }

    func transcribe(
        _ recording: MeetingRecordedAudioReading,
        sessionID: String,
        onEvent: @escaping @Sendable (MeetingRecordingTranscriptionEvent) -> Void
    ) async throws -> MeetingProducerFinalBoundary {
        var chunkIDs: [String] = []
        for source in MeetingAudioSourceID.allCases {
            for try await chunk in recording.chunks(for: source) {
                chunkIDs.append(chunk.descriptor.chunkID)
            }
        }
        let (shouldFail, revisions): (Bool, [MeetingTranscriptSegmentRevision]) = withLock {
            calls += 1
            lastChunkIDs = chunkIDs
            let shouldFail = remainingFailures > 0
            remainingFailures = max(0, remainingFailures - 1)
            return (shouldFail, configuredRevisions)
        }
        if shouldFail {
            throw MeetingRecordingTranscriptionError.transcriptionFailed("injected")
        }
        for revision in revisions { onEvent(.revision(revision)) }
        return MeetingProducerFinalBoundary(
            sessionID: sessionID,
            timingEpochs: recording.timingEpochs,
            finalSegmentRevisionByID: Dictionary(
                revisions.map { ($0.segmentID, $0.revision) },
                uniquingKeysWith: max
            ),
            metrics: MeetingProducerMetrics()
        )
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Real record-only producers whose single synthetic chunk is batch
/// transcribed after Stop by the shared `batchTranscriber`.
private final class DurableMeetingNoteCaptureFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var captures: [DurableSyntheticAudioCapture] = []
    /// Live producers only record, so this is never prepared or called.
    let liveTranscriber = DurableFinalWindowTranscriber(failureCount: 0)
    let batchTranscriber: DurableFinalWindowTranscriber

    init(batchFailureCount: Int? = 0) {
        batchTranscriber = DurableFinalWindowTranscriber(failureCount: batchFailureCount)
    }

    var firstCapture: DurableSyntheticAudioCapture? {
        lock.lock()
        defer { lock.unlock() }
        return captures.first
    }

    func make(
        sessionID: String,
        acceptedAudioSink: @escaping MeetingTranscriptProducer.AcceptedAudioSink,
        durableCheckpointSink: @escaping MeetingTranscriptProducer.DurableCheckpointSink,
        eventSink: @escaping MeetingTranscriptProducer.EventSink
    ) -> MeetingNoteCaptureSession {
        lock.lock()
        let capture = DurableSyntheticAudioCapture(samples: [0.25, 0.5])
        captures.append(capture)
        lock.unlock()

        let producer = MeetingTranscriptProducer(
            sessionID: sessionID,
            transcriber: liveTranscriber,
            transcribesLive: false,
            acceptedAudioSink: acceptedAudioSink,
            durableCheckpointSink: durableCheckpointSink,
            eventSink: eventSink
        )
        return MeetingNoteCaptureSession(producer: producer, captures: [capture])
    }
}

/// A real record-only producer fed by a test-driven microphone.
private final class ControllableMeetingNoteCaptureFactory: @unchecked Sendable {
    let capture = ControllableMeetingAudioCapture()
    let liveTranscriber = DurableFinalWindowTranscriber(failureCount: 0)

    func make(
        sessionID: String,
        acceptedAudioSink: @escaping MeetingTranscriptProducer.AcceptedAudioSink,
        durableCheckpointSink: @escaping MeetingTranscriptProducer.DurableCheckpointSink,
        eventSink: @escaping MeetingTranscriptProducer.EventSink
    ) -> MeetingNoteCaptureSession {
        let producer = MeetingTranscriptProducer(
            sessionID: sessionID,
            transcriber: liveTranscriber,
            transcribesLive: false,
            acceptedAudioSink: acceptedAudioSink,
            durableCheckpointSink: durableCheckpointSink,
            eventSink: eventSink
        )
        return MeetingNoteCaptureSession(producer: producer, captures: [capture])
    }
}

private final class MeetingNoteSnapshotRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [MeetingNoteCoordinatorSnapshot] = []

    var snapshots: [MeetingNoteCoordinatorSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    func append(_ snapshot: MeetingNoteCoordinatorSnapshot) {
        lock.lock()
        values.append(snapshot)
        lock.unlock()
    }
}

private final class ControllableMeetingAudioCapture: MeetingAudioCapturing, @unchecked Sendable {
    let sourceID = MeetingAudioSourceID.microphone
    private let lock = NSLock()
    private var sampleHandler: (@Sendable (MeetingAudioFrame) -> Void)?
    private var stops = 0

    var stopCount: Int {
        withLock { stops }
    }

    var isRunning: Bool {
        withLock { sampleHandler != nil }
    }

    func start(
        sampleHandler: @escaping @Sendable (MeetingAudioFrame) -> Void,
        eventHandler: @escaping @Sendable (MeetingAudioCaptureEvent) -> Void
    ) async throws -> MeetingCaptureSourceInfo {
        withLock { self.sampleHandler = sampleHandler }
        return MeetingCaptureSourceInfo(
            sourceID: sourceID,
            routeID: "controllable-checkpoint-failure",
            sampleRate: 16_000,
            channelCount: 1
        )
    }

    func stop() async {
        withLock {
            stops += 1
            sampleHandler = nil
        }
    }

    func emit(samples: [Float]) -> Bool {
        guard let handler = withLock({ sampleHandler }) else { return false }
        handler(MeetingAudioFrame(
            samples: samples,
            presentationTimeNanoseconds: DispatchTime.now().uptimeNanoseconds
        ))
        return true
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class DurableFinalWindowTranscriber: MeetingWindowTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var remainingFailures: Int?
    private var attempts = 0
    private var prepares = 0

    init(failureCount: Int?) {
        remainingFailures = failureCount
    }

    var attemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }

    var prepareCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return prepares
    }

    func prepare(
        onState: @escaping @Sendable (MeetingLocalModelState) -> Void
    ) async throws {
        recordPrepare()
        onState(.ready(model: "synthetic-durability-fixture"))
    }

    private func recordPrepare() {
        lock.lock()
        prepares += 1
        lock.unlock()
    }

    func transcribe(
        _ request: MeetingTranscriptionRequest
    ) async throws -> MeetingTranscriptionResult {
        if recordAttemptShouldFail() {
            throw FakeMeetingNoteError.injectedTranscriptionFailure
        }
        return MeetingTranscriptionResult(
            text: "recovered tail",
            tokens: [],
            processingMilliseconds: 1
        )
    }

    private func recordAttemptShouldFail() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        attempts += 1
        if let remainingFailures {
            let shouldFail = remainingFailures > 0
            self.remainingFailures = max(0, remainingFailures - 1)
            return shouldFail
        } else {
            return true
        }
    }
}

private final class DurableSyntheticAudioCapture: MeetingAudioCapturing, @unchecked Sendable {
    let sourceID = MeetingAudioSourceID.microphone
    private let samples: [Float]
    private let lock = NSLock()
    private var sampleHandler: (@Sendable (MeetingAudioFrame) -> Void)?
    private var stops = 0

    var stopCount: Int {
        withLock { stops }
    }

    var isRunning: Bool {
        withLock { sampleHandler != nil }
    }

    init(samples: [Float]) {
        self.samples = samples
    }

    func start(
        sampleHandler: @escaping @Sendable (MeetingAudioFrame) -> Void,
        eventHandler: @escaping @Sendable (MeetingAudioCaptureEvent) -> Void
    ) async throws -> MeetingCaptureSourceInfo {
        withLock { self.sampleHandler = sampleHandler }
        sampleHandler(MeetingAudioFrame(
            samples: samples,
            presentationTimeNanoseconds: DispatchTime.now().uptimeNanoseconds
        ))
        return MeetingCaptureSourceInfo(
            sourceID: sourceID,
            routeID: "synthetic-durability",
            sampleRate: 16_000,
            channelCount: 1
        )
    }

    func stop() async {
        withLock {
            stops += 1
            sampleHandler = nil
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Journals stay in memory; recordings are real files under a temporary root
/// so the coordinator drives the real compressed recorder.
private actor InMemoryMeetingNoteRecoveryStore: MeetingNoteRecoveryStoring {
    private var journals: [String: MeetingNoteRecoveryJournal] = [:]
    private var audio: [String: [String: MeetingAcceptedAudio]] = [:]
    private var failNextSave = false
    private var failNextProducerCheckpoint = false
    private(set) var producerCheckpointWriteCount = 0
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("meeting-note-store-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    var isEmpty: Bool {
        journals.isEmpty && audio.values.allSatisfy(\.isEmpty)
            && ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty
    }

    func failNextSaveWithDiskFull() {
        failNextSave = true
    }

    func failNextProducerCheckpointWithDiskFull() {
        failNextProducerCheckpoint = true
    }

    func save(_ journal: MeetingNoteRecoveryJournal) throws {
        if failNextSave {
            failNextSave = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
        var value = journal
        if let current = journals[journal.sessionID]?.producerCheckpoint,
           current.metrics.acceptedChunkCount
            > (journal.producerCheckpoint?.metrics.acceptedChunkCount ?? -1) {
            value.producerCheckpoint = current
        }
        journals[journal.sessionID] = value
    }

    func load(sessionID: String) -> MeetingNoteRecoveryJournal? {
        journals[sessionID]
    }

    func loadAll() -> [MeetingNoteRecoveryJournal] {
        journals.values.sorted { $0.updatedAt < $1.updatedAt }
    }

    /// Seeds raw Float32 audio a journal from before compressed recording kept.
    func persistAudio(sessionID: String, audio: MeetingAcceptedAudio) {
        self.audio[sessionID, default: [:]][audio.descriptor.chunkID] = audio
    }

    func saveProducerCheckpoint(
        sessionID: String,
        checkpoint: MeetingProducerCheckpoint
    ) throws {
        producerCheckpointWriteCount += 1
        if failNextProducerCheckpoint {
            failNextProducerCheckpoint = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
        guard var journal = journals[sessionID] else {
            throw MeetingNoteRecoveryStoreError.invalidAudio(sessionID)
        }
        journal.producerCheckpoint = checkpoint
        journals[sessionID] = journal
    }

    func loadAudio(
        sessionID: String,
        descriptors: [MeetingAcceptedAudioDescriptor]
    ) throws -> [MeetingAcceptedAudio] {
        try descriptors.map { descriptor in
            guard let value = audio[sessionID]?[descriptor.chunkID] else {
                throw MeetingNoteRecoveryStoreError.missingAudio(descriptor.chunkID)
            }
            return value
        }
    }

    func recordingDirectory(sessionID: String) throws -> URL {
        let directory = recordingURL(sessionID)
        try MeetingCompressedAudioRecorder.prepareDirectory(directory)
        return directory
    }

    func loadRecording(sessionID: String) throws -> MeetingCompressedAudioRecording {
        try MeetingCompressedAudioRecording.load(directory: recordingURL(sessionID))
    }

    func recordedSegmentCount(sessionID: String) -> Int {
        ((try? loadRecording(sessionID: sessionID))?.segments.count) ?? 0
    }

    func hasRecording(sessionID: String) -> Bool {
        FileManager.default.fileExists(atPath: recordingURL(sessionID).path)
    }

    func removeRecording(sessionID: String) throws {
        let directory = recordingURL(sessionID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    func removeSession(sessionID: String) throws {
        journals.removeValue(forKey: sessionID)
        audio.removeValue(forKey: sessionID)
        let directory = root.appendingPathComponent(sessionID, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    private func recordingURL(_ sessionID: String) -> URL {
        root.appendingPathComponent(sessionID, isDirectory: true)
            .appendingPathComponent("recording", isDirectory: true)
    }
}
