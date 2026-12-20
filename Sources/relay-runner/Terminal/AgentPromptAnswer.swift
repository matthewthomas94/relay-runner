import Foundation

/// RR-636: what the person chose on a prompt card.
enum AgentPromptAction: Equatable {
    case allow
    case allowForSession
    case deny
    /// A single-choice option, or "Submit answers" on the submit step, by
    /// the provider's number.
    case choose(Int)
    /// Tick or untick a multi-select option.
    case toggle(Int)
    /// The person's own answer, typed into the provider's free-text option.
    case other(String)
    /// "Chat about this", where the provider offers it.
    case chat
    /// Submit a multi-select question, or move on to the next question.
    case next
    /// Back to the previous question.
    case back
    /// Leave a picker as Escape does.
    case cancel
}

/// One key press the chat sends, and what the screen must show after it.
struct AgentPromptStep: Equatable {
    enum Expectation: Equatable {
        /// The prompt is gone: the answer was taken.
        case closed
        /// The same prompt with this option, or the action row, highlighted.
        case highlighted(Int)
        /// The same prompt, typing into its free-text option.
        case editingOther
        /// The same prompt with this option ticked or not.
        case checked(Int, Bool)
        /// The same prompt showing this question tab.
        case tab(Int)
        /// Whatever the provider shows next: a picker's Enter may close it,
        /// change a value in place or open another list.
        case settled
    }

    let keys: [UInt8]
    let expect: Expectation
}

/// RR-636: the key presses that answer a prompt, as the person would press
/// them in the terminal. Each provider's keys come from its recorded or
/// published screens: Claude Code's digits pick an option at once, its
/// arrows move the highlight, Space ticks and Enter takes the highlighted
/// row; Codex's approval options take the letter drawn beside them.
enum AgentPromptPlan {
    static let up: [UInt8] = [27, 91, 65]
    static let down: [UInt8] = [27, 91, 66]
    static let right: [UInt8] = [27, 91, 67]
    static let left: [UInt8] = [27, 91, 68]
    static let space: [UInt8] = [32]
    static let enter: [UInt8] = [13]

    /// The steps for `action` on the prompt as it is now; nil when the
    /// prompt has no such answer or cannot take one from the chat now.
    static func steps(_ action: AgentPromptAction, for prompt: AgentPrompt) -> [AgentPromptStep]? {
        switch prompt.kind {
        case .permission(let permission): return steps(action, permission: permission)
        case .question(let question): return steps(action, question: question)
        case .picker(let picker): return steps(action, picker: picker)
        // RR-641: a panel card drives the panel through `AgentPanelDriver`;
        // one that is a single list also answers as a picker.
        case .panel(let panel): return panel.picker.flatMap { steps(action, picker: $0) }
        }
    }

    private static func steps(_ action: AgentPromptAction, picker: AgentPickerPrompt) -> [AgentPromptStep]? {
        switch action {
        case .choose(let position):
            guard picker.options.contains(where: { $0.position == position }) else { return nil }
            var steps: [AgentPromptStep] = []
            var at = picker.highlighted
            while at != position {
                at += position > at ? 1 : -1
                steps.append(AgentPromptStep(keys: position > picker.highlighted ? down : up, expect: .highlighted(at)))
            }
            return steps + [AgentPromptStep(keys: enter, expect: .settled)]
        case .cancel:
            return [AgentPromptStep(keys: [27], expect: .settled)]
        case .other(let text):
            let words = text.components(separatedBy: .newlines).joined(separator: " ")
            guard picker.searchable, !words.isEmpty else { return nil }
            return [AgentPromptStep(keys: Array(words.utf8), expect: .settled)]
        default:
            return nil
        }
    }

    private static func steps(_ action: AgentPromptAction, permission: AgentPermissionPrompt) -> [AgentPromptStep]? {
        // Keys typed into an option the person is amending would become text.
        guard !permission.amending else { return nil }
        let option: AgentPromptOption?
        switch action {
        case .allow: option = permission.allow
        case .allowForSession: option = permission.session
        case .deny: option = permission.deny
        default: option = nil
        }
        return option.map { [AgentPromptStep(keys: $0.key, expect: .closed)] }
    }

    private static func steps(_ action: AgentPromptAction, question: AgentQuestionPrompt) -> [AgentPromptStep]? {
        // After the last question a choice ends the prompt; before it, the
        // provider moves on to the next tab.
        let answered: AgentPromptStep.Expectation = question.tabs == nil || question.isSubmitStep
            ? .closed : .tab((question.currentTab ?? 0) + 1)
        switch action {
        case .choose(let number):
            guard !question.multiSelect, !question.editingOther, (1...9).contains(number),
                  question.options.contains(where: { $0.number == number }) else { return nil }
            return [AgentPromptStep(keys: Array(String(number).utf8), expect: answered)]
        case .chat:
            guard let chat = question.chat, !question.editingOther, chat.number <= 9 else { return nil }
            return [AgentPromptStep(keys: Array(String(chat.number).utf8), expect: .closed)]
        case .toggle(let number):
            guard question.multiSelect, let option = question.options.first(where: { $0.number == number }),
                  let checked = option.checked else { return nil }
            return move(from: question, to: number) + [AgentPromptStep(keys: space, expect: .checked(number, !checked))]
        case .other(let text):
            let words = text.components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            guard let other = question.other, question.otherText == nil, !question.isSubmitStep,
                  !words.isEmpty else { return nil }
            var steps = move(from: question, to: other.number)
            if question.multiSelect {
                // Typing ticks the option; the question is then submitted as usual.
                steps.append(AgentPromptStep(keys: Array(words.utf8), expect: .checked(other.number, true)))
                guard let next = submitOrNext(question, from: other.number) else { return nil }
                return steps + next
            }
            steps.append(AgentPromptStep(keys: Array(words.utf8), expect: .editingOther))
            steps.append(AgentPromptStep(keys: enter, expect: answered))
            return steps
        case .next:
            guard question.multiSelect || (question.currentTab != nil && !question.isSubmitStep) else { return nil }
            return submitOrNext(question, from: question.highlighted)
        case .back:
            guard let tab = question.currentTab, tab > 0 else { return nil }
            // In the free-text option, Left moves the caret instead.
            var steps: [AgentPromptStep] = []
            if question.editingOther, let other = question.other, other.number > 1 {
                steps.append(AgentPromptStep(keys: up, expect: .highlighted(other.number - 1)))
            }
            return steps + [AgentPromptStep(keys: left, expect: .tab(tab - 1))]
        case .cancel:
            // "Esc to cancel": the question closes unanswered (user, 2026-12-20).
            return [AgentPromptStep(keys: [27], expect: .closed)]
        case .allow, .allowForSession, .deny:
            return nil
        }
    }

    /// Down or Up, one row a press, until `target` is highlighted. Landing on
    /// the free-text option starts typing into it.
    private static func move(from question: AgentQuestionPrompt, to target: Int) -> [AgentPromptStep] {
        var steps: [AgentPromptStep] = []
        var at = question.highlighted
        while at != target {
            at += target > at ? 1 : -1
            let expect: AgentPromptStep.Expectation = at == question.other?.number ? .editingOther : .highlighted(at)
            steps.append(AgentPromptStep(keys: target > question.highlighted ? down : up, expect: expect))
        }
        return steps
    }

    /// A multi-select question's Submit row (one question), or the next tab.
    private static func submitOrNext(_ question: AgentQuestionPrompt, from highlighted: Int) -> [AgentPromptStep]? {
        if let tab = question.currentTab {
            guard !question.isSubmitStep else { return nil }
            var steps: [AgentPromptStep] = []
            // Right moves the caret while typing, so leave the free-text option first.
            if highlighted == question.other?.number, let other = question.other, other.number > 1 {
                steps.append(AgentPromptStep(keys: up, expect: .highlighted(other.number - 1)))
            }
            return steps + [AgentPromptStep(keys: right, expect: .tab(tab + 1))]
        }
        guard question.actionRow == "Submit", let row = question.actionRowNumber else { return nil }
        var steps: [AgentPromptStep] = []
        var at = highlighted
        while at < row {
            at += 1
            let expect: AgentPromptStep.Expectation = at == question.other?.number ? .editingOther : .highlighted(at)
            steps.append(AgentPromptStep(keys: down, expect: expect))
        }
        return steps + [AgentPromptStep(keys: enter, expect: .closed)]
    }

    /// Whether `prompt`, read after a step, shows what the step expects of
    /// the prompt whose fingerprint is `fingerprint`.
    static func holds(_ expectation: AgentPromptStep.Expectation, on prompt: AgentPrompt?, fingerprint: String) -> Bool {
        if expectation == .settled { return true }
        guard let prompt, prompt.fingerprint == fingerprint else { return expectation == .closed }
        switch expectation {
        case .closed:
            return false
        case .highlighted(let number):
            return prompt.question?.highlighted == number && prompt.question?.editingOther == false
                || prompt.permission?.highlighted == number || prompt.picker?.highlighted == number
        case .editingOther:
            return prompt.question?.editingOther == true
        case .checked(let number, let checked):
            return prompt.question?.allOptions.first(where: { $0.number == number })?.checked == checked
        case .tab(let tab):
            return prompt.question?.currentTab == tab
        case .settled:
            return true
        }
    }
}

/// RR-636: the terminal a card answers through.
protocol AgentPromptTerminal: AnyObject {
    /// The provider whose screens this terminal shows.
    var promptStyle: RelayPromptLayout.Style? { get }
    /// The screen as the provider drew it; nil when it cannot be read now.
    func readPromptScreen() -> AgentPromptScreen?
    /// Writes keys to the provider as the person's own presses; false when
    /// they cannot be written now.
    func sendPromptKeys(_ keys: [UInt8]) -> Bool
    /// The chat closed a question with Escape, which ends the provider's turn.
    func noteQuestionSkipped()
}

extension AgentPromptTerminal {
    func noteQuestionSkipped() {}
}

/// RR-636: sends one answer's steps, reading the screen before each step so
/// a key never lands on another prompt, and after it until the screen shows
/// what the step expects.
final class AgentPromptResponder {
    enum Outcome: Equatable {
        /// Every step was taken and the screen showed each one.
        case done
        /// The screen no longer showed the card's prompt; nothing was sent.
        case stale
        /// A step could not be sent, or the screen never showed it.
        case failed
    }

    static let stepTimeout: TimeInterval = 2
    static let pollInterval: TimeInterval = 0.05

    private let terminal: AgentPromptTerminal
    private let fingerprint: String
    private let action: AgentPromptAction
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var completion: ((Outcome) -> Void)?
    private var steps: [AgentPromptStep] = []
    private(set) var sent: [[UInt8]] = []

    init(terminal: AgentPromptTerminal, fingerprint: String, action: AgentPromptAction,
         now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.terminal = terminal
        self.fingerprint = fingerprint
        self.action = action
        self.now = now
        self.schedule = schedule
    }

    /// Plans the answer on the screen as it is now and sends it.
    func start(completion: @escaping (Outcome) -> Void) {
        self.completion = completion
        guard let style = terminal.promptStyle, let screen = terminal.readPromptScreen() else { return finish(.failed) }
        guard let prompt = AgentPrompt.parse(screen, style: style), prompt.fingerprint == fingerprint else {
            return finish(.stale)
        }
        guard let steps = AgentPromptPlan.steps(action, for: prompt), !steps.isEmpty else { return finish(.failed) }
        self.steps = steps
        send(0, checked: prompt)
    }

    private func send(_ index: Int, checked prompt: AgentPrompt?) {
        guard index < steps.count else { return finish(.done) }
        // Before every key: the card's prompt, still on screen.
        guard let prompt, prompt.fingerprint == fingerprint else { return finish(index == 0 ? .stale : .failed) }
        let step = steps[index]
        guard terminal.sendPromptKeys(step.keys) else { return finish(.failed) }
        sent.append(step.keys)
        wait(for: index, until: now().addingTimeInterval(Self.stepTimeout))
    }

    private func wait(for index: Int, until deadline: Date) {
        schedule(Self.pollInterval) { [self] in
            // A screen that cannot be read now says nothing either way.
            let read = self.read()
            let prompt = read.prompt
            if read.readable, AgentPromptPlan.holds(steps[index].expect, on: prompt, fingerprint: fingerprint) {
                if index + 1 == steps.count { return finish(.done) }
                send(index + 1, checked: prompt)
            } else if now() >= deadline {
                finish(.failed)
            } else {
                wait(for: index, until: deadline)
            }
        }
    }

    private func read() -> (readable: Bool, prompt: AgentPrompt?) {
        guard let style = terminal.promptStyle, let screen = terminal.readPromptScreen() else { return (false, nil) }
        return (true, AgentPrompt.parse(screen, style: style))
    }

    private func finish(_ outcome: Outcome) {
        let completion = self.completion
        self.completion = nil
        completion?(outcome)
    }
}
