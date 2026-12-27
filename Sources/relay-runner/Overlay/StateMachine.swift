import Foundation

/// A pending Relay Actions confirmation surfaced by `propose_action` in the
/// RelayActionsMCP server. While a prompt is non-nil, the modifier double-tap
/// gestures (Option/Control) are repurposed as yes/no instead of play/cancel.
struct ConfirmationPrompt: Equatable {
    /// Human-readable summary, e.g. "Click 'Send' in Slack".
    let summary: String
    /// "low" | "medium" | "high". `low` is auto-confirmed before the prompt is
    /// surfaced, so any value reaching the UI is medium or high.
    let risk: String
    /// Opaque correlation id from the MCP server — round-tripped back so the
    /// MCP server matches the reply to the right outstanding request.
    let requestId: String
}

enum SpeechPresentationMode: String, Equatable {
    case newDelivery = "new_delivery"
    case retainedReplay = "retained_replay"
    case explicitReplay = "explicit_replay"
}

struct SpeechPresentation: Equatable {
    let utteranceID: String
    let originalUtteranceID: String
    let replayOf: String?
    let mode: SpeechPresentationMode
    let stopReason: String?
    let commandSequence: Int?
    let commandID: String?
    /// Voice-target session the reply came from (RR-407).
    let sessionKey: String?

    init?(_ payload: [String: Any]) {
        guard let modeValue = payload["presentation_mode"] as? String,
              let mode = SpeechPresentationMode(rawValue: modeValue),
              let utteranceID = payload["utterance_id"] as? String,
              !utteranceID.isEmpty else { return nil }
        self.utteranceID = utteranceID
        self.originalUtteranceID =
            (payload["original_utterance_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? utteranceID
        self.replayOf = (payload["replay_of"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.mode = mode
        self.stopReason = (payload["stop_reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.commandSequence = payload["relay_command_seq"] as? Int
        self.commandID = (payload["relay_command_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        self.sessionKey = (payload["session_key"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    init(
        utteranceID: String,
        originalUtteranceID: String,
        replayOf: String? = nil,
        mode: SpeechPresentationMode,
        stopReason: String? = nil,
        commandSequence: Int? = nil,
        commandID: String? = nil,
        sessionKey: String? = nil
    ) {
        self.utteranceID = utteranceID
        self.originalUtteranceID = originalUtteranceID
        self.replayOf = replayOf
        self.mode = mode
        self.stopReason = stopReason
        self.commandSequence = commandSequence
        self.commandID = commandID
        self.sessionKey = sessionKey
    }
}

/// Possible overlay states, driven by STT engine (in-process) and the voice services (via socket).
enum OverlayState: Equatable {
    case idle
    case listening
    case recording
    case sent          // Brief confirmation after recording stops
    /// RR-640: a dictation is recording. Its words are typed at the cursor
    /// and never go to an agent.
    case dictating
    /// A finished dictation's brief outcome; no agent work follows it.
    case dictated(DictationOutcome)
    case cancelled(CancelSource)  // User cancelled recording or TTS

    enum CancelSource: Equatable {
        case stt   // Cancelled during recording
        case tts   // Cancelled during playback/response
    }
    case processing
    case acknowledgement(text: String, autoDismiss: TimeInterval)
    case messageWaiting(preview: String?)
    case replayWaiting(preview: String?)
    case preparing
    case speaking
    case speechFailed
    case paused
    case sessionPrompt   // No session running — prompt user to start one
    case sessionReady
    case programStatus(title: String, body: String)
    /// RelayActionsMCP has fired at least one tool recently. Triggers the
    /// purple perimeter overlay. `awaitingConfirmation` is non-nil while a
    /// `propose_action(risk: medium|high)` is blocked waiting on the user's
    /// double-tap response.
    case actionGlow(awaitingConfirmation: ConfirmationPrompt?)

    /// Which particle field theme to show on the bottom-of-screen overlay
    /// (nil = hidden). The .actionGlow state intentionally returns nil
    /// here — its dot pattern lives in PerimeterParticleField, rendered
    /// around the screen edges by PerimeterOverlay, not at the bottom.
    var particleTheme: ParticleFieldRenderer.Theme? {
        switch self {
        case .idle, .paused, .sent, .cancelled(_), .acknowledgement, .replayWaiting,
             .speechFailed, .dictated,
             .sessionPrompt, .actionGlow:
            return nil
        case .listening, .recording, .dictating:
            return .stt
        case .processing, .messageWaiting, .preparing, .speaking, .sessionReady, .programStatus:
            return .tts
        }
    }

    /// Which pill color theme to use.
    var pillTheme: TranscriptionPill.Theme {
        switch self {
        case .recording, .sent, .cancelled(.stt), .dictating, .dictated:
            return .stt
        case .cancelled(.tts):
            return .tts
        case .processing, .acknowledgement, .messageWaiting, .replayWaiting,
             .preparing, .speaking,
             .speechFailed, .sessionReady, .programStatus, .actionGlow:
            return .tts
        default:
            return .tts
        }
    }
}

/// Central state machine. Consumes events from STTEngine (in-process) and StateEventBus (voice services).
/// Always accessed from main thread (timers, StateEventBus MainActor dispatch).
@Observable
final class StateMachine: @unchecked Sendable {
    static let sentAutoDismissDuration: TimeInterval = 1.5
    static let acknowledgementDelayAfterSent: TimeInterval = 1.0
    static let workingProgressFreshnessDuration: TimeInterval = 12.0

    private struct PendingAcknowledgement {
        let text: String
        let autoDismiss: TimeInterval
        let presentAt: Date
    }

    private(set) var state: OverlayState = .idle {
        didSet {
            if state != .preparing { playbackRequested = false }
        }
    }
    private(set) var partialTranscription: String = ""
    private(set) var messagePreview: String?
    private(set) var replayRetained = false
    private(set) var speechPresentation: SpeechPresentation?
    private(set) var sessionPlayback: [String: SessionVoicePlayback] = [:]
    /// RR-464: unplayed replies in the bridge's speech queue, the current one included.
    private(set) var speechQueueDepth = 0
    private(set) var workingProgress: String?
    private(set) var workingProgressUpdatedAt: Date?

    private let now: () -> Date
    let storyboardDemoEnabled: Bool
    private var storyboardRecording = false
    private var stateBeforeIdle: OverlayState = .idle
    private var lastIdleTransitionTime: Date = .distantPast
    private var sentEnteredAt: Date?
    private var pendingAcknowledgement: PendingAcknowledgement?
    private var presentedDeliveryIDs: [String] = []
    /// Set by an Option gesture. The next playback event is the one the user
    /// asked for, even if the waiting card's presentation went stale.
    private var playbackRequested = false

    init(
        now: @escaping () -> Date = Date.init,
        storyboardDemoEnabled: Bool = ProcessInfo.processInfo.arguments.contains("--storyboard-demo")
    ) {
        self.now = now
        self.storyboardDemoEnabled = storyboardDemoEnabled
    }

    /// Called by AppState when STT engine state changes. A dictation keeps
    /// any retained reply replayable and ends without "Sent": its outcome
    /// arrives through `showDictationOutcome`.
    func updateSTT(isRecording: Bool, partial: String, dictating: Bool = false) {
        guard !storyboardRecording else { return }
        partialTranscription = partial

        if isRecording && dictating {
            state = .dictating
        } else if isRecording {
            clearReplayPresentation()
            state = .recording
        } else if case .recording = state {
            // Stopped recording — show brief "Sent" confirmation.
            state = .sent
            sentEnteredAt = now()
            partialTranscription = ""
        } else if case .dictating = state {
            stateBeforeIdle = state
            lastIdleTransitionTime = now()
            state = .idle
            partialTranscription = ""
        }
    }

    /// A dictation's words were typed or copied: a brief confirmation with
    /// no processing, waiting or playback after it.
    func showDictationOutcome(_ outcome: DictationOutcome) {
        guard !storyboardRecording else { return }
        partialTranscription = ""
        state = .dictated(outcome)
    }

    /// Called by StateEventBus when the voice services send state updates.
    func handleServiceEvent(
        source: String,
        newState: String,
        text: String?,
        autoDismiss: TimeInterval? = nil,
        presentation: SpeechPresentation? = nil
    ) {
        if source == "storyboard_demo" {
            guard storyboardDemoEnabled else { return }
            switch newState {
            case "recording":
                storyboardRecording = true
                partialTranscription = text ?? ""
                state = .recording
            case "sent":
                storyboardRecording = false
                updateSTT(isRecording: false, partial: "")
            case "idle":
                reset()
            default:
                break
            }
            return
        }
        switch (source, newState) {
        case ("bridge", "session_playback"):
            if let data = text?.data(using: .utf8),
               let states = try? JSONDecoder().decode([String: SessionVoicePlayback].self, from: data),
               states != sessionPlayback {
                sessionPlayback = states
            }

        case ("bridge", "speech_queue"):
            if let depth = text.flatMap({ Int($0) }), depth != speechQueueDepth {
                speechQueueDepth = max(0, depth)
            }

        case ("tts", "message_waiting"):
            guard !isLatePlaybackEvent(presentation) else { break }
            guard canApplyWaitingPresentation(presentation) else { break }
            pendingAcknowledgement = nil
            clearWorkingProgress()
            let preview = normalizedMessagePreview(text) ?? messagePreview
            guard preview != nil else { break }
            if let presentation, presentation.mode == .newDelivery {
                let alreadyPresented = presentedDeliveryIDs.contains(
                    presentation.originalUtteranceID
                )
                if alreadyPresented {
                    guard speechPresentation?.originalUtteranceID
                            == presentation.originalUtteranceID,
                          speechPresentation?.mode == .newDelivery else { break }
                    messagePreview = preview
                    break
                }
                recordPresentedDelivery(presentation.originalUtteranceID)
            }
            speechPresentation = presentation ?? speechPresentation
            messagePreview = preview
            if let mode = presentation?.mode, mode != .newDelivery {
                replayRetained = mode == .retainedReplay
                state = .replayWaiting(preview: preview)
                break
            }
            replayRetained = false
            switch state {
            case .preparing, .speaking:
                break
            default:
                state = .messageWaiting(preview: preview)
            }

        case ("tts", "preparing"):
            guard !isLatePlaybackEvent(presentation) else { break }
            guard canApplyPlaybackPresentation(presentation) else { break }
            pendingAcknowledgement = nil
            clearWorkingProgress()
            replayRetained = false
            speechPresentation = presentation ?? speechPresentation
            if let preview = normalizedMessagePreview(text) {
                messagePreview = preview
            }
            state = .preparing

        case ("tts", "speaking"):
            guard !isLatePlaybackEvent(presentation) else { break }
            guard canApplyPlaybackPresentation(presentation) else { break }
            pendingAcknowledgement = nil
            clearWorkingProgress()
            replayRetained = false
            speechPresentation = presentation ?? speechPresentation
            if let preview = normalizedMessagePreview(text) {
                messagePreview = preview
            }
            state = .speaking

        case ("tts", "failed"):
            guard !isLatePlaybackEvent(presentation) else { break }
            guard canApplyPlaybackPresentation(presentation) else { break }
            pendingAcknowledgement = nil
            clearWorkingProgress()
            replayRetained = false
            speechPresentation = presentation ?? speechPresentation
            if let preview = normalizedMessagePreview(text) {
                messagePreview = preview
            }
            state = .speechFailed

        case ("tts", "idle"):
            guard canFinishSpeechPresentation(presentation) else { break }
            switch state {
            case .speaking, .preparing, .messageWaiting:
                if presentation?.stopReason == "wheel_stop" {
                    speechPresentation = presentation
                    setCancelled()
                    break
                }
                stateBeforeIdle = state
                lastIdleTransitionTime = now()
                state = .idle
                messagePreview = nil
                speechPresentation = nil
            default:
                break
            }

        case ("tts", "replay_retained"):
            pendingAcknowledgement = nil
            clearWorkingProgress()
            if let preview = normalizedMessagePreview(text) {
                messagePreview = preview
            }
            guard messagePreview != nil else { break }
            speechPresentation = presentation ?? speechPresentation
            replayRetained = true
            state = .replayWaiting(preview: messagePreview)

        case ("tts", "play_refused"):
            // RR-673: a note is being recorded, so the reply an Option
            // gesture moved to preparing goes back to waiting.
            guard case .preparing = state, playbackRequested else { break }
            if speechPresentation?.mode == .retainedReplay {
                replayRetained = true
                state = .replayWaiting(preview: messagePreview)
            } else {
                state = .messageWaiting(preview: messagePreview)
            }

        case ("tts", "replay_invalidated"):
            guard replayRetained || speechPresentation?.mode == .retainedReplay else { break }
            if let presentation,
               let current = speechPresentation,
               presentation.originalUtteranceID != current.originalUtteranceID {
                break
            }
            clearReplayPresentation()
            switch state {
            case .replayWaiting, .cancelled(.tts):
                state = .idle
            default:
                break
            }

        case ("bridge", "processing"):
            switch state {
            case .recording, .dictating, .cancelled(_):
                break  // don't override these transient states
            case .replayWaiting:
                clearReplayPresentation()
                state = .processing
            default:
                // .sent → .processing is intentional: surfaces "Thinking…" the
                // moment STT finalizes, instead of waiting on the .sent timer.
                state = .processing
            }

        case ("bridge", "working"):
            workingProgress = Self.normalizedWorkingProgress(text)
            workingProgressUpdatedAt = workingProgress == nil ? nil : now()

        case ("bridge", "acknowledgement"):
            let acknowledgement = acknowledgementState(
                text: text,
                autoDismiss: autoDismiss
            )
            switch state {
            case .sent:
                let presentAt = max(
                    now(),
                    (sentEnteredAt ?? now())
                        .addingTimeInterval(
                            Self.sentAutoDismissDuration + Self.acknowledgementDelayAfterSent
                        )
                )
                pendingAcknowledgement = PendingAcknowledgement(
                    text: acknowledgement.text,
                    autoDismiss: acknowledgement.autoDismiss,
                    presentAt: presentAt
                )
            case .idle, .processing, .acknowledgement:
                applyAcknowledgement(acknowledgement)
            default:
                break
            }

        case ("bridge", "idle"):
            clearWorkingProgress()
            if case .processing = state {
                stateBeforeIdle = state
                lastIdleTransitionTime = now()
                state = .idle
            }

        default:
            break
        }
    }

    /// Transition from sent/cancelled → idle after the confirmation period.
    func dismissSent() {
        switch state {
        case .sent:
            state = .idle
            sentEnteredAt = nil
        case .dictated:
            // A reply retained before the dictation is still replayable.
            state = replayRetained && messagePreview != nil
                ? .replayWaiting(preview: messagePreview)
                : .idle
        case .cancelled(_):
            replayRetained = false
            state = .idle
            sentEnteredAt = nil
            messagePreview = nil
            speechPresentation = nil
        default:
            break
        }
    }

    /// Transition from processing → idle after the brief "Thinking…" window.
    /// The pill reappears on its own when TTS messageWaiting/preparing/speaking
    /// events arrive, so dropping back to .idle here only hides the indicator
    /// during the dead air between STT finalize and the LLM's first output.
    func dismissProcessing() {
        if case .processing = state {
            stateBeforeIdle = state
            lastIdleTransitionTime = now()
            state = .idle
        }
    }

    func dismissAcknowledgement() {
        if case .acknowledgement = state {
            stateBeforeIdle = state
            lastIdleTransitionTime = now()
            state = .idle
        }
    }

    /// Immediately acknowledge a valid Option gesture while speech is retained.
    func setPlaybackRequested() {
        if case .messageWaiting = state {
            replayRetained = false
            state = .preparing
            playbackRequested = true
        } else if case .replayWaiting = state, replayRetained {
            replayRetained = false
            state = .preparing
            playbackRequested = true
        }
    }

    func promotePendingAcknowledgementIfReady() {
        guard let pendingAcknowledgement,
              now() >= pendingAcknowledgement.presentAt else { return }
        switch state {
        case .idle, .processing, .acknowledgement:
            applyAcknowledgement((pendingAcknowledgement.text, pendingAcknowledgement.autoDismiss))
            self.pendingAcknowledgement = nil
        case .messageWaiting, .replayWaiting, .preparing, .speaking:
            self.pendingAcknowledgement = nil
        default:
            break
        }
    }

    /// User cancelled the current recording or TTS.
    func setCancelled() {
        if case .replayWaiting = state, replayRetained {
            return
        }
        let referenceState: OverlayState
        if state == .idle {
            if now().timeIntervalSince(lastIdleTransitionTime) < 0.5 {
                referenceState = stateBeforeIdle
            } else {
                return // Purely idle, do not pop a cancelled pill
            }
        } else {
            referenceState = state
        }

        // Determine source based on what state we're cancelling from
        let source: OverlayState.CancelSource
        switch referenceState {
        case .recording:
            source = .stt
        case .processing, .acknowledgement, .messageWaiting, .replayWaiting,
             .preparing, .speaking,
             .speechFailed:
            source = .tts
        default:
            source = .stt
        }
        state = .cancelled(source)
        replayRetained = false
        partialTranscription = ""
    }

    /// The wheel stopped the playing reply. It dismisses now, like double-tap Control, instead
    /// of waiting for the bridge's wheel_stop idle event, and later updates from the stopped
    /// attempt stay stale as that event would have made them.
    func cancelSpeechFromWheel() {
        if let active = speechPresentation {
            speechPresentation = SpeechPresentation(
                utteranceID: active.utteranceID,
                originalUtteranceID: active.originalUtteranceID,
                replayOf: active.replayOf,
                mode: active.mode,
                stopReason: "wheel_stop",
                commandSequence: active.commandSequence,
                commandID: active.commandID,
                sessionKey: active.sessionKey
            )
        }
        setCancelled()
    }

    func showSessionPrompt() {
        state = .sessionPrompt
        partialTranscription = ""
    }

    func dismissSessionPrompt() {
        if case .sessionPrompt = state {
            state = .idle
        }
    }

    func showSessionReady() {
        switch state {
        case .idle, .paused:
            state = .sessionReady
            partialTranscription = ""
            messagePreview = nil
        default:
            break
        }
    }

    func dismissSessionReady() {
        if case .sessionReady = state {
            state = .idle
        }
    }

    func showProgramStatus(title: String, body: String) {
        state = .programStatus(title: title, body: body)
        partialTranscription = ""
        messagePreview = nil
        replayRetained = false
        speechPresentation = nil
    }

    func dismissProgramStatus() {
        if case .programStatus = state {
            state = .idle
        }
    }

    // MARK: - ActionGlow

    /// Enter or refresh the .actionGlow state. Called by ActionsConfirmBus
    /// on every MCP tool firing (refreshes the decay window) and on
    /// propose_action requests (sets `prompt` non-nil).
    ///
    /// While `prompt` is non-nil, `pendingConfirmation` returns it and
    /// CapsLockGesture resolves Option/Control double-taps as yes/no.
    ///
    /// A plain glow (no prompt) never replaces listening, recording or
    /// speaking: the user's voice turn and the reply keep their visual and
    /// the Workspace keeps its theme (RR-610).
    func setActionGlow(awaitingConfirmation prompt: ConfirmationPrompt?) {
        if prompt == nil {
            switch state {
            case .listening, .recording, .dictating, .speaking:
                return
            default:
                break
            }
        }
        state = .actionGlow(awaitingConfirmation: prompt)
    }

    /// Exit the .actionGlow state. Called when the 10s decay window
    /// expires or the bus is torn down. No-op when not in ActionGlow.
    func clearActionGlow() {
        if case .actionGlow = state {
            state = .idle
        }
    }

    /// The currently pending confirmation, if any. CapsLockGesture polls this
    /// to decide whether to repurpose double-tap Option/Control.
    var pendingConfirmation: ConfirmationPrompt? {
        if case .actionGlow(let prompt) = state {
            return prompt
        }
        return nil
    }

    /// Reset to idle (services stopped).
    func reset() {
        sessionPlayback = [:]
        speechQueueDepth = 0
        storyboardRecording = false
        state = .idle
        partialTranscription = ""
        messagePreview = nil
        replayRetained = false
        speechPresentation = nil
        clearWorkingProgress()
        sentEnteredAt = nil
        pendingAcknowledgement = nil
    }

    func currentWorkingProgress(now: Date = Date()) -> String? {
        guard let workingProgress, let workingProgressUpdatedAt else { return nil }
        guard now.timeIntervalSince(workingProgressUpdatedAt) <= Self.workingProgressFreshnessDuration else {
            return nil
        }
        return workingProgress
    }

    private func clearWorkingProgress() {
        workingProgress = nil
        workingProgressUpdatedAt = nil
    }

    private static func normalizedWorkingProgress(_ text: String?) -> String? {
        let words = (text ?? "")
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        let normalized = words.joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        guard isPublicWorkingProgress(normalized) else { return nil }
        if normalized.count <= 180 { return normalized }
        let clipped = String(normalized.prefix(177))
        return clipped.trimmingCharacters(in: .whitespacesAndNewlines) + "..."
    }

    private static func isPublicWorkingProgress(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("transcript")
            || lower.contains("source_text")
            || lower.contains("tool log")
            || lower.contains("reasoning")
            || lower.contains("scratchpad")
            || lower.contains("secret")
            || lower.contains("password")
            || lower.contains("token")
            || lower.contains("api key") {
            return false
        }
        if lower.contains("waiting for voice input")
            || lower.contains("waiting for voice command")
            || lower.contains("waiting for next relay command")
            || lower.contains("relay mode waiting")
            || lower.contains("heartbeat")
            || lower.contains("monitoring bridge") {
            return false
        }
        return !looksLikeRawCommand(text)
    }

    private static func looksLikeRawCommand(_ text: String) -> Bool {
        let lower = text.lowercased()
        if text.contains(";")
            || text.contains("&&")
            || text.contains("||")
            || text.contains("|")
            || text.contains("$(")
            || text.contains("`") {
            return true
        }
        let commandPrefixes = [
            "bash ", "cat ", "curl ", "git ", "grep ", "npm ", "pnpm ",
            "python ", "python3 ", "sh ", "swift ", "xcodebuild ", "yarn ", "zsh "
        ]
        return commandPrefixes.contains { lower.hasPrefix($0) }
    }

    private func acknowledgementState(
        text: String?,
        autoDismiss: TimeInterval?
    ) -> (text: String, autoDismiss: TimeInterval) {
        let acknowledgement = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (
            acknowledgement.flatMap { $0.isEmpty ? nil : $0 } ?? "Got it. I'm on it.",
            autoDismiss ?? 3.0
        )
    }

    private func applyAcknowledgement(_ acknowledgement: (text: String, autoDismiss: TimeInterval)) {
        pendingAcknowledgement = nil
        state = .acknowledgement(
            text: acknowledgement.text,
            autoDismiss: acknowledgement.autoDismiss
        )
        partialTranscription = ""
        messagePreview = nil
        speechPresentation = nil
    }

    private func normalizedMessagePreview(_ text: String?) -> String? {
        let preview = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func recordPresentedDelivery(_ deliveryID: String) {
        guard !presentedDeliveryIDs.contains(deliveryID) else { return }
        presentedDeliveryIDs.append(deliveryID)
        if presentedDeliveryIDs.count > 256 {
            presentedDeliveryIDs.removeFirst(presentedDeliveryIDs.count - 128)
        }
    }

    private func canApplyWaitingPresentation(_ incoming: SpeechPresentation?) -> Bool {
        switch state {
        case .preparing, .speaking:
            return presentationMatchesActiveSpeech(incoming)
        default:
            return true
        }
    }

    private func canApplyPlaybackPresentation(_ incoming: SpeechPresentation?) -> Bool {
        switch state {
        case .preparing where playbackRequested && incoming != nil:
            playbackRequested = false
            return true
        case .preparing, .speaking:
            return presentationMatchesActiveSpeech(incoming)
        default:
            return true
        }
    }

    private func canFinishSpeechPresentation(_ incoming: SpeechPresentation?) -> Bool {
        switch state {
        case .messageWaiting, .preparing, .speaking:
            guard speechPresentation != nil else { return true }
            return presentationMatchesActiveSpeech(incoming)
        default:
            return true
        }
    }

    private func presentationMatchesActiveSpeech(_ incoming: SpeechPresentation?) -> Bool {
        guard let active = speechPresentation else {
            return true
        }
        guard let incoming else { return false }
        if incoming.utteranceID == active.utteranceID {
            return true
        }
        return active.mode == .retainedReplay
            && incoming.mode == .explicitReplay
            && incoming.originalUtteranceID == active.originalUtteranceID
    }

    private func clearReplayPresentation() {
        replayRetained = false
        messagePreview = nil
        speechPresentation = nil
    }

    private func isLatePlaybackEvent(_ presentation: SpeechPresentation?) -> Bool {
        guard let current = speechPresentation, let presentation,
              presentation.utteranceID == current.utteranceID else { return false }
        return current.stopReason == "wheel_stop"
            || (replayRetained && current.mode == .retainedReplay && presentation.mode == .newDelivery)
    }
}
