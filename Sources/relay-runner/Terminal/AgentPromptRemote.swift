import Foundation
import RelayRemoteProtocol

/// RR-644: a chat card as the Relay Remote phone draws it (`prompt_card`),
/// and a phone's `prompt_answer` as the card's own buttons and text box
/// would answer it. Nothing here sends keys: the chat's handlers do, so an
/// answer from the phone and a click on the Mac can never disagree.
enum AgentPromptRemote {
    /// What a phone's answer does, in the Mac chat's terms.
    enum Resolution: Equatable {
        /// A card button: `AgentChatModel.answerPrompt`. `insteadMessage`
        /// follows a denial, as the Mac's text box sends it.
        case prompt(AgentPromptAction, insteadMessage: String?)
        /// The question's "Something else" field, then its answer.
        case other(String)
        /// A panel row, tab, slider or key: `AgentChatModel.actOnPanel`.
        case panel(AgentPanelAction)
        /// The panel's field, typed from the chat box, then Return.
        case panelText(String)
    }

    /// The card as the phone draws it, with `id` as its `card_id`.
    static func card(_ card: AgentPromptCard, agent: SessionAgent, id: String) -> PromptCard {
        var wire: PromptCard
        switch card.prompt.kind {
        case .permission(let permission): wire = self.permission(permission, agent: agent)
        case .question(let question): wire = self.question(question, agent: agent)
        case .picker(let picker): wire = self.picker(picker)
        case .panel(let panel): wire = self.panel(panel)
        }
        wire.agent = agent.slug
        wire.cardId = id
        wire.sending = card.isSending ? true : nil
        wire.notice = card.notice
        return wire
    }

    /// What `answer` asks of `card`, or nil when the card offers no such answer.
    static func resolve(_ answer: PromptAnswer, on card: AgentPromptCard) -> Resolution? {
        let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch card.prompt.kind {
        case .permission(let permission):
            switch answer.action {
            case "allow": return .prompt(.allow, insteadMessage: nil)
            case "allow_session" where permission.session != nil: return .prompt(.allowForSession, insteadMessage: nil)
            case "deny": return .prompt(.deny, insteadMessage: nil)
            case "instead" where !text.isEmpty: return .prompt(.deny, insteadMessage: text)
            default: return nil
            }
        case .question(let question):
            if let row = answer.row {
                guard !question.isSubmitStep, question.options.indices.contains(row) else { return nil }
                let number = question.options[row].number
                return .prompt(question.multiSelect ? .toggle(number) : .choose(number), insteadMessage: nil)
            }
            switch answer.action {
            case "other" where !text.isEmpty && question.other != nil: return .other(text)
            case "chat" where question.chat != nil: return .prompt(.chat, insteadMessage: nil)
            case "next": return .prompt(.next, insteadMessage: nil)
            case "back": return .prompt(.back, insteadMessage: nil)
            case "submit":
                guard let submit = question.options.first(where: { $0.label == "Submit answers" }) else { return nil }
                return .prompt(.choose(submit.number), insteadMessage: nil)
            default: return nil
            }
        case .picker(let picker):
            if let row = answer.row {
                guard picker.options.indices.contains(row) else { return nil }
                return .prompt(.choose(picker.options[row].position), insteadMessage: nil)
            }
            switch answer.action {
            case "cancel": return .prompt(.cancel, insteadMessage: nil)
            case "search" where picker.searchable && !text.isEmpty: return .prompt(.other(text), insteadMessage: nil)
            default: return nil
            }
        case .panel(let panel):
            if let row = answer.row { return panel.rows.indices.contains(row) ? .panel(.row(row)) : nil }
            if let tab = answer.tab { return panel.tabs.indices.contains(tab) ? .panel(.tab(tab)) : nil }
            if let option = answer.option {
                return panel.chooser?.options.indices.contains(option) == true ? .panel(.choose(option)) : nil
            }
            guard let action = answer.action else { return nil }
            if action == "type" { return panel.field != nil ? .panelText(answer.text ?? "") : nil }
            return panelKeys(action, panel: panel).map { .panel(.keys($0)) }
        }
    }

    // MARK: Each kind

    private static func permission(_ permission: AgentPermissionPrompt, agent: SessionAgent) -> PromptCard {
        var actions = [PromptCardAction(id: "allow", title: "Allow", primary: true)]
        if let title = permission.sessionTitle { actions.append(PromptCardAction(id: "allow_session", title: title)) }
        actions.append(PromptCardAction(id: "deny", title: "Deny"))
        return PromptCard(agent: agent.slug, cardId: "", kind: .permission,
                          title: AgentPromptText.title(permission, agent: agent.name), subtitle: permission.detail,
                          subject: permission.subject, permission: permission.action.rawValue,
                          field: PromptCardField(placeholder: "Or tell \(agent.name) what to do instead", action: "instead"),
                          actions: actions)
    }

    private static func question(_ question: AgentQuestionPrompt, agent: SessionAgent) -> PromptCard {
        var card = PromptCard(agent: agent.slug, cardId: "", kind: .question,
                              title: question.header ?? "\(agent.name) has a question", message: question.question)
        if let tabs = question.tabs {
            card.tabs = tabs.map { PromptCardTab(title: $0.title, done: $0.done ? true : nil) }
            card.activeTab = question.currentTab
        }
        if question.isSubmitStep {
            card.summary = question.summary.map {
                $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
            }
            card.actions = [PromptCardAction(id: "back", title: "Back")]
            if let submit = question.options.first(where: { $0.label == "Submit answers" }) {
                card.actions.append(PromptCardAction(id: "submit", title: submit.label, primary: true))
            }
            return card
        }
        card.rows = question.options.map {
            PromptCardRow(label: $0.label, note: $0.description, mark: $0.checked == nil ? "\($0.number)" : nil,
                          checked: $0.checked)
        }
        card.highlighted = question.options.firstIndex { $0.number == question.highlighted && !question.editingOther }
        card.multiSelect = question.multiSelect ? true : nil
        if question.other != nil {
            card.field = PromptCardField(label: "Something else", text: question.otherText,
                                         placeholder: "Type your own answer", action: "other")
        }
        if question.chat != nil { card.actions.append(PromptCardAction(id: "chat", title: "Chat about this instead")) }
        card.actions.append(PromptCardAction(id: "cancel", title: "Skip"))
        if (question.currentTab ?? 0) > 0 { card.actions.append(PromptCardAction(id: "back", title: "Back")) }
        if question.multiSelect || question.tabs != nil {
            card.actions.append(PromptCardAction(id: "next", title: question.tabs == nil ? (question.actionRow ?? "Submit") : "Next",
                                                 primary: true))
        }
        return card
    }

    private static func picker(_ picker: AgentPickerPrompt) -> PromptCard {
        PromptCard(agent: "", cardId: "", kind: .picker, title: picker.title, subtitle: picker.subtitle,
                   rows: picker.options.map {
                       PromptCardRow(label: $0.label, detail: $0.detail, current: $0.current ? true : nil)
                   },
                   highlighted: picker.options.firstIndex { $0.position == picker.highlighted },
                   field: picker.searchable ? PromptCardField(placeholder: "Type to search", action: "search") : nil,
                   actions: [PromptCardAction(id: "cancel", title: "Close", role: "dismiss")])
    }

    private static func panel(_ panel: AgentPanel) -> PromptCard {
        var card = PromptCard(agent: "", cardId: "", kind: .panel, title: panel.title, subtitle: panel.subtitle)
        if !panel.tabs.isEmpty {
            card.tabs = panel.tabs.map { PromptCardTab(title: $0) }
            card.activeTab = panel.activeTab
            card.tabsSelectable = true
        }
        card.rows = panel.rows.map {
            PromptCardRow(label: $0.label, detail: $0.detail, note: $0.note, mark: $0.mark, checked: $0.checked,
                          current: $0.current ? true : nil, disabled: $0.disabled ? true : nil)
        }
        card.highlighted = panel.highlighted
        if let field = panel.field {
            card.field = PromptCardField(label: field.label, text: field.text.isEmpty ? nil : field.text,
                                         placeholder: field.placeholder ?? (field.kind == .search ? "Type to search" : nil),
                                         action: "type")
        }
        if let chooser = panel.chooser {
            card.chooser = PromptCardChooser(options: chooser.options, selected: chooser.selected,
                                             captions: chooser.captions.isEmpty ? nil : chooser.captions)
        }
        card.blocks = panel.blocks.compactMap { block -> PromptCardBlock? in
            switch block {
            case .text(let text, let muted): return PromptCardBlock(type: "text", text: text, muted: muted ? true : nil)
            case .heading(let text): return PromptCardBlock(type: "heading", text: text)
            case .row(let index): return PromptCardBlock(type: "row", index: index)
            case .field: return panel.field == nil ? nil : PromptCardBlock(type: "field")
            case .chooser: return panel.chooser == nil ? nil : PromptCardBlock(type: "chooser")
            case .control(let index):
                guard panel.controls.indices.contains(index) else { return nil }
                let control = panel.controls[index]
                return PromptCardBlock(type: "control", text: control.label, actions: control.actions.enumerated().map {
                    PromptCardAction(id: "control.\(index).\($0.offset)", title: $0.element.title)
                })
            case .more(let text): return PromptCardBlock(type: "more", text: text)
            case .rule: return PromptCardBlock(type: "rule")
            }
        }
        card.actions = panel.actions.enumerated().map {
            PromptCardAction(id: "key.\($0.offset)", title: $0.element.title, primary: $0.element.role == .confirm ? true : nil,
                             role: $0.element.role == .dismiss ? "dismiss" : nil)
        }
        return card
    }

    /// The keys of a panel's footer button (`key.N`) or control button (`control.I.J`).
    private static func panelKeys(_ id: String, panel: AgentPanel) -> [UInt8]? {
        let parts = id.split(separator: ".").map(String.init)
        switch (parts.first, parts.count) {
        case ("key", 2):
            guard let index = Int(parts[1]), panel.actions.indices.contains(index) else { return nil }
            return panel.actions[index].keys
        case ("control", 3):
            guard let control = Int(parts[1]), let action = Int(parts[2]), panel.controls.indices.contains(control),
                  panel.controls[control].actions.indices.contains(action) else { return nil }
            return panel.controls[control].actions[action].keys
        default:
            return nil
        }
    }
}

/// RR-644: publishes each agent's chat card to the connected phones and
/// takes their answers. `update` runs whenever the chat's card for an agent
/// shows, changes or goes; the phone answers the `card_id` it was shown,
/// which changes whenever what the card offers changes, so an answer meant
/// for an earlier card is refused rather than landing on a new one. Used on
/// the main thread, like the chat; `currentLines` may be read from any.
final class AgentPromptRemotePublisher {
    /// Sends a frame to every phone connected now.
    var broadcast: (Frame) -> Void = { _ in }
    /// The chat whose cards these are.
    weak var chat: AgentChatModel?
    var makeID: () -> String = { UUID().uuidString.lowercased() }

    private var shown: [SessionAgent: PromptCard] = [:]
    private let lock = NSLock()
    private var lines: [SessionAgent: Data] = [:]

    private static let placeholderID = "00000000-0000-0000-0000-000000000000"

    static let staleReason = "This changed on the Mac, so nothing was sent."
    static let busyReason = "The last answer is still being sent."
    static let unknownReason = "That isn't an answer this card takes."

    /// The chat's card for `agent` showed, changed or went.
    func update(_ card: AgentPromptCard?, for agent: SessionAgent) {
        guard let card else {
            guard let old = shown.removeValue(forKey: agent) else { return }
            store(nil, for: agent)
            broadcast(.promptCardClear(PromptCardClear(agent: agent.slug, cardId: old.cardId)))
            return
        }
        // Fitted with an id as long as a real one, which is chosen below.
        var wire = AgentPromptRemote.card(card, agent: agent, id: Self.placeholderID).fitting()
        let previous = shown[agent]
        wire.cardId = previous.flatMap { Self.offer($0) == Self.offer(wire) ? $0.cardId : nil } ?? makeID()
        guard wire != previous else { return }
        shown[agent] = wire
        guard let line = try? FrameCodec.encode(.promptCard(wire)) else { return }
        store(line, for: agent)
        broadcast(.promptCard(wire))
    }

    /// Every card showing now, for a phone that just connected.
    var currentLines: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return SessionAgent.allCases.compactMap { lines[$0] }
    }

    /// The card the phone was shown for `agent`, if one shows.
    func shownCard(for agent: SessionAgent) -> PromptCard? { shown[agent] }

    /// Takes a phone's answer through the same handler a click on the Mac
    /// card uses, or refuses it when its card is no longer the one showing.
    func answer(_ answer: PromptAnswer) -> PromptAnswerResult {
        func refused(_ reason: String) -> PromptAnswerResult {
            PromptAnswerResult(agent: answer.agent, cardId: answer.cardId, accepted: false, reason: reason)
        }
        guard let agent = SessionAgent(rawValue: answer.agent), let chat else { return refused(Self.staleReason) }
        guard let card = chat.promptCards[agent], shown[agent]?.cardId == answer.cardId else {
            return refused(Self.staleReason)
        }
        guard !card.isSending else { return refused(Self.busyReason) }
        guard let resolution = AgentPromptRemote.resolve(answer, on: card) else { return refused(Self.unknownReason) }
        chat.answerFromPhone(resolution, for: agent)
        return PromptAnswerResult(agent: answer.agent, cardId: answer.cardId, accepted: true)
    }

    /// What a card offers, without the parts that move while it is answered
    /// and leave every answer meaning the same: the highlight, ticks, what
    /// is typed in its field, the slider's place, whether it is sending.
    private static func offer(_ card: PromptCard) -> PromptCard {
        var card = card
        card.cardId = ""
        card.sending = nil
        card.notice = nil
        card.highlighted = nil
        card.field?.text = nil
        card.chooser?.selected = 0
        for index in card.rows.indices { card.rows[index].checked = card.rows[index].checked.map { _ in false } }
        return card
    }

    private func store(_ line: Data?, for agent: SessionAgent) {
        lock.lock()
        lines[agent] = line
        lock.unlock()
    }
}
