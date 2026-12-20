import Foundation

/// RR-636: a prompt the chat shows as a card while the provider waits on it.
struct AgentPromptCard: Equatable {
    /// The prompt as the screen last showed it.
    var prompt: AgentPrompt
    /// An answer from the chat is on its way.
    var isSending = false
    /// Why the last answer from the chat was not sent.
    var notice: String?
    /// What the person has typed into the card's "Something else" field.
    var otherDraft = ""
    /// RR-641: the title of the panel the card opened on, for its record.
    var panelTitle: String?
    /// RR-641: the last row picked from the card, for its record.
    var panelChoice: String?
    /// RR-641: what the chat box has typed into the panel's field so far.
    var panelTyped = ""
}

/// RR-636: follows one agent's screen and says when a prompt card opens,
/// changes or closes. A prompt opens once two reads in a row show it, so a
/// screen caught mid-draw never raises a card. It closes when the provider's
/// own input box is back, when another prompt replaces it, or when no prompt
/// has been readable for `missingLimit` reads.
struct AgentPromptTracker: Equatable {
    enum Change: Equatable {
        case opened(AgentPrompt)
        case updated(AgentPrompt)
        case closed(AgentPrompt)
    }

    static let missingLimit = 3
    /// How long a closed prompt stays closed when the screen shows it again,
    /// as a redraw can for a moment after it is answered: without this the
    /// card came back and closed twice, leaving a second record.
    static let reopenQuiet: TimeInterval = 30

    private(set) var open: AgentPrompt?
    private var candidate: AgentPrompt?
    private var missing = 0
    private struct Closed: Equatable { let fingerprint: String; let at: Date }
    private var closed: Closed?

    /// Whether a prompt is showing, or about to: the banner stays away.
    var isTracking: Bool { open != nil || candidate != nil }
    /// A prompt was read once and waits for a second read to open.
    var isConfirming: Bool { open == nil && candidate != nil }

    /// Takes one read: the prompt parsed from the screen, whether the screen
    /// could be read at all, and whether the provider's input box is back.
    mutating func update(_ prompt: AgentPrompt?, readable: Bool, inputBoxShown: Bool,
                         now: Date = Date()) -> [Change] {
        guard readable else { return [] }
        var changes: [Change] = []
        if let prompt {
            missing = 0
            if open == nil, let closed, closed.fingerprint == prompt.fingerprint,
               now.timeIntervalSince(closed.at) < Self.reopenQuiet {
                candidate = nil
                return changes
            }
            if let current = open {
                if current.fingerprint == prompt.fingerprint {
                    if current != prompt {
                        open = prompt
                        changes.append(.updated(prompt))
                    }
                    return changes
                }
                open = nil
                closed = Closed(fingerprint: current.fingerprint, at: now)
                changes.append(.closed(current))
            }
            if candidate?.fingerprint == prompt.fingerprint {
                candidate = nil
                open = prompt
                changes.append(.opened(prompt))
            } else {
                candidate = prompt
            }
            return changes
        }
        candidate = nil
        guard let current = open else { return changes }
        missing += 1
        if inputBoxShown || missing >= Self.missingLimit {
            open = nil
            missing = 0
            closed = Closed(fingerprint: current.fingerprint, at: now)
            changes.append(.closed(current))
        }
        return changes
    }

    /// A command was just sent: a menu it opens is new, even one closed a
    /// moment ago (user, 2026-12-20: a second /model went to the terminal).
    mutating func forgetClosed() {
        closed = nil
    }

    /// The chat answered the open prompt and saw it close.
    mutating func reset(now: Date = Date()) {
        if let open { closed = Closed(fingerprint: open.fingerprint, at: now) }
        open = nil
        candidate = nil
        missing = 0
    }
}

/// RR-636: the row a closed card leaves in the chat, such as
/// "Allowed · swift test".
enum AgentPromptRecord {
    /// What an answer from the chat records.
    static func chatAnswer(_ action: AgentPromptAction, on prompt: AgentPrompt)
        -> (text: String, kind: AgentChatMessage.StatusKind)? {
        if let permission = prompt.permission {
            let subject = Self.subject(permission)
            switch action {
            case .allow: return ("Allowed · \(subject)", .allowed)
            case .allowForSession: return ("Allowed for this session · \(subject)", .allowed)
            case .deny: return ("Denied · \(subject)", .denied)
            default: return nil
            }
        }
        if let picker = prompt.picker {
            guard case .choose(let position) = action,
                  let option = picker.options.first(where: { $0.position == position }) else { return nil }
            return ("\(picker.title) · \(option.label)", .answered)
        }
        guard let question = prompt.question else { return nil }
        switch action {
        case .choose(let number) where question.isSubmitStep:
            guard question.options.first(where: { $0.number == number })?.label == "Submit answers" else {
                return ("Cancelled the questions", .denied)
            }
            return ("Answered · \(question.summary.map(Self.collapsed).joined(separator: "; "))", .answered)
        case .choose(let number):
            return question.options.first { $0.number == number }.map { ("Answered · \($0.label)", .answered) }
        case .other(let text):
            if question.multiSelect {
                let ticked = question.options.filter { $0.checked == true }.map(\.label)
                return ("Answered · \((ticked + [text]).joined(separator: ", "))", .answered)
            }
            return ("Answered · \(text)", .answered)
        case .next:
            var ticked = question.options.filter { $0.checked == true }.map(\.label)
            if question.other?.checked == true, let text = question.otherText { ticked.append(text) }
            return ("Answered · \(ticked.isEmpty ? "nothing ticked" : ticked.joined(separator: ", "))", .answered)
        case .chat:
            return ("Chose to chat about it instead", .answered)
        case .cancel:
            return ("Skipped", .answered)
        default:
            return nil
        }
    }

    /// RR-641: what a panel card leaves when the panel closes, such as
    /// "Theme · Light mode" or "MCP servers · closed".
    static func panelClosed(title: String, choice: String?) -> (text: String, kind: AgentChatMessage.StatusKind) {
        ("\(title) · \(choice ?? "closed")", .answered)
    }

    /// What a prompt answered in the terminal records, read from the screen
    /// the provider shows after it. Without evidence of the answer, it says
    /// only that the terminal answered.
    static func terminalAnswer(_ prompt: AgentPrompt, screen: AgentPromptScreen?)
        -> (text: String, kind: AgentChatMessage.StatusKind) {
        let rows = screen?.rows ?? []
        if let permission = prompt.permission {
            let subject = Self.subject(permission)
            switch prompt.style {
            case .claude:
                // A refused call: "⎿  Interrupted · What should Claude do instead?" under it.
                let needle = String(permission.subject.components(separatedBy: "\n")[0].prefix(30))
                if let shown = rows.lastIndex(where: { $0.contains(needle) }) {
                    let after = rows[(shown + 1)...]
                    let refused = after.contains { $0.contains("What should Claude do instead?") || $0.contains("User rejected") }
                    return refused ? ("Denied · \(subject)", .denied) : ("Allowed · \(subject)", .allowed)
                }
            case .codex:
                // "✔ You approved codex to run …" or "✗ You canceled the request to run …".
                if let row = rows.last(where: { $0.contains("✔ You approved") || $0.contains("✗ You ") }) {
                    return row.contains("✔ You approved") ? ("Allowed · \(subject)", .allowed) : ("Denied · \(subject)", .denied)
                }
            }
            return ("Answered in the terminal · \(subject)", .answered)
        }
        // "⏺ Answered Claude's questions:" and one "⎿  · Question → Answer" row each.
        if let start = rows.lastIndex(where: { $0.contains("Answered Claude's questions") }) {
            let answers = rows[(start + 1)...].compactMap { row -> String? in
                guard let arrow = row.range(of: " → ") else { return nil }
                return String(row[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            if !answers.isEmpty { return ("Answered · \(answers.joined(separator: "; "))", .answered) }
        }
        return ("Answered in the terminal", .answered)
    }

    /// The part of a request a record names: the command's first line, the
    /// file's name, the URL or the tool.
    static func subject(_ permission: AgentPermissionPrompt) -> String {
        let first = permission.subject.components(separatedBy: "\n")[0]
        let text: String
        switch permission.action {
        case .edit, .write: text = (first as NSString).lastPathComponent
        default: text = first
        }
        return text.count > 80 ? String(text.prefix(79)) + "…" : text
    }

    private static func collapsed(_ row: String) -> String {
        row.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }
}

/// RR-636: what each card says, in the person's words.
enum AgentPromptText {
    static func title(_ permission: AgentPermissionPrompt, agent: String) -> String {
        switch permission.action {
        case .command: return "\(agent) wants to run a command"
        case .edit: return "\(agent) wants to edit a file"
        case .write: return "\(agent) wants to create a file"
        case .fetch: return "\(agent) wants to fetch a web page"
        case .tool: return "\(agent) wants to use a tool"
        }
    }

    /// The text box's placeholder while a card waits.
    static func placeholder(_ prompt: AgentPrompt, agent: String) -> String {
        // RR-641: the text box types into a panel's field, named here.
        if let panel = prompt.panel {
            guard let field = panel.field else { return "Arrow keys and Return work in the panel; Esc closes it" }
            switch field.kind {
            case .search: return field.placeholder ?? "Type to search"
            case .input:
                let name = [field.label, field.placeholder].compactMap { $0 }.joined(separator: ": ")
                return name.isEmpty ? "Type into the panel" : name
            }
        }
        if let picker = prompt.picker { return picker.searchable ? "Type to search" : "Message \(agent)" }
        return prompt.permission != nil ? "Or tell \(agent) what to do instead" : "Or type an answer"
    }
}
