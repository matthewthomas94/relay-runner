import SwiftUI

/// RR-641: a Claude Code panel as a live card in the chat, in the prompt
/// and picker cards' styles: its tabs, its blocks in screen order, and its
/// footer keys as buttons. Every control sends the keys a person would press;
/// the card redraws from the terminal after each.
struct AgentPanelCard: View {
    let panel: AgentPanel
    let isSending: Bool
    let notice: String?
    let act: (AgentPanelAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(panel.title)
                    .font(AppTypography.font(.cardHeading, size: 15))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                if let subtitle = panel.subtitle {
                    Text(subtitle)
                        .font(AppTypography.font(.body, size: 13))
                        .foregroundStyle(AgentPromptCardStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !panel.tabs.isEmpty { tabBar }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(panel.blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            if let notice { AgentPromptNotice(text: notice) }
            AgentPromptFlow(spacing: 8) {
                ForEach(Array(panel.actions.enumerated()), id: \.offset) { _, action in
                    AgentPromptButton(title: action.title, primary: action.role == .confirm, isEnabled: !isSending) {
                        act(.keys(action.keys))
                    }
                }
            }
        }
    }

    /// The tabs, as the question card draws its steps; each one a button.
    private var tabBar: some View {
        AgentPromptFlow(spacing: 6) {
            ForEach(Array(panel.tabs.enumerated()), id: \.offset) { index, tab in
                let current = index == panel.activeTab
                Button { act(.tab(index)) } label: {
                    Text(tab)
                        .font(AppTypography.font(current ? .cardHeading : .body, size: 13))
                        .foregroundStyle(current ? Color.white : Color.white.opacity(0.6))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(current ? 0.14 : 0.05)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.graphicalPress)
                .disabled(isSending)
                .accessibilityLabel(tab)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: AgentPanel.Block) -> some View {
        switch block {
        case .text(let text, let muted):
            // Columns ("Version:   2.1.353") keep their alignment in a fixed font.
            Text(text)
                .font(text.trimmingCharacters(in: .whitespaces).contains("  ")
                      ? AppTypography.monospacedFont(size: 12) : AppTypography.font(.body, size: 13))
                .foregroundStyle(muted ? AgentPromptCardStyle.muted : ProgramBoardStyle.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .heading(let text):
            Text(text)
                .font(AppTypography.font(.cardHeading, size: 13))
                .foregroundStyle(Color.white.opacity(0.75))
                .padding(.top, 4)
        case .row(let index):
            row(index)
        case .field:
            if let field = panel.field { fieldView(field) }
        case .chooser:
            if let chooser = panel.chooser { chooserView(chooser) }
        case .control(let index):
            let control = panel.controls[index]
            HStack(spacing: 8) {
                Text(control.label)
                    .font(AppTypography.font(.body, size: 13))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                Spacer(minLength: 8)
                ForEach(Array(control.actions.enumerated()), id: \.offset) { _, action in
                    if action.title == "←" || action.title == "→" {
                        AgentPromptArrowButton(title: action.title, isEnabled: !isSending) { act(.keys(action.keys)) }
                    } else {
                        AgentPromptButton(title: action.title, isEnabled: !isSending) { act(.keys(action.keys)) }
                    }
                }
            }
        case .more(let text):
            Text(text)
                .font(AppTypography.font(.caption, size: 12))
                .foregroundStyle(AgentPromptCardStyle.muted)
                .padding(.leading, 12)
        case .rule:
            Rectangle()
                .fill(AgentPromptCardStyle.stroke)
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    private func row(_ index: Int) -> some View {
        let row = panel.rows[index]
        let highlighted = index == panel.highlighted
        return Button { act(.row(index)) } label: {
            HStack(spacing: 10) {
                if let checked = row.checked { AgentPromptCheckbox(checked: checked) }
                if let mark = row.mark {
                    Text(mark)
                        .font(AppTypography.font(.body, size: 13))
                        .foregroundStyle(Color.white.opacity(0.8))
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.label)
                            .font(AppTypography.font(.body, size: 14))
                            .foregroundStyle(ProgramBoardStyle.primaryText)
                        if row.current {
                            LucideImage(.check, size: 13).foregroundStyle(ProgramBoardStyle.primaryText)
                        }
                    }
                    if let note = row.note {
                        Text(note)
                            .font(AppTypography.font(.body, size: 12))
                            .foregroundStyle(AgentPromptCardStyle.muted)
                            .lineLimit(2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let detail = row.detail {
                    Text(detail)
                        .font(AppTypography.font(.body, size: 13))
                        .foregroundStyle(AgentPromptCardStyle.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            // A slash command menu's row (user, 2026-12-20).
            .modifier(AgentMenuRow(highlighted: highlighted && panel.listFocused))
        }
        .buttonStyle(.graphicalPress)
        .disabled(isSending || row.disabled)
        .opacity(row.disabled ? 0.5 : 1)
        .accessibilityLabel(row.label)
        .accessibilityValue([row.current ? "Current" : nil, row.checked == true ? "Ticked" : nil, row.detail, row.note]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    /// The panel's own field, typed into from the chat box.
    private func fieldView(_ field: AgentPanel.Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let label = field.label {
                Text(label)
                    .font(AppTypography.font(.caption, size: 12))
                    .foregroundStyle(AgentPromptCardStyle.muted)
            }
            HStack(spacing: 8) {
                LucideImage(field.kind == .search ? .search : .squarePen, size: 13)
                    .foregroundStyle(AgentPromptCardStyle.muted)
                Text(field.text.isEmpty ? (field.placeholder ?? "Type in the message box") : field.text)
                    .font(AppTypography.font(.body, size: 14))
                    .foregroundStyle(field.text.isEmpty ? AgentPromptCardStyle.muted : ProgramBoardStyle.primaryText)
                    .lineLimit(1)
            }
            .modifier(AgentPromptField())
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(field.focused ? 0.26 : 0), lineWidth: 1))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(field.label ?? "Search")
        .accessibilityValue(field.text)
        .accessibilityHint("Type in the message box")
    }

    /// `/effort`'s slider as a segmented control.
    private func chooserView(_ chooser: AgentPanel.Chooser) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if chooser.captions.count == 2 {
                HStack {
                    Text(chooser.captions[0])
                    Spacer(minLength: 8)
                    Text(chooser.captions[1])
                }
                .font(AppTypography.font(.caption, size: 12))
                .foregroundStyle(AgentPromptCardStyle.muted)
            }
            AgentPromptFlow(spacing: 6) {
                ForEach(Array(chooser.options.enumerated()), id: \.offset) { index, option in
                    AgentPromptButton(title: option, primary: index == chooser.selected, isEnabled: !isSending) {
                        act(.choose(index))
                    }
                }
            }
        }
    }
}
