import Foundation
import RelayRemoteProtocol
import SwiftUI

/// RR-644: one of the Mac chat's cards as the phone's chat draws it: an
/// approval, an AskUserQuestion question, a list to pick from or a live
/// panel, and the `prompt_answer` each of its controls sends. The Mac reads
/// the answer through the same handler a click on its own card uses.
struct PromptCardModel: Equatable {
    /// What the card draws under its title, in order.
    enum Item: Equatable {
        case text(String, muted: Bool)
        case heading(String)
        /// A row, by its index in `card.rows`.
        case row(Int)
        case field
        case chooser
        /// A line with buttons of its own, such as `/model`'s effort.
        case control(String, [PromptCardAction])
        case more(String)
        case rule
    }

    let card: PromptCard
    /// An answer from this phone is on its way to the Mac.
    var answering = false
    /// Why the Mac refused this phone's last answer.
    var refusal: String?

    var agent: String { card.agent }

    /// Every control waits while an answer is on its way, here or on the Mac.
    var isBusy: Bool { answering || card.sending == true }

    /// The orange line under the card: the Mac's refusal, else its notice.
    var notice: String? { refusal ?? card.notice }

    var isPanel: Bool { card.kind == .panel }

    /// The line under the card, as the Mac's chat says it.
    func footer(agentName: String) -> String {
        isPanel ? "\(agentName) · \(card.title) is open in the terminal" : "\(agentName) · waiting for your answer"
    }

    /// A panel's body in screen order, else the rows under the question;
    /// a block type this build does not know is left out.
    var items: [Item] {
        guard let blocks = card.blocks else {
            var items = card.rows.indices.map(Item.row)
            if card.field != nil { items.append(.field) }
            if card.chooser != nil { items.append(.chooser) }
            return items
        }
        var items: [Item] = blocks.compactMap { block in
            switch block.type {
            case "text": return block.text.map { .text($0, muted: block.muted == true) }
            case "heading": return block.text.map(Item.heading)
            case "row":
                guard let index = block.index, card.rows.indices.contains(index) else { return nil }
                return .row(index)
            case "field": return card.field == nil ? nil : .field
            case "chooser": return card.chooser == nil ? nil : .chooser
            case "control": return .control(block.text ?? "", block.actions ?? [])
            case "more": return block.text.map(Item.more)
            case "rule": return .rule
            default: return nil
            }
        }
        // A panel whose blocks leave out its field still lets the phone type.
        if card.field != nil, !items.contains(.field) { items.append(.field) }
        return items
    }

    func isHighlighted(_ row: Int) -> Bool { card.highlighted == row }

    /// A question's Skip, drawn as the X in the card's corner as on the Mac.
    var skipAction: PromptCardAction? {
        card.kind == .question ? card.actions.first { $0.id == "cancel" } : nil
    }

    /// The buttons under the card: all but the one in its corner.
    var cardActions: [PromptCardAction] {
        card.actions.filter { $0.id != skipAction?.id }
    }

    /// The icon a permission card shows beside its title.
    var icon: LucideIcon? {
        switch card.permission {
        case "command": return .laptop
        case "edit", "write": return .file
        case "fetch": return .link
        case "tool": return .settings
        default: return nil
        }
    }

    // MARK: Answers

    /// Tapping row `index`: chooses it, or ticks it on a multi-select question.
    func answer(row index: Int) -> PromptAnswer? {
        guard !isBusy, card.rows.indices.contains(index), card.rows[index].disabled != true else { return nil }
        return PromptAnswer(agent: card.agent, cardId: card.cardId, row: index)
    }

    /// A button: `allow`, `deny`, `next`, a panel key…
    func answer(action id: String) -> PromptAnswer? {
        let known = card.actions.contains { $0.id == id }
            || (card.blocks ?? []).contains { $0.actions?.contains { $0.id == id } == true }
        guard !isBusy, known else { return nil }
        return PromptAnswer(agent: card.agent, cardId: card.cardId, action: id)
    }

    /// Showing a panel's tab; a question's tabs only show where it is.
    func answer(tab index: Int) -> PromptAnswer? {
        guard !isBusy, card.tabsSelectable == true, card.tabs?.indices.contains(index) == true,
              index != card.activeTab else { return nil }
        return PromptAnswer(agent: card.agent, cardId: card.cardId, tab: index)
    }

    /// Sliding a chooser to option `index`.
    func answer(option index: Int) -> PromptAnswer? {
        guard !isBusy, let chooser = card.chooser, chooser.options.indices.contains(index),
              index != chooser.selected else { return nil }
        return PromptAnswer(agent: card.agent, cardId: card.cardId, option: index)
    }

    /// What was typed into the card's field. A panel's field may be sent
    /// empty, which presses Return in it; the others need words.
    func answer(text: String) -> PromptAnswer? {
        guard !isBusy, let field = card.field else { return nil }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || field.action == "type" else { return nil }
        // Typed in the terminal already: the Mac's own field is finished there.
        if field.action == "other", field.text != nil { return nil }
        return PromptAnswer(agent: card.agent, cardId: card.cardId, action: field.action, text: words)
    }

    /// The field takes typing from the phone.
    var fieldIsEditable: Bool {
        guard let field = card.field else { return false }
        return !(field.action == "other" && field.text != nil)
    }

    /// What the field's send button says.
    var fieldSubmitTitle: String {
        switch card.field?.action {
        case "instead": return "Deny and send"
        case "search": return "Search"
        case "type": return "Enter"
        default: return "Send"
        }
    }
}

/// RR-644: where the chat's cards come from: the Mac's card for an agent,
/// and how to answer it. Live, both go through `RemoteSession`.
struct PromptCardSource {
    var card: (String) -> PromptCardModel? = { _ in nil }
    var answer: (PromptAnswer) -> Bool = { _ in false }
}

extension EnvironmentValues {
    @Entry var promptCardSource = PromptCardSource()
}
