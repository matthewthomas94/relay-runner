import Foundation

/// RR-641: what the person did on a panel card.
enum AgentPanelAction: Equatable {
    /// Pick a row, by its index in the panel the card shows.
    case row(Int)
    /// Show a tab, by its index.
    case tab(Int)
    /// Slide a chooser to an option, by its index.
    case choose(Int)
    /// Press keys once: a footer button, Esc, Enter.
    case keys([UInt8])
}

/// RR-641: the next key towards what the person asked of a panel, worked
/// out afresh from each screen, so headers the highlight skips, a list that
/// scrolls and focus in the tab bar or the search need no special case.
enum AgentPanelPlan {
    enum Goal: Equatable {
        /// A row by its words: the nth with that label and detail.
        case row(label: String, detail: String?, occurrence: Int)
        case tab(String)
        case choose(String)
        case keys([UInt8])
    }

    enum Step: Equatable {
        enum Purpose: Equatable {
            /// Moves the keyboard into the list or the tab bar.
            case focus
            /// Moves the highlight, the tab or the slider one step.
            case move
            /// The key that does what was asked.
            case last
        }

        case press([UInt8], Purpose)
        case done
        case unreachable
    }

    static func goal(_ action: AgentPanelAction, on panel: AgentPanel) -> Goal? {
        switch action {
        case .row(let index):
            guard panel.rows.indices.contains(index), !panel.rows[index].disabled else { return nil }
            let row = panel.rows[index]
            let occurrence = panel.rows[..<index].filter { $0.label == row.label && $0.detail == row.detail }.count
            return .row(label: row.label, detail: row.detail, occurrence: occurrence)
        case .tab(let index):
            guard panel.tabs.indices.contains(index) else { return nil }
            return .tab(panel.tabs[index])
        case .choose(let index):
            guard let chooser = panel.chooser, chooser.options.indices.contains(index) else { return nil }
            return .choose(chooser.options[index])
        case .keys(let keys):
            return keys.isEmpty ? nil : .keys(keys)
        }
    }

    static func next(_ goal: Goal, on panel: AgentPanel) -> Step {
        switch goal {
        case .keys(let keys):
            return .press(keys, .last)
        case .row(let label, let detail, let occurrence):
            let matches = panel.rows.indices.filter { panel.rows[$0].label == label && panel.rows[$0].detail == detail }
            guard occurrence < matches.count, let at = panel.highlighted else { return .unreachable }
            let target = matches[occurrence]
            // From the tab bar or the search, Down moves into the list.
            guard panel.listFocused else { return .press(AgentPromptPlan.down, .focus) }
            if at == target { return .press(panel.activateKeys(for: panel.rows[target]), .last) }
            return .press(target > at ? AgentPromptPlan.down : AgentPromptPlan.up, .move)
        case .tab(let title):
            guard let target = panel.tabs.firstIndex(of: title), let active = panel.activeTab else { return .unreachable }
            if active == target { return .done }
            let sideways = target > active ? AgentPromptPlan.right : AgentPromptPlan.left
            if panel.tabsFocused || panel.verb(for: "←/→")?.hasPrefix("switch") == true { return .press(sideways, .move) }
            if panel.verb(for: "tab")?.hasPrefix("switch") == true { return .press([9], .move) }
            // "↑ to switch tabs": from the search, Up reaches the tab bar.
            if panel.verb(for: "↑")?.hasPrefix("switch") == true { return .press(AgentPromptPlan.up, .focus) }
            return .press(sideways, .move)
        case .choose(let option):
            guard let chooser = panel.chooser, let target = chooser.options.firstIndex(of: option) else {
                return .unreachable
            }
            if chooser.selected == target { return .done }
            return .press(target > chooser.selected ? AgentPromptPlan.right : AgentPromptPlan.left, .move)
        }
    }

    /// What a move or focus key must change before the next key is sent.
    struct Focus: Equatable {
        let title: String
        let highlighted: Int?
        let highlightedLabel: String?
        let listFocused: Bool
        let activeTab: Int?
        let tabsFocused: Bool
        let selected: Int?
        let fieldFocused: Bool?

        init(_ panel: AgentPanel) {
            title = panel.title
            highlighted = panel.highlighted
            highlightedLabel = panel.highlighted.map { panel.rows[$0].label }
            listFocused = panel.listFocused
            activeTab = panel.activeTab
            tabsFocused = panel.tabsFocused
            selected = panel.chooser?.selected
            fieldFocused = panel.field?.focused
        }
    }
}

/// RR-641: sends the keys for one panel action, a key at a time, reading
/// the screen after each until it shows the key took effect, and hands each
/// new screen to the card as it comes.
final class AgentPanelDriver {
    enum Outcome: Equatable {
        /// What was asked is done.
        case done
        /// The panel closed, or something else replaced it.
        case closed
        /// The screen showed no panel to act on; nothing was sent.
        case stale
        /// A key could not be sent, never took effect, or the panel could
        /// not reach what was asked.
        case failed
    }

    static let stepTimeout: TimeInterval = 1.5
    static let pollInterval: TimeInterval = 0.03
    static let maxPresses = 60

    private let terminal: AgentPromptTerminal
    private let action: AgentPanelAction
    private let now: () -> Date
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private var goal: AgentPanelPlan.Goal?
    private var moveKeys: [UInt8]?
    private var onChange: ((AgentPrompt?) -> Void)?
    private var completion: ((Outcome) -> Void)?
    private(set) var sent: [[UInt8]] = []

    init(terminal: AgentPromptTerminal, action: AgentPanelAction,
         now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         }) {
        self.terminal = terminal
        self.action = action
        self.now = now
        self.schedule = schedule
    }

    func start(onChange: @escaping (AgentPrompt?) -> Void, completion: @escaping (Outcome) -> Void) {
        self.onChange = onChange
        self.completion = completion
        let read = self.read()
        guard read.readable else { return finish(.failed) }
        guard let panel = read.prompt?.panel else { return finish(.stale) }
        guard let goal = AgentPanelPlan.goal(action, on: panel) else { return finish(.failed) }
        self.goal = goal
        advance(panel)
    }

    private func advance(_ panel: AgentPanel) {
        guard let goal, sent.count < Self.maxPresses else { return finish(.failed) }
        switch AgentPanelPlan.next(goal, on: panel) {
        case .done:
            finish(.done)
        case .unreachable:
            finish(.failed)
        case .press(let keys, let purpose):
            if purpose == .move {
                // Turning back means the highlight passed what was asked:
                // a heading or a line it never lands on.
                if let moveKeys, moveKeys != keys { return finish(.failed) }
                moveKeys = keys
            }
            guard terminal.sendPromptKeys(keys) else { return finish(.failed) }
            sent.append(keys)
            wait(after: panel, purpose: purpose, seen: nil, until: now().addingTimeInterval(Self.stepTimeout))
        }
    }

    /// Polls until the screen shows the key took effect, the same way on two
    /// reads in a row so a screen caught mid-draw is never acted on.
    private func wait(after before: AgentPanel, purpose: AgentPanelPlan.Step.Purpose, seen: AgentPrompt??,
                      until deadline: Date) {
        schedule(Self.pollInterval) { [self] in
            let read = self.read()
            var candidate: AgentPrompt?? = nil
            if read.readable {
                let panel = read.prompt?.panel
                let changed: Bool
                switch purpose {
                case .last: changed = panel != before
                case .focus, .move: changed = panel.map { AgentPanelPlan.Focus($0) != AgentPanelPlan.Focus(before) } ?? true
                }
                if changed {
                    if let seen, seen == read.prompt {
                        onChange?(read.prompt)
                        guard let panel else { return finish(.closed) }
                        return purpose == .last ? finish(.done) : advance(panel)
                    }
                    candidate = .some(read.prompt)
                }
            }
            if now() >= deadline { return finish(purpose == .last ? .done : .failed) }
            wait(after: before, purpose: purpose, seen: candidate, until: deadline)
        }
    }

    private func read() -> (readable: Bool, prompt: AgentPrompt?) {
        guard let style = terminal.promptStyle, let screen = terminal.readPromptScreen() else { return (false, nil) }
        return (true, AgentPrompt.parse(screen, style: style))
    }

    private func finish(_ outcome: Outcome) {
        let completion = self.completion
        self.completion = nil
        onChange = nil
        completion?(outcome)
    }
}
