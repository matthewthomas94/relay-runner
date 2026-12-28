import XCTest
@testable import relay_runner

final class StateMachineAcknowledgementTests: XCTestCase {
    func testSpeechPresentationParsesPrivacySafeReplayIdentity() throws {
        let presentation = try XCTUnwrap(SpeechPresentation([
            "utterance_id": "replay-2",
            "original_utterance_id": "original-1",
            "replay_of": "original-1",
            "presentation_mode": "explicit_replay",
            "stop_reason": "user_stop",
            "relay_command_seq": 7,
            "relay_command_id": "command-7",
        ]))

        XCTAssertEqual(presentation.utteranceID, "replay-2")
        XCTAssertEqual(presentation.originalUtteranceID, "original-1")
        XCTAssertEqual(presentation.replayOf, "original-1")
        XCTAssertEqual(presentation.mode, .explicitReplay)
        XCTAssertEqual(presentation.stopReason, "user_stop")
        XCTAssertEqual(presentation.commandSequence, 7)
        XCTAssertEqual(presentation.commandID, "command-7")
    }

    func testAcknowledgementStateUsesNotchOnlyPresentation() {
        let state = OverlayState.acknowledgement(text: "Got it: add tests.", autoDismiss: 3.25)

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: state), "Acknowledged")
        XCTAssertEqual(NotchActivityLabelPlanner.labels(for: state), ["Acknowledged"])
        XCTAssertNil(state.particleTheme)
    }

    func testAdjacentVoiceAndResponseStatesKeepBottomOverlayPresentation() {
        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.listening), "Listening")
        XCTAssertEqual(OverlayState.listening.particleTheme, .stt)

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.sessionReady), "Session ready")
        XCTAssertEqual(OverlayState.sessionReady.particleTheme, .tts)
        XCTAssertEqual(OverlayState.sessionReady.pillTheme, .tts)

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.processing), "Thinking")
        XCTAssertEqual(OverlayState.processing.particleTheme, .tts)

        let messageWaiting = OverlayState.messageWaiting(preview: "Done.")
        XCTAssertEqual(NotchActivityLabelPlanner.label(for: messageWaiting), "Response ready")
        XCTAssertEqual(messageWaiting.particleTheme, .tts)

        let replayWaiting = OverlayState.replayWaiting(preview: "Done.")
        XCTAssertEqual(NotchActivityLabelPlanner.label(for: replayWaiting), "Replay available")
        XCTAssertNil(replayWaiting.particleTheme)
        XCTAssertEqual(
            NotchSessionStatus.resolve(for: replayWaiting, hasActivityLabels: true),
            .notWorking
        )

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.preparing), "Preparing speech")
        XCTAssertEqual(OverlayState.preparing.particleTheme, .tts)

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.speaking), "Playing")
        XCTAssertEqual(OverlayState.speaking.particleTheme, .tts)

        XCTAssertEqual(NotchActivityLabelPlanner.label(for: OverlayState.speechFailed), "Speech unavailable")
        XCTAssertNil(OverlayState.speechFailed.particleTheme)
    }

    func testBottomPillStatusTitlesReuseNotchStatusLanguage() {
        let states: [(OverlayState, String)] = [
            (.listening, "Listening"),
            (.recording, "Listening"),
            (.sent, "Sending voice"),
            (.cancelled(.stt), "Recording cancelled"),
            (.cancelled(.tts), "Response cancelled"),
            (.processing, "Thinking"),
            (.sessionReady, "Session ready"),
            (.messageWaiting(preview: "Done."), "Response ready"),
            (.preparing, "Preparing speech"),
            (.speaking, "Playing"),
            (.speechFailed, "Speech unavailable"),
        ]

        for (state, title) in states {
            XCTAssertEqual(OverlayController.pillStatusTitle(for: state), title)
            XCTAssertEqual(
                OverlayController.pillStatusTitle(for: state),
                NotchActivityLabelPlanner.label(for: state)
            )
        }

        XCTAssertEqual(OverlayController.compactPillTitle(for: .listening, suffix: "..."), "Start speaking")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .recording, suffix: "..."), "Start speaking")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .sent), "Sending voice")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .cancelled(.tts)), "Response cancelled")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .processing, suffix: "\u{2026}"), "Thinking\u{2026}")
        XCTAssertEqual(
            OverlayController.compactPillTitle(for: .sessionReady),
            "Hello, what would you like to work on?"
        )
        XCTAssertEqual(OverlayController.compactPillTitle(for: .preparing, suffix: "..."), "Preparing speech...")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .messageWaiting(preview: nil), suffix: "..."), "Response ready...")
        XCTAssertEqual(OverlayController.compactPillTitle(for: .speaking, suffix: "..."), "Playing...")
        XCTAssertEqual(
            OverlayController.fullPillTitle(for: .recording, actionHint: "Press Caps Lock to stop and send"),
            "Press Caps Lock to stop and send"
        )
        XCTAssertEqual(
            OverlayController.fullPillTitle(for: .messageWaiting(preview: "Done."), actionHint: "Double tap Option to play"),
            "Double tap Option to play"
        )
        XCTAssertEqual(
            OverlayController.waitingActionHint(for: .replayWaiting(preview: "Done.")),
            "Double tap Option to replay previous response"
        )
        XCTAssertEqual(
            OverlayController.fullPillTitle(for: .speaking, actionHint: "Double tap Control to cancel"),
            "Double tap Control to cancel"
        )
        XCTAssertEqual(
            OverlayController.fullPillTitle(for: .idle, actionHint: "Ignored"),
            nil
        )
    }

    func testPreviewBodyIsRetainedAcrossResponsePlaybackStates() {
        XCTAssertEqual(
            OverlayController.previewBody(
                for: .messageWaiting(preview: "Ready response."),
                messagePreview: "Ready response.",
                messagePreviewEnabled: true
            ),
            "Ready response."
        )
        XCTAssertEqual(
            OverlayController.previewBody(
                for: .preparing,
                messagePreview: "Ready response.",
                messagePreviewEnabled: true
            ),
            "Ready response."
        )
        XCTAssertEqual(
            OverlayController.previewBody(
                for: .speaking,
                messagePreview: "Ready response.",
                messagePreviewEnabled: true
            ),
            "Ready response."
        )
        XCTAssertEqual(
            OverlayController.previewBody(
                for: .cancelled(.tts),
                messagePreview: "Ready response.",
                messagePreviewEnabled: true
            ),
            "Ready response."
        )
        XCTAssertEqual(
            OverlayController.previewBody(
                for: .messageWaiting(preview: "Ready response."),
                messagePreview: "Ready response.",
                messagePreviewEnabled: false
            ),
            "Ready response."
        )
        XCTAssertNil(
            OverlayController.previewBody(
                for: .processing,
                messagePreview: "Ready response.",
                messagePreviewEnabled: true
            )
        )
    }

    func testOptionAcknowledgementDoesNotRegressWhileRetainedSpeechCommits() {
        let stateMachine = StateMachine()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Authoritative result.",
            autoDismiss: nil
        )

        stateMachine.setPlaybackRequested()
        XCTAssertEqual(stateMachine.state, .preparing)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Authoritative result.",
            autoDismiss: nil
        )
        XCTAssertEqual(stateMachine.state, .preparing)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: nil,
            autoDismiss: nil
        )
        XCTAssertEqual(stateMachine.state, .speaking)
    }

    func testOptionPlaybackShowsSpeakingAfterAStaleUtteranceWasLeftActive() throws {
        let stateMachine = StateMachine()
        let earlier = try XCTUnwrap(SpeechPresentation([
            "utterance_id": "earlier-reply",
            "original_utterance_id": "earlier-reply",
            "presentation_mode": "new_delivery",
        ]))
        let current = try XCTUnwrap(SpeechPresentation([
            "utterance_id": "current-reply",
            "original_utterance_id": "current-reply",
            "presentation_mode": "new_delivery",
            "relay_command_seq": 25,
        ]))

        // An earlier reply waits, then a new turn starts and that reply is
        // stopped while "Thinking" is up, so its idle never clears it.
        stateMachine.handleServiceEvent(
            source: "tts", newState: "message_waiting", text: "Earlier reply.",
            presentation: earlier
        )
        stateMachine.handleServiceEvent(source: "bridge", newState: "processing", text: nil)
        stateMachine.handleServiceEvent(
            source: "tts", newState: "idle", text: nil, presentation: earlier
        )

        // The bridge's authoritative preview carries no presentation.
        stateMachine.handleServiceEvent(
            source: "tts", newState: "message_waiting", text: "Current reply."
        )
        stateMachine.setPlaybackRequested()
        XCTAssertEqual(stateMachine.state, .preparing)

        stateMachine.handleServiceEvent(
            source: "tts", newState: "preparing", text: nil, presentation: current
        )
        stateMachine.handleServiceEvent(
            source: "tts", newState: "speaking", text: nil, presentation: current
        )
        XCTAssertEqual(stateMachine.state, .speaking)

        stateMachine.handleServiceEvent(
            source: "tts", newState: "idle", text: nil, presentation: current
        )
        XCTAssertEqual(stateMachine.state, .idle)
    }

    func testSpeechFailureIsExplicitAndKeepsAuthoritativePreview() {
        let stateMachine = StateMachine()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Authoritative result.",
            autoDismiss: nil
        )
        stateMachine.setPlaybackRequested()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "failed",
            text: nil,
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .speechFailed)
        XCTAssertEqual(stateMachine.messagePreview, "Authoritative result.")
        XCTAssertEqual(
            OverlayController.previewBody(
                for: stateMachine.state,
                messagePreview: stateMachine.messagePreview,
                messagePreviewEnabled: true
            ),
            "Authoritative result."
        )
    }

    func testSessionReadyIsIdleOnlyAndDismissesToIdle() {
        let stateMachine = StateMachine()

        stateMachine.showSessionReady()
        XCTAssertEqual(stateMachine.state, .sessionReady)

        stateMachine.dismissSessionReady()
        XCTAssertEqual(stateMachine.state, .idle)

        stateMachine.updateSTT(isRecording: true, partial: "")
        stateMachine.showSessionReady()
        XCTAssertEqual(stateMachine.state, .recording)

        stateMachine.updateSTT(isRecording: false, partial: "")
        stateMachine.dismissSent()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Queued response.",
            autoDismiss: nil
        )
        stateMachine.showSessionReady()
        XCTAssertEqual(stateMachine.state, .messageWaiting(preview: "Queued response."))

        stateMachine.setActionGlow(awaitingConfirmation: nil)
        stateMachine.showSessionReady()
        XCTAssertEqual(stateMachine.state, .actionGlow(awaitingConfirmation: nil))
    }

    func testStartupGreetingPreviewIsNotReplacedBySessionReady() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Hello, what would you like to work on?"
        )
        stateMachine.showSessionReady()

        XCTAssertEqual(
            stateMachine.state,
            .messageWaiting(preview: "Hello, what would you like to work on?")
        )
    }

    func testBridgeAcknowledgementDuringSentIsDeferredUntilAfterSentWindowPlusPause() {
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
        let stateMachine = StateMachine(now: { now })

        stateMachine.updateSTT(isRecording: true, partial: "hello")
        stateMachine.updateSTT(isRecording: false, partial: "")
        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "acknowledgement",
            text: "Got it: add tests.",
            autoDismiss: 3.25
        )

        XCTAssertEqual(stateMachine.state, .sent)

        now = now.addingTimeInterval(StateMachine.sentAutoDismissDuration)
        stateMachine.dismissSent()
        stateMachine.promotePendingAcknowledgementIfReady()
        XCTAssertEqual(stateMachine.state, .idle)

        now = now.addingTimeInterval(StateMachine.acknowledgementDelayAfterSent - 0.01)
        stateMachine.promotePendingAcknowledgementIfReady()
        XCTAssertEqual(stateMachine.state, .idle)

        now = now.addingTimeInterval(0.01)
        stateMachine.promotePendingAcknowledgementIfReady()

        XCTAssertEqual(
            stateMachine.state,
            .acknowledgement(text: "Got it: add tests.", autoDismiss: 3.25)
        )
    }

    func testBridgeAcknowledgementUsesExplicitStateAndDismissesToIdle() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "acknowledgement",
            text: "Got it: add tests.",
            autoDismiss: 3.25
        )

        guard case .acknowledgement(let text, let autoDismiss) = stateMachine.state else {
            return XCTFail("Expected acknowledgement state")
        }
        XCTAssertEqual(text, "Got it: add tests.")
        XCTAssertEqual(autoDismiss, 3.25)

        stateMachine.dismissAcknowledgement()

        XCTAssertEqual(stateMachine.state, .idle)
    }

    func testBridgeAcknowledgementFallsBackWhenTextIsBlank() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "acknowledgement",
            text: "  ",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .acknowledgement(text: "Got it. I'm on it.", autoDismiss: 3.0))
    }

    func testBridgeAcknowledgementDoesNotReplaceSubstantiveTTSResponse() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Here is the detailed response.",
            autoDismiss: nil
        )
        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "acknowledgement",
            text: "Got it: late acknowledgement.",
            autoDismiss: 3.0
        )

        XCTAssertEqual(stateMachine.state, .messageWaiting(preview: "Here is the detailed response."))
    }

    func testDelayedAcknowledgementIsSuppressedWhenSubstantiveTTSArrivesFirst() {
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
        let stateMachine = StateMachine(now: { now })

        stateMachine.updateSTT(isRecording: true, partial: "hello")
        stateMachine.updateSTT(isRecording: false, partial: "")
        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "acknowledgement",
            text: "Got it: late acknowledgement.",
            autoDismiss: 3.0
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Here is the detailed response.",
            autoDismiss: nil
        )

        now = now.addingTimeInterval(
            StateMachine.sentAutoDismissDuration + StateMachine.acknowledgementDelayAfterSent
        )
        stateMachine.promotePendingAcknowledgementIfReady()

        XCTAssertEqual(stateMachine.state, .messageWaiting(preview: "Here is the detailed response."))
    }

    func testPreparingEventCanRestoreTranscriptPreviewAfterIdle() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Queued reply",
            autoDismiss: nil
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "idle",
            text: nil,
            autoDismiss: nil
        )
        XCTAssertNil(stateMachine.messagePreview)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: "Queued reply",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .preparing)
        XCTAssertEqual(stateMachine.messagePreview, "Queued reply")
    }

    func testSpeakingEventCanRestoreTranscriptPreviewWithoutMessageWaiting() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "Previously spoken reply",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .speaking)
        XCTAssertEqual(stateMachine.messagePreview, "Previously spoken reply")
    }

    func testUncorrelatedAndDifferentWaitingPreviewsCannotReplaceActiveSpeech() {
        let stateMachine = StateMachine()
        let active = SpeechPresentation(
            utteranceID: "speech-1",
            originalUtteranceID: "speech-1",
            mode: .newDelivery,
            commandSequence: 1,
            commandID: "command-1"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "Complete active response.",
            presentation: active
        )

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "bounded final"
        )
        let different = SpeechPresentation(
            utteranceID: "speech-2",
            originalUtteranceID: "speech-2",
            mode: .newDelivery,
            commandSequence: 2,
            commandID: "command-2"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Different response.",
            presentation: different
        )

        XCTAssertEqual(stateMachine.state, .speaking)
        XCTAssertEqual(stateMachine.messagePreview, "Complete active response.")
        XCTAssertEqual(stateMachine.speechPresentation, active)
    }

    func testMatchingPlaybackEventsAtomicallyReplaceProvisionalPreviewAndIgnoreForeignIdle() {
        let stateMachine = StateMachine()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Provisional response."
        )
        stateMachine.setPlaybackRequested()
        let active = SpeechPresentation(
            utteranceID: "speech-1",
            originalUtteranceID: "speech-1",
            mode: .newDelivery,
            commandSequence: 1,
            commandID: "command-1"
        )

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: "Complete validated response.",
            presentation: active
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "Complete validated response.",
            presentation: active
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "idle",
            text: nil
        )

        XCTAssertEqual(stateMachine.state, .speaking)
        XCTAssertEqual(stateMachine.messagePreview, "Complete validated response.")
        XCTAssertEqual(stateMachine.speechPresentation, active)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "idle",
            text: nil,
            presentation: active
        )
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNil(stateMachine.messagePreview)
        XCTAssertNil(stateMachine.speechPresentation)
    }

    func testStaleSpeechCancellationClearsPreparingWithoutHidingNewReply() {
        let old = SpeechPresentation(
            utteranceID: "old-106", originalUtteranceID: "old-106",
            mode: .newDelivery, commandSequence: 106, commandID: "command-106"
        )
        let next = SpeechPresentation(
            utteranceID: "new-107", originalUtteranceID: "new-107",
            mode: .newDelivery, commandSequence: 107, commandID: "command-107"
        )
        for cancellationBeforeOption in [false, true] {
            let machine = StateMachine()
            machine.handleServiceEvent(source: "tts", newState: "message_waiting",
                                       text: "The provider session ended.", presentation: old)
            if !cancellationBeforeOption { machine.setPlaybackRequested() }
            machine.handleServiceEvent(source: "tts", newState: "idle", text: nil,
                                       presentation: old)
            // A late visual gesture acknowledgement must not resurrect preparing.
            machine.setPlaybackRequested()
            XCTAssertEqual(machine.state, .idle)
            XCTAssertNil(machine.messagePreview)
            XCTAssertNil(machine.speechPresentation)

            machine.handleServiceEvent(source: "tts", newState: "message_waiting",
                                       text: "Restart queued reply", presentation: next)
            for phase in ["message_waiting", "preparing", "speaking"] {
                machine.handleServiceEvent(source: "tts", newState: phase,
                                           text: "Restart queued reply", presentation: next)
                let expected = machine.state
                machine.handleServiceEvent(source: "tts", newState: "idle", text: nil,
                                           presentation: old)
                XCTAssertEqual(machine.state, expected)
                XCTAssertEqual(machine.messagePreview, "Restart queued reply")
                XCTAssertEqual(machine.speechPresentation, next)
            }
        }
    }

    /// RR-673: Option during a note is refused, so the reply goes back to
    /// waiting instead of staying on "Preparing speech".
    func testARefusedPlayPutsTheReplyBackToWaiting() {
        for mode in [SpeechPresentationMode.newDelivery, .retainedReplay] {
            let reply = SpeechPresentation(utteranceID: "u-1", originalUtteranceID: "u-1", mode: mode,
                                           commandSequence: 1, commandID: "command-1")
            let machine = StateMachine()
            machine.handleServiceEvent(source: "tts", newState: "message_waiting", text: "Held reply.",
                                       presentation: reply)
            let waiting = machine.state
            machine.setPlaybackRequested()
            XCTAssertEqual(machine.state, .preparing)
            for _ in 0..<2 {
                machine.handleServiceEvent(source: "tts", newState: "play_refused", text: "Taking notes")
                XCTAssertEqual(machine.state, waiting)
                XCTAssertEqual(machine.messagePreview, "Held reply.")
            }
            machine.setPlaybackRequested()
            XCTAssertEqual(machine.state, .preparing, "Option works again afterwards")
        }
    }

    func testBlankWaitingAndPlaybackEventsPreserveAvailableResponsePreview() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Completed response.",
            autoDismiss: nil
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "  ",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .messageWaiting(preview: "Completed response."))
        XCTAssertEqual(stateMachine.messagePreview, "Completed response.")

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: nil,
            autoDismiss: nil
        )
        XCTAssertEqual(stateMachine.state, .preparing)
        XCTAssertEqual(stateMachine.messagePreview, "Completed response.")

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "",
            autoDismiss: nil
        )
        XCTAssertEqual(stateMachine.state, .speaking)
        XCTAssertEqual(stateMachine.messagePreview, "Completed response.")

        stateMachine.setCancelled()
        XCTAssertEqual(stateMachine.state, .cancelled(.tts))
        XCTAssertEqual(stateMachine.messagePreview, "Completed response.")

        stateMachine.dismissSent()
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNil(stateMachine.messagePreview)
    }

    func testStoppedPlaybackKeepsReplayVisibleAndOptionRestartsPreparing() {
        let stateMachine = StateMachine()
        let original = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .newDelivery,
            commandSequence: 1,
            commandID: "command-1"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "Replay this response.",
            autoDismiss: nil,
            presentation: original
        )

        stateMachine.setCancelled()
        let retained = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .retainedReplay,
            stopReason: "user_stop",
            commandSequence: 1,
            commandID: "command-1"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_retained",
            text: "Replay this response.",
            autoDismiss: nil,
            presentation: retained
        )

        XCTAssertEqual(stateMachine.state, .replayWaiting(preview: "Replay this response."))
        XCTAssertTrue(stateMachine.replayRetained)
        XCTAssertEqual(stateMachine.speechPresentation, retained)
        XCTAssertEqual(stateMachine.messagePreview, "Replay this response.")

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "idle",
            text: nil
        )
        XCTAssertEqual(stateMachine.state, .replayWaiting(preview: "Replay this response."))

        stateMachine.setPlaybackRequested()

        XCTAssertEqual(stateMachine.state, .preparing)
        XCTAssertFalse(stateMachine.replayRetained)
        XCTAssertEqual(stateMachine.messagePreview, "Replay this response.")
    }

    func testStoppedPlaybackRemainsInDistinctReplayWaitingState() {
        let stateMachine = StateMachine()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_retained",
            text: "Replay this response.",
            autoDismiss: nil
        )

        stateMachine.dismissSent()

        XCTAssertEqual(
            stateMachine.state,
            .replayWaiting(preview: "Replay this response.")
        )
        XCTAssertTrue(stateMachine.replayRetained)
    }

    func testDuplicateOriginalPreviewCannotResurfaceRetainedReplayAsNewDelivery() {
        let stateMachine = StateMachine()
        let original = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .newDelivery
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Original response.",
            presentation: original
        )
        let retained = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .retainedReplay,
            stopReason: "user_stop"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_retained",
            text: "Original response.",
            presentation: retained
        )

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Original response.",
            presentation: original
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: "Original response.",
            presentation: original
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "speaking",
            text: "Original response.",
            presentation: original
        )

        XCTAssertEqual(stateMachine.state, .replayWaiting(preview: "Original response."))
        XCTAssertTrue(stateMachine.replayRetained)
        XCTAssertEqual(stateMachine.speechPresentation, retained)
    }

    func testNewerTurnProcessingSupersedesRetainedReplayImmediately() {
        let stateMachine = StateMachine()
        let retained = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .retainedReplay,
            stopReason: "user_stop"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_retained",
            text: "Old response.",
            presentation: retained
        )

        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "processing",
            text: nil
        )

        XCTAssertEqual(stateMachine.state, .processing)
        XCTAssertNil(stateMachine.messagePreview)
        XCTAssertNil(stateMachine.speechPresentation)
        XCTAssertFalse(stateMachine.replayRetained)
    }

    func testCoordinatorInvalidationClearsOnlyMatchingRetainedReplay() {
        let stateMachine = StateMachine()
        let retained = SpeechPresentation(
            utteranceID: "original-1",
            originalUtteranceID: "original-1",
            mode: .retainedReplay,
            stopReason: "user_stop"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_retained",
            text: "Old response.",
            presentation: retained
        )
        let unrelated = SpeechPresentation(
            utteranceID: "original-2",
            originalUtteranceID: "original-2",
            mode: .retainedReplay,
            stopReason: "newer_command"
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_invalidated",
            text: nil,
            presentation: unrelated
        )
        XCTAssertEqual(stateMachine.state, .replayWaiting(preview: "Old response."))

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "replay_invalidated",
            text: nil,
            presentation: retained
        )
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNil(stateMachine.messagePreview)
    }

    func testExplicitReplayKeepsOriginalAndAttemptIdentityDistinct() {
        let stateMachine = StateMachine()
        let replay = SpeechPresentation(
            utteranceID: "replay-2",
            originalUtteranceID: "original-1",
            replayOf: "original-1",
            mode: .explicitReplay,
            commandSequence: 1,
            commandID: "command-1"
        )

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: "Original response.",
            presentation: replay
        )

        XCTAssertEqual(stateMachine.state, .preparing)
        XCTAssertEqual(stateMachine.speechPresentation, replay)
        XCTAssertNotEqual(
            stateMachine.speechPresentation?.utteranceID,
            stateMachine.speechPresentation?.originalUtteranceID
        )
    }

    func testCancelledUnstartedMessageDoesNotClaimReplayAvailability() {
        let stateMachine = StateMachine()
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Never started.",
            autoDismiss: nil
        )

        stateMachine.setCancelled()
        stateMachine.dismissSent()

        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertFalse(stateMachine.replayRetained)
        XCTAssertNil(stateMachine.messagePreview)
    }

    func testConsecutiveResponsesUseFreshWaitingPreviewAfterIdle() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "First response.",
            autoDismiss: nil
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "idle",
            text: nil,
            autoDismiss: nil
        )
        XCTAssertNil(stateMachine.messagePreview)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: nil,
            autoDismiss: nil
        )
        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertNil(stateMachine.messagePreview)

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "Second response.",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .messageWaiting(preview: "Second response."))
        XCTAssertEqual(stateMachine.messagePreview, "Second response.")
    }

    func testBlankWaitingEventDoesNotReplaceCompactProcessingState() {
        let stateMachine = StateMachine()

        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "processing",
            text: nil,
            autoDismiss: nil
        )
        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "message_waiting",
            text: "  ",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .processing)
        XCTAssertNil(stateMachine.messagePreview)
    }

    func testBridgeWorkingEventStoresFreshSanitizedProgressWithoutChangingVisibleState() {
        var now = Date(timeIntervalSince1970: 1_000)
        let stateMachine = StateMachine(now: { now })

        stateMachine.handleServiceEvent(
            source: "bridge",
            newState: "working",
            text: "  First pass found 102 SKILL.md files.\nNarrowing the audit now.  ",
            autoDismiss: nil
        )

        XCTAssertEqual(stateMachine.state, .idle)
        XCTAssertEqual(
            stateMachine.workingProgress,
            "First pass found 102 SKILL.md files. Narrowing the audit now."
        )
        XCTAssertEqual(
            stateMachine.currentWorkingProgress(now: now),
            "First pass found 102 SKILL.md files. Narrowing the audit now."
        )

        now = now.addingTimeInterval(StateMachine.workingProgressFreshnessDuration + 1)
        XCTAssertNil(stateMachine.currentWorkingProgress(now: now))

        stateMachine.handleServiceEvent(
            source: "tts",
            newState: "preparing",
            text: nil,
            autoDismiss: nil
        )

        XCTAssertNil(stateMachine.workingProgress)
    }

    func testBridgeWorkingEventSuppressesRawPrivateAndIdleMonitoringText() {
        let stateMachine = StateMachine()

        for text in [
            "git status --short",
            "Reading hidden reasoning transcript",
            "Relay mode waiting for voice input",
            "Heartbeat refresh while monitoring bridge",
        ] {
            stateMachine.handleServiceEvent(
                source: "bridge",
                newState: "working",
                text: text,
                autoDismiss: nil
            )

            XCTAssertNil(stateMachine.workingProgress, text)
            XCTAssertNil(stateMachine.currentWorkingProgress(), text)
        }
    }
}
