import SwiftUI

/// RR-636: frames 10a to 10c of "Agents · Chat (Dec 2026)": a provider's
/// approval or question as a card in the chat, with the terminal's own
/// choices. Values are the Figma frames'.
enum AgentPromptCardStyle {
    static let maxWidth: CGFloat = 638
    static let permissionMaxWidth: CGFloat = 560
    static let cornerRadius: CGFloat = 16
    static let fill = GraphicalTheme.neutral2.opacity(0.6)
    static let stroke = Color.white.opacity(0.14)
    static let rowFill = GraphicalTheme.neutral3.opacity(0.55)
    /// The rows' and secondary buttons' glass edge, as the frames draw it:
    /// bright along the top, nearly gone through the middle, a little light
    /// again along the bottom (user, 2026-12-20: match the Figma glass).
    static let rowRim = LinearGradient(stops: [
        .init(color: Color.white.opacity(0.256), location: 0),
        .init(color: Color.white.opacity(0.048), location: 0.4),
        .init(color: Color.white.opacity(0.032), location: 0.6),
        .init(color: Color.white.opacity(0.128), location: 1),
    ], startPoint: .top, endPoint: .bottom)
    static let buttonFill = GraphicalTheme.neutral3.opacity(0.75)
    static let wellFill = Color.black.opacity(0.5)
    static let chipFill = Color.white.opacity(0.08)
    static let muted = ProgramBoardStyle.mutedText
}

struct AgentPromptCardView: View {
    let card: AgentPromptCard
    let agentName: String
    var workingDirectory: String?
    let act: (AgentPromptAction) -> Void
    var setOther: (String) -> Void = { _ in }
    /// RR-641: what the person does on a panel card.
    var actOnPanel: (AgentPanelAction) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch card.prompt.kind {
                case .permission(let permission):
                    AgentPermissionCard(permission: permission, agentName: agentName, workingDirectory: workingDirectory,
                                        isSending: card.isSending, notice: card.notice, act: act)
                        .frame(maxWidth: AgentPromptCardStyle.permissionMaxWidth, alignment: .leading)
                case .question(let question):
                    AgentQuestionCard(question: question, isSending: card.isSending, notice: card.notice,
                                      otherDraft: card.otherDraft, act: act, setOther: setOther)
                        .frame(maxWidth: AgentPromptCardStyle.maxWidth, alignment: .leading)
                case .picker(let picker):
                    AgentPickerCard(picker: picker, isSending: card.isSending, notice: card.notice, act: act)
                        .frame(maxWidth: AgentPromptCardStyle.maxWidth, alignment: .leading)
                case .panel(let panel):
                    AgentPanelCard(panel: panel, isSending: card.isSending, notice: card.notice, act: actOnPanel)
                        .frame(maxWidth: AgentPromptCardStyle.maxWidth, alignment: .leading)
                }
            }
            .modifier(AgentPromptCardChrome())
            Text(card.prompt.panel == nil ? "\(agentName) · waiting for your answer"
                 : "\(agentName) · \(card.panelTitle ?? card.prompt.panel?.title ?? "panel") is open in the terminal")
                .font(AppTypography.font(.caption, size: 12))
                .foregroundStyle(AgentPromptCardStyle.muted)
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The card's padding, fill and edge.
private struct AgentPromptCardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: AgentPromptCardStyle.cornerRadius, style: .continuous)
                    .fill(AgentPromptCardStyle.fill)
                    .overlay(RoundedRectangle(cornerRadius: AgentPromptCardStyle.cornerRadius, style: .continuous)
                        .strokeBorder(AgentPromptCardStyle.stroke, lineWidth: 1))
            )
    }
}

/// `/work-style`'s menu: the app's own list, drawn as the provider's picker
/// cards are (user, 2026-12-20).
struct AgentWorkStyleMenuView: View {
    let menu: AgentPickerPrompt
    let agentName: String
    let choose: (Int) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AgentPickerCard(picker: menu, isSending: false, notice: nil) { action in
                switch action {
                case .choose(let position): choose(position)
                case .cancel: close()
                default: break
                }
            }
            .frame(maxWidth: AgentPromptCardStyle.maxWidth, alignment: .leading)
            .modifier(AgentPromptCardChrome())
            Text("\(agentName) · Saved in Settings")
                .font(AppTypography.font(.caption, size: 12))
                .foregroundStyle(AgentPromptCardStyle.muted)
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Permission (10a)

private struct AgentPermissionCard: View {
    let permission: AgentPermissionPrompt
    let agentName: String
    var workingDirectory: String?
    let isSending: Bool
    let notice: String?
    let act: (AgentPromptAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LucideImage(icon, size: 18)
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                Text(AgentPromptText.title(permission, agent: agentName))
                    .font(AppTypography.font(.cardHeading, size: 15))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(permission.subject)
                    .font(AppTypography.monospacedFont(size: 13))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let detail {
                    Text(detail)
                        .font(AppTypography.font(.caption, size: 12))
                        .foregroundStyle(AgentPromptCardStyle.muted)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgentPromptCardStyle.wellFill))
            AgentPromptFlow(spacing: 8) {
                AgentPromptButton(title: "Allow", primary: true, isEnabled: !isSending,
                                  help: permission.allow.label) { act(.allow) }
                if let session = permission.session, let title = permission.sessionTitle {
                    AgentPromptButton(title: title, isEnabled: !isSending, help: session.label) { act(.allowForSession) }
                }
                AgentPromptButton(title: "Deny", isEnabled: !isSending, help: permission.deny.label) { act(.deny) }
            }
            if let notice { AgentPromptNotice(text: notice) }
        }
    }

    private var icon: LucideIcon {
        switch permission.action {
        case .command: return .squareTerminal
        case .edit: return .squarePen
        case .write: return .fileText
        case .fetch: return .link
        case .tool: return .zap
        }
    }

    /// The command's folder, the diff summary, the page's host or the tool's input.
    private var detail: String? {
        switch permission.action {
        case .command:
            return workingDirectory.map { "in \(($0 as NSString).abbreviatingWithTildeInPath)" } ?? permission.detail
        default:
            return permission.detail
        }
    }
}

// MARK: - Question (10b, 10c)

private struct AgentQuestionCard: View {
    let question: AgentQuestionPrompt
    let isSending: Bool
    let notice: String?
    let otherDraft: String
    let act: (AgentPromptAction) -> Void
    let setOther: (String) -> Void

    @FocusState private var otherFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let tabs = question.tabs {
                HStack(alignment: .top, spacing: 8) {
                    steps(tabs)
                    Spacer(minLength: 0)
                    close
                }
            } else if let header = question.header, !header.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(header)
                        .font(AppTypography.font(.cardHeading, size: 12))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AgentPromptCardStyle.chipFill))
                    Spacer(minLength: 0)
                    close
                }
            }
            if question.isSubmitStep {
                submitStep
            } else {
                HStack(alignment: .top, spacing: 8) {
                    Text(question.question)
                        .font(AppTypography.font(.cardHeading, size: 16))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // With no header or tabs, the close button sits beside the question.
                    if question.tabs == nil, (question.header ?? "").isEmpty { close }
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(question.options, id: \.number) { option in
                        optionRow(option)
                    }
                    if let other = question.other { otherRow(other) }
                }
                footer
            }
            if let notice { AgentPromptNotice(text: notice) }
        }
    }

    /// Top right: closes the question unanswered, as Esc does in the
    /// terminal, so an unwanted question never holds the agent (user, 2026-12-20).
    private var close: some View {
        AgentPromptCloseButton(isEnabled: !isSending) { act(.cancel) }
    }

    /// "✓ Scope", "2 Pages", "3 Submit": the provider's tabs.
    private func steps(_ tabs: [AgentQuestionPrompt.Tab]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                let current = index == question.currentTab
                Text(tab.done && !current ? "✓ \(tab.title)" : "\(index + 1) \(tab.title)")
                    .font(AppTypography.font(current ? .cardHeading : .body, size: 13))
                    .foregroundStyle(current ? Color.white : Color.white.opacity(0.6))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(current ? 0.14 : 0.05)))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func optionRow(_ option: AgentQuestionPrompt.Option) -> some View {
        Button {
            act(question.multiSelect ? .toggle(option.number) : .choose(option.number))
        } label: {
            HStack(spacing: 12) {
                badge(option)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .font(AppTypography.font(.body, size: 15))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                    if let description = option.description {
                        Text(description)
                            .font(AppTypography.font(.body, size: 13))
                            .foregroundStyle(AgentPromptCardStyle.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .modifier(AgentPromptOptionRow())
        }
        .buttonStyle(.graphicalPress)
        .disabled(isSending)
        .accessibilityLabel(option.label)
        .accessibilityValue(option.checked == true ? "Ticked" : "")
        .accessibilityHint(option.description ?? "")
    }

    /// "Something else" and its field for the person's own words.
    private func otherRow(_ other: AgentQuestionPrompt.Option) -> some View {
        HStack(spacing: 12) {
            badge(other)
            VStack(alignment: .leading, spacing: 2) {
                Text("Something else")
                    .font(AppTypography.font(.body, size: 15))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                if let typed = question.otherText {
                    // Already typed in the terminal: shown, and finished there.
                    Text(typed)
                        .font(AppTypography.font(.body, size: 14))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .modifier(AgentPromptField())
                } else {
                    TextField("", text: Binding(get: { otherDraft }, set: setOther), prompt: Text(""))
                        .appPlaceholder("Type your own answer", when: otherDraft.isEmpty)
                        .textFieldStyle(.plain)
                        .font(AppTypography.font(.body, size: 14))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .focused($otherFocused)
                        .disabled(isSending)
                        .onSubmit(submitOther)
                        .modifier(AgentPromptField())
                        .accessibilityLabel("Something else")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(AgentPromptOptionRow())
        .contentShape(Rectangle())
        .onTapGesture { otherFocused = true }
    }

    private func submitOther() {
        let text = otherDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        act(.other(text))
    }

    @ViewBuilder
    private func badge(_ option: AgentQuestionPrompt.Option) -> some View {
        if let checked = option.checked {
            AgentPromptCheckbox(checked: checked)
        } else {
            Text("\(option.number)")
                .font(AppTypography.font(.cardHeading, size: 12))
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(AgentPromptCardStyle.chipFill))
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if question.chat != nil {
                Button { act(.chat) } label: {
                    HStack(spacing: 8) {
                        LucideImage(.messageCircle, size: 15)
                        Text("Chat about this instead")
                            .font(AppTypography.font(.body, size: 14))
                    }
                    .foregroundStyle(AgentPromptCardStyle.muted)
                    .padding(.leading, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.graphicalPress)
                .disabled(isSending)
            }
            Spacer(minLength: 0)
            if (question.currentTab ?? 0) > 0 {
                AgentPromptButton(title: "Back", isEnabled: !isSending) { act(.back) }
            }
            if question.multiSelect || question.tabs != nil {
                AgentPromptButton(title: question.tabs == nil ? (question.actionRow ?? "Submit") : "Next",
                                  primary: true, isEnabled: !isSending) { act(.next) }
            }
        }
        .frame(minHeight: question.multiSelect || question.tabs != nil ? 36 : 0)
    }

    /// The provider's last step for several questions: the answers, then submit.
    private var submitStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(question.summary.enumerated()), id: \.offset) { _, row in
                    Text(row.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " "))
                        .font(AppTypography.font(.body, size: 14))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgentPromptCardStyle.wellFill))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                AgentPromptButton(title: "Back", isEnabled: !isSending) { act(.back) }
                if let submit = question.options.first(where: { $0.label == "Submit answers" }) {
                    AgentPromptButton(title: submit.label, primary: true, isEnabled: !isSending) { act(.choose(submit.number)) }
                }
            }
        }
    }
}

// MARK: - Parts

/// A ticked box shows only the tick, with no border of its own (user, 2026-12-14).
// MARK: - Picker

/// A list the TUI shows to pick from, such as `/model` or `/config`: each
/// visible row as a button that picks it as Enter would, and Escape's way out.
private struct AgentPickerCard: View {
    let picker: AgentPickerPrompt
    let isSending: Bool
    let notice: String?
    let act: (AgentPromptAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(picker.title)
                    .font(AppTypography.font(.cardHeading, size: 15))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                if let subtitle = picker.subtitle {
                    Text(subtitle)
                        .font(AppTypography.font(.body, size: 13))
                        .foregroundStyle(AgentPromptCardStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 4) {
                ForEach(picker.options, id: \.position) { option in
                    Button { act(.choose(option.position)) } label: {
                        HStack(spacing: 10) {
                            Text(option.label)
                                .font(AppTypography.font(.body, size: 14))
                                .foregroundStyle(ProgramBoardStyle.primaryText)
                            if option.current {
                                LucideImage(.check, size: 13).foregroundStyle(ProgramBoardStyle.primaryText)
                            }
                            Spacer(minLength: 8)
                            if let detail = option.detail {
                                Text(detail)
                                    .font(AppTypography.font(.body, size: 13))
                                    .foregroundStyle(AgentPromptCardStyle.muted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        // A slash command menu's row (user, 2026-12-20).
                        .modifier(AgentMenuRow(highlighted: option.position == picker.highlighted))
                    }
                    .buttonStyle(.graphicalPress)
                    .disabled(isSending)
                    .accessibilityLabel(option.label)
                    .accessibilityValue([option.current ? "Current" : nil, option.detail].compactMap { $0 }.joined(separator: ", "))
                }
            }
            if let notice { AgentPromptNotice(text: notice) }
            HStack {
                Spacer(minLength: 0)
                AgentPromptButton(title: "Close", isEnabled: !isSending, help: "Close the list") {
                    act(.cancel)
                }
            }
        }
    }
}

struct AgentPromptCheckbox: View {
    let checked: Bool

    var body: some View {
        ZStack {
            if checked {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white)
                LucideImage(.check, size: 12)
                    .foregroundStyle(Color.black)
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
    }
}

struct AgentPromptOptionRow: ViewModifier {
    /// RR-641: panel lists are long, so their rows are shorter.
    var verticalPadding: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .padding(.leading, 12)
            .padding(.trailing, 14)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AgentPromptCardStyle.rowFill)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AgentPromptCardStyle.rowRim, lineWidth: 1))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A row in a menu a slash command opens, drawn as the slash command menu's
/// own rows: no box or edge, a fill only on the keyboard's row or under the
/// pointer (user, 2026-12-20).
struct AgentMenuRow: ViewModifier {
    var verticalPadding: CGFloat = 7
    var highlighted = false
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(fill))
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .animation(RelayMotion.hover, value: isHovered)
            .animation(RelayMotion.hover, value: highlighted)
    }

    private var fill: Color {
        if highlighted { return BoardDarkSurfaceStyle.cardActiveFill }
        return isHovered ? BoardDarkSurfaceStyle.tabActionHoverFill : Color.clear
    }
}

struct AgentPromptField: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AgentPromptCardStyle.wellFill))
    }
}

/// "Allow", "Deny", "Back", "Next": the frames' primary and secondary buttons.
struct AgentPromptButton: View {
    let title: String
    var primary = false
    var isEnabled = true
    var help: String?
    let action: () -> Void
    @State private var isHovered = false

    init(title: String, primary: Bool = false, isEnabled: Bool = true, help: String? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.primary = primary
        self.isEnabled = isEnabled
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTypography.font(.cardHeading, size: 14))
                .foregroundStyle(primary ? Color.black : Color.white)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        // One neutral step lighter under the pointer, as the app's
                        // actions are (user, 2026-12-20: the buttons had no hover).
                        .fill(primary ? Color.white.opacity(isHovered ? 0.88 : 1)
                              : isHovered ? BoardDarkSurfaceStyle.cardActiveFill : AgentPromptCardStyle.buttonFill)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(AgentPromptCardStyle.rowRim, lineWidth: primary ? 0 : 1)
                            .opacity(isHovered ? 1 : 0.85))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint(help ?? "")
        .accessibilityLabel(title)
    }
}

/// The frames' plain X: no fill until the pointer is over it (Figma 10e, 10f).
struct AgentPromptCloseButton: View {
    var isEnabled = true
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            LucideImage(.x, size: 16)
                .foregroundStyle(Color.white.opacity(isHovered ? 0.9 : 0.6))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? BoardDarkSurfaceStyle.tabActionHoverFill : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint("Skip this question")
        .accessibilityLabel("Skip this question")
    }
}

/// A control's ← and → steps: a bare arrow with no glass, filled only under
/// the pointer, as the close button is (user, 2026-12-20).
struct AgentPromptArrowButton: View {
    let title: String
    var isEnabled = true
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTypography.font(.cardHeading, size: 15))
                .foregroundStyle(Color.white.opacity(isHovered ? 1 : 0.6))
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? BoardDarkSurfaceStyle.cardActiveFill : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .accessibilityLabel(title == "←" ? "Less" : "More")
    }
}

struct AgentPromptNotice: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            LucideImage(.info, size: 14)
            Text(text)
                .font(AppTypography.font(.caption, size: 12))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ProgramBoardStyle.activeTrayOrange)
    }
}

/// Buttons in a row that wraps when the card is narrow.
struct AgentPromptFlow: Layout {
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
