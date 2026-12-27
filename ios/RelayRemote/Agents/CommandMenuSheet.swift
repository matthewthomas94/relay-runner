import RelayRemoteProtocol
import SwiftUI

// A slash command's menu (`/model`, `/effort`, `/mcp`, `/status`, `/resume`…)
// as a sheet over the chat, from the Figma template "Relay Remote · Slash
// command menus" (user, 2026-12-20): black like the dock, a grabber, the
// title with Back and close, plain menu rows that fill when highlighted,
// choices in the tab bar's style, and full-width buttons stacked 12 pt apart
// with the main one at the bottom. Questions and approvals stay in the chat.

extension PromptCardModel {
    /// A slash command's picker or live panel: shown as a sheet, not in the chat.
    var isMenu: Bool { card.kind == .picker || card.kind == .panel }

    /// The key that closes the menu or steps back out of it: the one the Mac
    /// marks `dismiss`, else a picker's `cancel`, else one named like it (a
    /// Mac older than the role).
    var dismissAction: PromptCardAction? {
        card.actions.first { $0.role == "dismiss" }
            ?? card.actions.first { $0.id == "cancel" }
            ?? card.actions.first { Self.dismissTitles.contains($0.title.lowercased()) }
    }

    private static let dismissTitles: Set<String> = ["close", "cancel", "esc", "back", "exit"]

    /// The panel's own "Back" row, which the sheet's header shows instead.
    var backRow: Int? {
        card.rows.firstIndex { $0.label.trimmingCharacters(in: .whitespaces).lowercased() == "back" }
    }

    /// The menu is a level inside another: its header steps back.
    var showsBack: Bool { backRow != nil || dismissAction?.title.lowercased() == "back" }

    /// Back: the panel's Back row, else its dismiss key when that goes back.
    func answerBack() -> PromptAnswer? {
        if let backRow { return answer(row: backRow) }
        guard showsBack else { return nil }
        return answerDismiss()
    }

    /// Close, a drag down or a tap outside: the dismiss key, even while an
    /// answer is on its way, so the sheet can always be put away.
    func answerDismiss() -> PromptAnswer? {
        dismissAction.map { PromptAnswer(agent: card.agent, cardId: card.cardId, action: $0.id) }
    }

    /// The sheet's body: the panel's items without the Back row.
    var sheetItems: [Item] {
        items.filter {
            if case .row(let index) = $0 { return index != backRow }
            return true
        }
    }

    /// The sheet's buttons: every key but the dismiss one, the main one last.
    var sheetActions: [PromptCardAction] {
        let rest = card.actions.filter { $0.id != dismissAction?.id }
        return rest.filter { $0.primary != true } + rest.filter { $0.primary == true }
    }

    /// A chooser option as the tab-style picker labels it: short, capitalised
    /// ("medium" → "Med", user 2026-12-20).
    static func shortOption(_ option: String) -> String {
        switch option.lowercased() {
        case "medium": return "Med"
        case "xhigh": return "XHigh"
        default: return option.prefix(1).uppercased() + option.dropFirst()
        }
    }

    /// A control's label without its leading glyph ("◐ Medium effort" → "Medium effort").
    static func controlLabel(_ label: String) -> String {
        String(label.drop { !$0.isLetter && !$0.isNumber }).trimmingCharacters(in: .whitespaces)
    }

    /// "Version:    2.1.353" as a key and its value, for a two-column line.
    static func keyValue(_ text: String) -> (key: String, value: String)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let key = text[..<colon].trimmingCharacters(in: .whitespaces)
        let after = text[text.index(after: colon)...]
        guard after.hasPrefix("  "), !key.isEmpty, key.count <= 24 else { return nil }
        let value = after.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : (key, value)
    }
}

/// The menu card an agents screen asks its container to show, with how to
/// answer it. Equal when the card is.
struct CommandMenuPresentation: Equatable {
    let model: PromptCardModel
    let answer: (PromptAnswer) -> Bool

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.model == rhs.model }
}

/// Hands the menu sheet to the container that covers the tab bar too.
struct CommandMenuSheetKey: PreferenceKey {
    static var defaultValue: CommandMenuPresentation? { nil }

    static func reduce(value: inout CommandMenuPresentation?, nextValue: () -> CommandMenuPresentation?) {
        value = nextValue() ?? value
    }
}

enum CommandMenuSheetMetrics {
    /// The sheet sits this far in from the screen's sides and bottom.
    static let inset: CGFloat = 8
    /// The sheet's corners, matched to the screen's.
    static let cornerRadius: CGFloat = 36
    /// The sheet never rises above this far from the top of the screen.
    static let topGap: CGFloat = 62
    static let scrimOpacity = 0.55
    static let horizontalPadding: CGFloat = 16
    /// Below the buttons, clear of the home indicator.
    static let bottomPadding: CGFloat = 22
    static let spacing: CGFloat = 16
    /// Between the stacked buttons (user, 2026-12-20).
    static let buttonSpacing: CGFloat = 12
    /// Dragged down this far, or flicked, the menu closes.
    static let dismissDistance: CGFloat = 110
    static let flickVelocity: CGFloat = 700
    static let titleStyle = RelayTextStyle(weight: .semiBold, size: 20, lineHeight: 24)
}

/// Draws the menu sheet over everything beneath it (`RelaySheetHost`).
/// Tapping the scrim, Close, or dragging the sheet's top down sends the
/// menu's dismiss key; the sheet goes at once and the Mac clears the card.
/// Back steps out of a nested menu.
struct CommandMenuSheetHost: View {
    let presentation: CommandMenuPresentation?
    /// The card the user put away, hidden until the Mac replaces or clears it.
    @State private var dismissedCard: String?
    /// Closing a menu inside another: the terminal's key only steps back a
    /// level, so each menu that comes up is sent its dismiss key too, hidden,
    /// until the Mac clears the card (at most `maxCloseSteps` levels).
    @State private var closeSteps = 0
    /// The title of the menu last sent its dismiss key: a redraw of it before
    /// it closes is not sent another, which would reach the chat's input.
    @State private var closingTitle: String?
    static let maxCloseSteps = 5

    private var shown: CommandMenuPresentation? {
        guard let presentation, closeSteps == 0, presentation.model.card.cardId != dismissedCard else { return nil }
        return presentation
    }

    var body: some View {
        RelaySheetHost(item: shown, dragReset: presentation?.model.card.cardId, dismiss: dismiss) { shown, room, dragHandle in
            CommandMenuSheet(model: shown.model, maxHeight: room, answer: shown.answer,
                             dismiss: { dismiss(shown) }, dragHandle: dragHandle)
        }
        .animation(RelaySheetMotion.rise, value: shown?.model.card.agent)
        .onChange(of: presentation?.model.card.cardId) { _, id in
            guard let id, let presentation else {
                closeSteps = 0
                dismissedCard = nil
                return
            }
            if closeSteps > 0, presentation.model.card.title == closingTitle {
                // The menu being closed, drawn again before it went.
                dismissedCard = id
            } else if closeSteps > 0, closeSteps < Self.maxCloseSteps, let answer = presentation.model.answerDismiss(),
                      presentation.answer(answer) {
                // The menu a level up: closed too.
                closeSteps += 1
                closingTitle = presentation.model.card.title
                dismissedCard = id
            } else {
                // A new card (a nested menu, or the next menu) shows again.
                closeSteps = 0
                if id != dismissedCard { dismissedCard = nil }
            }
        }
        // The Mac refused the close: the menu is still open, so it shows again.
        .onChange(of: presentation?.model.refusal) { _, refusal in
            guard refusal != nil else { return }
            closeSteps = 0
            dismissedCard = nil
        }
    }

    private func dismiss(_ presentation: CommandMenuPresentation) {
        RelayHaptics.press()
        guard let answer = presentation.model.answerDismiss(), presentation.answer(answer) else {
            RelayHaptics.failure()
            return
        }
        withAnimation(RelaySheetMotion.close) {
            dismissedCard = presentation.model.card.cardId
            closingTitle = presentation.model.card.title
            closeSteps = 1
        }
    }
}

enum RelaySheetMotion {
    static let rise = Animation.spring(duration: 0.42, bounce: 0.12)
    static let close = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)
}

/// The app's sheet over everything beneath it, for a slash command's menu and
/// an open note (RR-670): a black scrim, and the sheet rising from the bottom
/// while `item` is there. Tapping the scrim or dragging the sheet's top down
/// calls `dismiss`. `sheet` gets the item, the tallest it may be, and the
/// gesture for its top.
struct RelaySheetHost<Item, Sheet: View>: View {
    let item: Item?
    /// A change puts a dragged sheet back in place.
    var dragReset: String?
    let dismiss: (Item) -> Void
    @ViewBuilder let sheet: (Item, CGFloat, AnyGesture<Void>) -> Sheet
    @State private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if let item {
                Color.black
                    .opacity(CommandMenuSheetMetrics.scrimOpacity * Double(1 - min(drag / 400, 1)))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss(item) }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                GeometryReader { proxy in
                    VStack {
                        Spacer(minLength: 0)
                        sheet(item,
                              proxy.size.height - CommandMenuSheetMetrics.topGap
                                  - CommandMenuSheetMetrics.inset + proxy.safeAreaInsets.top,
                              AnyGesture(dragHandle(item).map { _ in }))
                            .padding(.horizontal, CommandMenuSheetMetrics.inset)
                            .padding(.bottom, CommandMenuSheetMetrics.inset)
                            .offset(y: drag)
                    }
                }
                .ignoresSafeArea(.container, edges: .vertical)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(RelaySheetMotion.rise, value: item == nil)
        .onChange(of: dragReset) { drag = 0 }
    }

    /// Dragging the sheet's top down: past the distance, or flicked, it closes.
    private func dragHandle(_ item: Item) -> some Gesture<DragGesture.Value> {
        DragGesture(minimumDistance: 6)
            .onChanged { drag = max(0, $0.translation.height) }
            .onEnded { value in
                if value.translation.height > CommandMenuSheetMetrics.dismissDistance
                    || value.velocity.height > CommandMenuSheetMetrics.flickVelocity {
                    dismiss(item)
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { drag = 0 }
                } else {
                    withAnimation(.spring(duration: 0.35, bounce: 0.2)) { drag = 0 }
                }
            }
    }
}

/// The sheet itself: its height follows its content, up to `maxHeight`,
/// beyond which the body scrolls under the header and buttons.
struct CommandMenuSheet<Handle: Gesture>: View {
    let model: PromptCardModel
    let maxHeight: CGFloat
    let answer: (PromptAnswer) -> Bool
    let dismiss: () -> Void
    let dragHandle: Handle
    @State private var typed = ""
    @State private var bodyHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 0
    @FocusState private var fieldFocused: Bool

    private typealias M = CommandMenuSheetMetrics
    static var noteStyle: RelayTextStyle { RelayTextStyle(weight: .regular, size: 13, lineHeight: 16) }
    static var titleStyle: RelayTextStyle { M.titleStyle }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: M.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: M.spacing) {
            VStack(spacing: M.spacing) {
                SheetGrabber()
                header
                if let tabs = model.card.tabs, !tabs.isEmpty, model.card.tabsSelectable == true { tabBar(tabs) }
            }
            .contentShape(Rectangle())
            .gesture(dragHandle)
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: max(0, min(bodyHeight, maxHeight - chromeHeight)))
            footer
        }
        .padding(.horizontal, M.horizontalPadding)
        .padding(.bottom, M.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelayJetBackground(shape: shape))
        .clipShape(shape)
        .opacity(model.isBusy ? 0.7 : 1)
        .animation(RelayMotion.enter, value: model.isBusy)
        .animation(RelayMotion.enter, value: model.notice)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chromeHeight = $0 - min(bodyHeight, $0) }
        .onChange(of: model.card.cardId) { _, _ in if model.card.field?.action != "type" { typed = "" } }
        .onChange(of: model.refusal) { _, refusal in if refusal != nil { RelayHaptics.failure() } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
        .accessibilityLabel(model.card.title)
    }

    private func send(_ answer: PromptAnswer?) {
        guard let answer else { return }
        RelayHaptics.press()
        if !self.answer(answer) { RelayHaptics.failure() }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if model.showsBack {
                iconButton(back: true) { send(model.answerBack()) }
                    .accessibilityLabel("Back")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.card.title)
                    .relayTextStyle(Self.titleStyle)
                    .foregroundStyle(RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = model.card.subtitle {
                    Text(subtitle)
                        .relayTextStyle(.subtitle)
                        .foregroundStyle(RelayColor.neutral7)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            iconButton(back: false, action: dismiss)
                .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private var footer: some View {
        let actions = model.sheetActions
        if model.notice != nil || !actions.isEmpty {
            VStack(spacing: M.buttonSpacing) {
                if let notice = model.notice {
                    HStack(alignment: .top, spacing: 6) {
                        LucideImage(.triangleExclamationPoint, size: 14)
                        Text(notice).relayTextStyle(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(RelayColor.brand)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.relayRise)
                }
                let secondary = actions.filter { $0.primary != true }
                if secondary.count > 2 {
                    // Many keys (`/resume`'s): two to a row, the main one still below.
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                              spacing: 8) {
                        ForEach(secondary, id: \.id) { button($0) }
                    }
                } else {
                    ForEach(secondary, id: \.id) { button($0) }
                }
                ForEach(actions.filter { $0.primary == true }, id: \.id) { button($0) }
            }
        }
    }

    private func button(_ action: PromptCardAction) -> some View {
        Button { send(model.answer(action: action.id)) } label: {
            Text(action.title).lineLimit(1)
        }
        .buttonStyle(RelayButtonStyle(role: action.primary == true ? .primary : .secondary, fullWidth: true))
        .disabled(model.isBusy)
        .accessibilityLabel(action.title)
    }

    private func iconButton(back: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if back {
                    LucideImage(.chevronRight, size: 18).rotationEffect(.degrees(180))
                } else {
                    LucideImage(.x, size: 18)
                }
            }
            .foregroundStyle(RelayColor.neutral10)
        }
        .buttonStyle(MenuIconButtonStyle())
    }

    // MARK: Body

    private var content: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let message = model.card.message {
                Text(message)
                    .relayTextStyle(.body)
                    .foregroundStyle(RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            ForEach(Array(model.sheetItems.enumerated()), id: \.offset) { _, item in itemView(item) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func itemView(_ item: PromptCardModel.Item) -> some View {
        switch item {
        case .text(let text, let muted):
            if let pair = PromptCardModel.keyValue(text) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(pair.key).foregroundStyle(RelayColor.neutral7).frame(width: 112, alignment: .leading)
                    Text(pair.value).foregroundStyle(muted ? RelayColor.neutral7 : RelayColor.neutral10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .relayTextStyle(.subtitle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            } else {
                Text(text.trimmingCharacters(in: .whitespaces))
                    .relayTextStyle(.subtitle)
                    .foregroundStyle(muted ? RelayColor.neutral7 : RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
            }
        case .heading(let text):
            Text(text)
                .relayTextStyle(RelayTextStyle(weight: .semiBold, size: 13, lineHeight: 16))
                .foregroundStyle(RelayColor.neutral10.opacity(0.6))
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
        case .row(let index):
            rowView(index)
        case .field:
            fieldView.padding(.vertical, 6)
        case .chooser:
            if let chooser = model.card.chooser { chooserView(chooser).padding(.vertical, 6) }
        case .control(let label, let actions):
            controlView(label, actions).padding(.vertical, 6)
        case .more(let text):
            Text(text).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                .padding(.horizontal, 12).padding(.vertical, 6)
        case .rule:
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.vertical, 8)
        }
    }

    /// A menu row: plain, filled when highlighted, as the Mac's menus are.
    private func rowView(_ index: Int) -> some View {
        let row = model.card.rows[index]
        let highlighted = model.isHighlighted(index)
        let disabled = row.disabled == true
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { send(model.answer(row: index)) } label: {
            HStack(spacing: 10) {
                if let checked = row.checked {
                    PromptCheckbox(checked: checked)
                } else if let mark = row.mark {
                    MenuRowMark(mark: mark)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.label).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                        if row.current == true { LucideImage(.check, size: 15).foregroundStyle(RelayColor.neutral10) }
                    }
                    if let note = row.note {
                        Text(note).relayTextStyle(Self.noteStyle).foregroundStyle(RelayColor.neutral7).lineLimit(3)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                Spacer(minLength: 8)
                if let detail = row.detail {
                    Text(detail)
                        .relayTextStyle(.subtitle)
                        .foregroundStyle(RelayColor.neutral7)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(shape.fill(RelayColor.neutral4.opacity(highlighted ? 0.65 : 0)))
            .contentShape(shape)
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

    /// A line with keys of its own, such as `/model`'s effort: arrows as icon buttons.
    private func controlView(_ label: String, _ actions: [PromptCardAction]) -> some View {
        HStack(spacing: 8) {
            Text(PromptCardModel.controlLabel(label))
                .relayTextStyle(.body)
                .foregroundStyle(RelayColor.neutral10)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(actions, id: \.id) { action in
                if action.title == "←" || action.title == "→" {
                    Button { send(model.answer(action: action.id)) } label: {
                        LucideImage(.chevronRight, size: 18)
                            .rotationEffect(.degrees(action.title == "←" ? 180 : 0))
                            .foregroundStyle(RelayColor.neutral10)
                    }
                    .buttonStyle(MenuIconButtonStyle())
                    .disabled(model.isBusy)
                    .accessibilityLabel(action.title == "←" ? "Less" : "More")
                } else {
                    Button { send(model.answer(action: action.id)) } label: { Text(action.title).lineLimit(1) }
                        .buttonStyle(RelayButtonStyle(role: .secondary, height: 36))
                        .disabled(model.isBusy)
                }
            }
        }
        .padding(.leading, 12)
    }

    /// A panel's tabs, in the tab bar's style: a glass pill on the one shown.
    private func tabBar(_ tabs: [PromptCardTab]) -> some View {
        MenuSegments(options: tabs.map(\.title), selected: model.card.activeTab, enabled: !model.isBusy) {
            send(model.answer(tab: $0))
        }
    }

    /// `/effort`'s levels in the same style, with short labels and the captions above.
    private func chooserView(_ chooser: PromptCardChooser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let captions = chooser.captions, captions.count == 2 {
                HStack {
                    Text(captions[0])
                    Spacer(minLength: 8)
                    Text(captions[1])
                }
                .relayTextStyle(Self.noteStyle)
                .foregroundStyle(RelayColor.neutral7)
                .padding(.horizontal, 4)
            }
            MenuSegments(options: chooser.options.map(PromptCardModel.shortOption), selected: chooser.selected,
                         enabled: !model.isBusy) { send(model.answer(option: $0)) }
        }
    }

    @ViewBuilder
    private var fieldView: some View {
        if let field = model.card.field {
            VStack(alignment: .leading, spacing: 4) {
                if let label = field.label {
                    Text(label).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7).padding(.leading, 4)
                }
                let well = RoundedRectangle(cornerRadius: 12, style: .continuous)
                if model.fieldIsEditable {
                    HStack(spacing: 8) {
                        TextField("", text: $typed, prompt: Text(field.placeholder ?? "Type here")
                            .foregroundStyle(RelayColor.neutral7))
                            .relayTextStyle(.body)
                            .foregroundStyle(RelayColor.neutral10)
                            .focused($fieldFocused)
                            .submitLabel(.send)
                            .onSubmit(submitField)
                            .disabled(model.isBusy)
                            .accessibilityLabel(field.label ?? field.placeholder ?? "Answer")
                        if !typed.isEmpty || field.action != "type" {
                            Button(action: submitField) { Text(model.fieldSubmitTitle) }
                                .buttonStyle(RelayButtonStyle(role: .secondary, height: 36))
                                .disabled(model.isBusy || model.answer(text: typed) == nil)
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 4)
                    .frame(minHeight: 44)
                    .background(well.fill(Color.black.opacity(0.5)))
                    .overlay(well.strokeBorder(Color.white.opacity(fieldFocused ? 0.26 : 0.1), lineWidth: 1))
                    if let text = field.text, typed.isEmpty, field.action == "type" {
                        Text("On the Mac: \(text)").relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                            .padding(.leading, 4)
                    }
                } else if let text = field.text {
                    Text(text)
                        .relayTextStyle(.body)
                        .foregroundStyle(RelayColor.neutral10)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(well.fill(Color.black.opacity(0.5)))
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
}

/// The bar at the top of a sheet that says it can be dragged down.
struct SheetGrabber: View {
    var body: some View {
        Capsule().fill(Color.white.opacity(0.25)).frame(width: 36, height: 5).padding(.top, 8)
    }
}

/// Choices in the tab bar's style (user, 2026-12-20): one dark container, a
/// glass pill under the one chosen. Scrolls sideways when they don't fit.
struct MenuSegments: View {
    let options: [String]
    let selected: Int?
    var enabled = true
    let choose: (Int) -> Void

    var body: some View {
        let container = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ViewThatFits(in: .horizontal) {
            row(fill: true)
            ScrollView(.horizontal) { row(fill: false) }.scrollIndicators(.hidden)
        }
        .padding(4)
        .background(container.fill(RelayColor.neutral3.opacity(0.5)))
        .animation(RelayMotion.enter, value: selected)
    }

    private func row(fill: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let current = index == selected
                let pill = RoundedRectangle(cornerRadius: 12, style: .continuous)
                Button { if !current { choose(index) } } label: {
                    Text(option)
                        .relayTextStyle(.subtitle)
                        .foregroundStyle(current ? RelayColor.neutral10 : RelayColor.neutral7)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(maxWidth: fill ? .infinity : nil, minHeight: 36)
                        .background {
                            if current {
                                pill.fill(RelayGlass.selected.tint)
                                    .overlay(RelayGlassRim(shape: pill, light: RelayGlass.selected.rimLight))
                            }
                        }
                        .contentShape(pill)
                }
                .buttonStyle(.relayPlain)
                .disabled(!enabled)
                .accessibilityLabel(option)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
    }
}

/// A square glass key holding one icon: close, back and a control's arrows.
struct MenuIconButtonStyle: ButtonStyle {
    static let size: CGFloat = 36

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: RelayMetrics.buttonRadius, style: .continuous)
        configuration.label
            .frame(width: Self.size, height: Self.size)
            .modifier(RelayGlassSurface(glass: configuration.isPressed ? .selected : .control, shape: shape))
            .contentShape(shape)
            .relayPressed(configuration.isPressed)
            .modifier(MenuIconEnabled())
    }
}

private struct MenuIconEnabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View { content.opacity(isEnabled ? 1 : 0.4) }
}

/// A row's status mark: ✔ a tick in a circle, ⚠ a warning, ◯ an empty
/// circle, ✘ a cross; anything else as the Mac wrote it.
private struct MenuRowMark: View {
    let mark: String

    var body: some View {
        Group {
            switch mark.trimmingCharacters(in: .whitespaces) {
            case "✔", "✓", "√":
                LucideImage(.check, size: 13)
                    .foregroundStyle(RelayColor.neutral10)
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(RelayColor.neutral10, lineWidth: 1.4))
            case "⚠", "⚠️":
                LucideImage(.triangleExclamationPoint, size: 16).foregroundStyle(RelayColor.brand)
            case "◯", "○", "◌":
                Circle().strokeBorder(RelayColor.neutral6, lineWidth: 1.4).frame(width: 16, height: 16)
            case "✘", "✗", "✕", "×":
                LucideImage(.x, size: 16).foregroundStyle(RelayColor.error)
            default:
                Text(mark).relayTextStyle(.subtitle).foregroundStyle(RelayColor.neutral10.opacity(0.9))
            }
        }
        .frame(minWidth: 18)
        .accessibilityHidden(true)
    }
}
