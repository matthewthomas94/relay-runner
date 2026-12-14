import Foundation

/// RR-633: tap to talk in the chat's text box. Relay's own speech-to-text
/// fills the box at the cursor while the user talks; the words stay there to
/// edit and send. Dictation never sends by itself and never starts a Relay
/// voice turn: `STTEngine` writes nothing to the voice pipe while it runs.
///
/// This is the box's side of it: where the words go, and how the box follows
/// the engine's transcript as it is refined.
struct AgentChatDictation: Equatable {
    enum Phase: Equatable {
        case idle
        /// The microphone is filling the box.
        case listening
        /// Tapped off: waiting for the engine's last pass over what was said.
        case finishing
    }

    /// Whose text box the words go into.
    enum Target: Hashable {
        case agent(SessionAgent)
        /// RR-639: a text box outside the agents' chats, such as the
        /// Notetaker's, by its id (`AgentChatModel.dictationBoxes`).
        case box(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var target: Target?
    /// The agent whose text box the words go into, if it is an agent's.
    var agent: SessionAgent? {
        if case .agent(let agent)? = target { return agent }
        return nil
    }
    /// The box's text before and after the cursor when dictation started.
    private var prefix = ""
    private var suffix = ""
    /// What the engine had already heard when the user last edited the box
    /// themselves; only words after it are added.
    private var heard = ""
    /// What this dictation last put in the box.
    private var composed = ""

    var isActive: Bool { phase != .idle }

    func isListening(for agent: SessionAgent) -> Bool { isListening(to: .agent(agent)) }

    func isListening(to target: Target) -> Bool { phase != .idle && self.target == target }

    mutating func start(agent: SessionAgent, draft: String, selection: NSRange?) {
        start(target: .agent(agent), draft: draft, selection: selection)
    }

    /// Starts at `selection`, a UTF-16 range of `draft` (the text box's
    /// cursor or selection; a selection is replaced). Nil starts at the end.
    mutating func start(target: Target, draft: String, selection: NSRange?) {
        let text = draft as NSString
        let location = min(max(selection?.location ?? text.length, 0), text.length)
        let end = min(location + max(selection?.length ?? 0, 0), text.length)
        self = AgentChatDictation()
        phase = .listening
        self.target = target
        prefix = text.substring(to: location)
        suffix = text.substring(from: end)
        composed = draft
    }

    /// The engine's transcript so far. Returns the box's new text, or nil to
    /// leave the box as it is.
    mutating func update(transcript: String, draft: String) -> String? {
        guard isActive else { return nil }
        if draft != composed {
            // The user typed in the box: keep their text, and add only words
            // heard from now on, after it.
            prefix = draft
            suffix = ""
            heard = transcript
            composed = draft
            return nil
        }
        let words: Substring
        if heard.isEmpty {
            words = Substring(transcript)
        } else if transcript.hasPrefix(heard) {
            words = transcript.dropFirst(heard.count)
        } else {
            return nil
        }
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let next = Self.insert(trimmed, prefix: prefix, suffix: suffix)
        guard next != composed else { return nil }
        composed = next
        return next
    }

    /// Tapped off, or Esc: the engine finishes its last pass.
    mutating func stop() {
        if phase == .listening { phase = .finishing }
    }

    /// The engine ended: its final words, then idle.
    mutating func finish(transcript: String, draft: String) -> String? {
        let text = update(transcript: transcript, draft: draft)
        self = AgentChatDictation()
        return text
    }

    /// Ends without taking any later words (the message was sent).
    mutating func cancel() {
        self = AgentChatDictation()
    }

    /// `words` between `prefix` and `suffix`, a space apart from each.
    static func insert(_ words: String, prefix: String, suffix: String) -> String {
        var text = prefix
        if let last = prefix.last, !last.isWhitespace { text += " " }
        text += words
        if let first = suffix.first, !first.isWhitespace, !first.isPunctuation { text += " " }
        return text + suffix
    }
}

/// Whether the mic in the text box can start dictation, and why not.
enum AgentChatDictationAvailability: Equatable {
    case available
    case unavailable(String)

    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// What the chat needs of the speech engine: `STTEngine` in the app, a fake in tests.
protocol AgentChatDictationSource: AnyObject {
    var dictationUnavailableReason: String? { get }
    var isDictating: Bool { get }
    var dictationTranscript: String { get }
    var dictationLevel: Float { get }
    func beginDictation() -> Bool
    func endDictation()
}

extension STTEngine: AgentChatDictationSource {}

/// RR-639: a text box outside the agents' chats that dictates with the same
/// mic, so there is still one dictation at a time. It reads and writes its own draft.
struct AgentChatDictationBox {
    let read: () -> String
    let write: (String) -> Void
}

extension AgentChatModel {
    /// The mic button: starts dictation into `agent`'s box at `selection`, or stops it.
    func toggleDictation(for agent: SessionAgent, selection: NSRange?) {
        toggleDictation(into: .agent(agent), selection: selection)
    }

    /// RR-639: the mic button of the text box `id`, whose draft `box` holds.
    func toggleDictation(box id: String, _ box: AgentChatDictationBox, selection: NSRange?) {
        if !dictation.isActive { dictationBoxes[id] = box }
        toggleDictation(into: .box(id), selection: selection)
    }

    private func toggleDictation(into target: AgentChatDictation.Target, selection: NSRange?) {
        if dictation.isActive {
            stopDictation()
            return
        }
        syncDictation()
        guard dictationAvailability == .available, let source = dictationSource().source,
              source.beginDictation() else {
            syncDictation()
            return
        }
        dictation.start(target: target, draft: draft(for: target), selection: selection)
    }

    /// Tapped off, Esc, or another agent shown: the last words still land.
    func stopDictation() {
        guard dictation.phase == .listening else { return }
        dictation.stop()
        dictationSource().source?.endDictation()
    }

    /// The message was sent: the microphone closes and nothing more is added.
    func cancelDictation() {
        guard dictation.isActive else { return }
        dictationSource().source?.endDictation()
        dictation.cancel()
        dictationLevel = 0
    }

    /// Follows the engine: the mic's availability, the words, the level. The
    /// app calls it with its speech poll, 20 times a second while a session runs.
    func syncDictation() {
        let (source, reason) = dictationSource()
        let availability: AgentChatDictationAvailability
        if let reason = reason ?? (source?.isDictating == true ? nil : source?.dictationUnavailableReason) {
            availability = .unavailable(reason)
        } else {
            availability = source == nil ? .unavailable("Speech-to-text is not running.") : .available
        }
        if dictationAvailability != availability { dictationAvailability = availability }

        guard dictation.isActive, let target = dictation.target else {
            if dictationLevel != 0 { dictationLevel = 0 }
            return
        }
        let draft = draft(for: target)
        guard let source, source.isDictating else {
            if let text = dictation.finish(transcript: source?.dictationTranscript ?? "", draft: draft) {
                setDraft(text, for: target)
            }
            dictationLevel = 0
            return
        }
        if let text = dictation.update(transcript: source.dictationTranscript, draft: draft) {
            setDraft(text, for: target)
        }
        let level = source.dictationLevel
        if abs(level - dictationLevel) > 0.01 { dictationLevel = level }
    }

    private func draft(for target: AgentChatDictation.Target) -> String {
        switch target {
        case .agent(let agent): return drafts[agent] ?? ""
        case .box(let id): return dictationBoxes[id]?.read() ?? ""
        }
    }

    private func setDraft(_ text: String, for target: AgentChatDictation.Target) {
        switch target {
        case .agent(let agent): drafts[agent] = text
        case .box(let id): dictationBoxes[id]?.write(text)
        }
    }
}
