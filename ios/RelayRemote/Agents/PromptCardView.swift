import RelayRemoteProtocol
import SwiftUI

/// RR-644: the Mac chat's card at the foot of the agent's chat, on the
/// chat's glass: its title, its rows or panel body, a field for the user's
/// own words and its buttons. Every control sends the answer at once with a
/// tap haptic; the card waits, dimmed, until the Mac redraws or clears it.
struct PromptCardView: View {
    let model: PromptCardModel
    let agentName: String
    let answer: (PromptAnswer) -> Bool
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let tabs = model.card.tabs, !tabs.isEmpty { tabBar(tabs) }
                if let subject = model.card.subject { subjectWell(subject) }
                if let message = model.card.message {
                    Text(message)
                        .relayTextStyle(.body)
                        .foregroundStyle(RelayColor.neutral10)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let summary = model.card.summary { summaryWell(summary) }
                let items = model.items
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: model.isPanel ? 6 : 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in itemView(item) }
                    }
                }
                if let notice = model.notice {
                    HStack(alignment: .top, spacing: 6) {
                        LucideImage(.triangleExclamationPoint, size: 14)
                        Text(notice).relayTextStyle(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(RelayColor.brand)
                    .transition(.relayRise)
                }
                if !model.cardActions.isEmpty {
                    PromptFlow(spacing: 8) {
                        ForEach(model.cardActions, id: \.id) { action in
                            button(action)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FeedGlass())
            .opacity(model.isBusy ? 0.7 : 1)
            .animation(RelayMotion.enter, value: model.isBusy)
            .animation(RelayMotion.enter, value: model.notice)
            Text(model.footer(agentName: agentName))
                .relayTextStyle(.caption)
                .foregroundStyle(RelayColor.neutral7)
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A new card for the same agent starts with an empty field.
        .onChange(of: model.card.cardId) { _, _ in if model.card.field?.action != "type" { typed = "" } }
        .onChange(of: model.refusal) { _, refusal in if refusal != nil { RelayHaptics.failure() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.card.title)
    }

    private func send(_ answer: PromptAnswer?, primary: Bool = false) {
        guard let answer else { return }
        if primary { RelayHaptics.press() }
        if !self.answer(answer) { RelayHaptics.failure() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            headerText.frame(maxWidth: .infinity, alignment: .leading)
            if let skip = model.skipAction {
                // Skipping a question: a plain X in the corner, as on the Mac (Figma 10e).
                Button { send(model.answer(action: skip.id), primary: true) } label: {
                    LucideImage(.x, size: 18)
                        .foregroundStyle(RelayColor.neutral7)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.relayPlain)
                .disabled(model.isBusy)
                .padding(.top, -6)
                .padding(.trailing, -6)
                .accessibilityLabel(skip.title)
            }
        }
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if let icon = model.icon {
                    LucideImage(icon, size: 18).foregroundStyle(RelayColor.neutral10)
                }
                Text(model.card.title)
                    .relayTextStyle(.section)
                    .foregroundStyle(RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let subtitle = model.card.subtitle {
                Text(subtitle)
                    .relayTextStyle(.subtitle)
                    .foregroundStyle(RelayColor.neutral7)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The question's steps or the panel's tabs; a panel's can be tapped.
    private func tabBar(_ tabs: [PromptCardTab]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                    let current = index == model.card.activeTab
                    let label = Text(tab.done == true && !current ? "✓ \(tab.title)"
                                     : model.card.tabsSelectable == true ? tab.title : "\(index + 1) \(tab.title)")
                        .relayTextStyle(current ? .section : .subtitle)
                        .foregroundStyle(current ? RelayColor.neutral10 : RelayColor.neutral7)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(Capsule().fill(Color.white.opacity(current ? 0.14 : 0.05)))
                    if model.card.tabsSelectable == true {
                        Button { send(model.answer(tab: index)) } label: { label }
                            .buttonStyle(.relayPlain)
                            .disabled(model.isBusy)
                            .accessibilityAddTraits(current ? .isSelected : [])
                    } else {
                        label
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .animation(RelayMotion.enter, value: model.card.activeTab)
    }

    private func subjectWell(_ subject: String) -> some View {
        Text(subject)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(RelayColor.neutral10.opacity(0.9))
            .lineLimit(8)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.5)))
    }

    private func summaryWell(_ summary: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(summary.enumerated()), id: \.offset) { _, line in
                Text(line).relayTextStyle(.subtitle).foregroundStyle(RelayColor.neutral10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.5)))
    }

    @ViewBuilder
    private func itemView(_ item: PromptCardModel.Item) -> some View {
        switch item {
        case .text(let text, let muted):
            Text(text)
                .font(text.trimmingCharacters(in: .whitespaces).contains("  ")
                      ? .system(size: 12, design: .monospaced) : RelayTextStyle.subtitle.font)
                .foregroundStyle(muted ? RelayColor.neutral7 : RelayColor.neutral10)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let text):
            Text(text)
                .relayTextStyle(.section)
                .foregroundStyle(RelayColor.neutral10.opacity(0.75))
                .padding(.top, 4)
        case .row(let index):
            rowView(index)
        case .field:
            fieldView
        case .chooser:
            if let chooser = model.card.chooser { chooserView(chooser) }
        case .control(let label, let actions):
            HStack(spacing: 8) {
                Text(label).relayTextStyle(.subtitle).foregroundStyle(RelayColor.neutral10)
                Spacer(minLength: 8)
                ForEach(actions, id: \.id) { action in button(action) }
            }
        case .more(let text):
            Text(text).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7).padding(.leading, 12)
        case .rule:
            Rectangle().fill(Color.white.opacity(0.14)).frame(height: 1).padding(.vertical, 2)
        }
    }

    private func rowView(_ index: Int) -> some View {
        let row = model.card.rows[index]
        let highlighted = model.isHighlighted(index)
        let disabled = row.disabled == true
        return Button { send(model.answer(row: index)) } label: {
            HStack(spacing: 10) {
                if let checked = row.checked {
                    PromptCheckbox(checked: checked)
                } else if let mark = row.mark {
                    Text(mark)
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral10.opacity(0.9))
                        .frame(minWidth: 22, minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(model.isPanel ? 0 : 0.08)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.label).relayTextStyle(.subtitle).foregroundStyle(RelayColor.neutral10)
                        if row.current == true { LucideImage(.check, size: 13).foregroundStyle(RelayColor.neutral10) }
                    }
                    if let note = row.note {
                        Text(note).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7).lineLimit(3)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let detail = row.detail {
                    Text(detail)
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral7)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .padding(.vertical, model.isPanel ? 8 : 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(RelayColor.neutral3.opacity(0.55))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(highlighted ? 0.5 : 0.18), lineWidth: 1))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.relayPlain)
        .disabled(model.isBusy || disabled)
        .opacity(disabled ? 0.5 : 1)
        .animation(RelayMotion.enter, value: highlighted)
        .accessibilityLabel(row.label)
        .accessibilityValue([row.current == true ? "Current" : nil, row.checked == true ? "Ticked" : nil, row.detail,
                             row.note].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    @ViewBuilder
    private var fieldView: some View {
        if let field = model.card.field {
            VStack(alignment: .leading, spacing: 4) {
                if let label = field.label {
                    Text(label).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                }
                if model.fieldIsEditable {
                    HStack(spacing: 8) {
                        TextField("", text: $typed, prompt: Text(field.placeholder ?? "Type here")
                            .foregroundStyle(RelayColor.neutral7))
                            .relayTextStyle(.subtitle)
                            .foregroundStyle(RelayColor.neutral10)
                            .focused($fieldFocused)
                            .submitLabel(.send)
                            .onSubmit(submitField)
                            .disabled(model.isBusy)
                            .accessibilityLabel(field.label ?? field.placeholder ?? "Answer")
                        Button(action: submitField) { Text(model.fieldSubmitTitle) }
                            .buttonStyle(RelayButtonStyle(role: .secondary, height: 36))
                            .disabled(model.isBusy || model.answer(text: typed) == nil)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 4)
                    .frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.5)))
                    // What the Mac's own field holds, when the phone has typed nothing.
                    if let text = field.text, typed.isEmpty, field.action == "type" {
                        Text("On the Mac: \(text)").relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                    }
                } else if let text = field.text {
                    Text(text)
                        .relayTextStyle(.subtitle)
                        .foregroundStyle(RelayColor.neutral10)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.5)))
                }
            }
        }
    }

    private func submitField() {
        guard let answer = model.answer(text: typed) else { return }
        if self.answer(answer) {
            typed = ""
            fieldFocused = false
        } else {
            RelayHaptics.failure()
        }
    }

    private func chooserView(_ chooser: PromptCardChooser) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let captions = chooser.captions, captions.count == 2 {
                HStack {
                    Text(captions[0])
                    Spacer(minLength: 8)
                    Text(captions[1])
                }
                .relayTextStyle(.caption)
                .foregroundStyle(RelayColor.neutral7)
            }
            PromptFlow(spacing: 6) {
                ForEach(Array(chooser.options.enumerated()), id: \.offset) { index, option in
                    Button { send(model.answer(option: index)) } label: { Text(option) }
                        .buttonStyle(RelayButtonStyle(role: index == chooser.selected ? .primary : .secondary, height: 36))
                        .disabled(model.isBusy)
                        .accessibilityAddTraits(index == chooser.selected ? .isSelected : [])
                }
            }
            .animation(RelayMotion.enter, value: chooser.selected)
        }
    }

    private func button(_ action: PromptCardAction) -> some View {
        Button { send(model.answer(action: action.id), primary: action.primary == true) } label: {
            Text(action.title).lineLimit(1)
        }
        .buttonStyle(RelayButtonStyle(role: action.primary == true ? .primary : .secondary, height: 36))
        .disabled(model.isBusy)
        .accessibilityLabel(action.title)
    }
}

/// A ticked box shows only the tick, as on the Mac.
struct PromptCheckbox: View {
    let checked: Bool

    var body: some View {
        ZStack {
            if checked {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(RelayColor.neutral10)
                LucideImage(.check, size: 12).foregroundStyle(RelayColor.neutral1)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5)
            }
        }
        .frame(width: 20, height: 20)
        .animation(RelayMotion.press, value: checked)
    }
}

/// Buttons in a row that wraps when the card is narrow.
struct PromptFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, origin) in zip(subviews, arrange(width: bounds.width, subviews: subviews).origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}
