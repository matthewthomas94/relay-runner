import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// The open note (30c) over the Notetaker tab and the tab bar, in the app's
/// sheet (`RelaySheetHost`).
struct NoteSheetHost: View {
    let model: AppModel
    var sample: NotesFeed?
    /// Debug only: opens with the text box taking text or Delete armed.
    var startsFocused = false
    var startsArmed = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var notes: NotesModel { model.notes }
    private var session: RemoteSession? { sample == nil ? model.session : nil }

    var body: some View {
        let feed = sample ?? NotesFeed(session: model.session)
        let shown = notes.isOpen ? notes.shown : nil
        // A title and summary still being prepared arrive while it is open.
        let latest = shown.flatMap { feed.entry($0.id) }
        RelaySheetHost(item: shown, dragReset: shown?.id, dismiss: { _ in close() }) { note, room, dragHandle in
            // A floating banner would lie over the title and X, so the sheet starts under it.
            let banner = feed.isUnreachable || feed.isStale ? RelayBannerMetrics.height + RelayBannerMetrics.top + 6 : 0
            NoteSheet(notes: notes, note: latest ?? note, height: room - banner, isUnreachable: feed.isUnreachable,
                      startsFocused: startsFocused, startsArmed: startsArmed, close: close, dragHandle: dragHandle)
                .id(note.id)
                .animation(reduceMotion ? nil : RelayMotion.move, value: banner)
        }
        .environment(\.linkPreviewSource, LinkPreviewSource(state: { session?.linkPreviews[$0] },
                                                             imageURL: { session?.linkPreviewImageURL($0) },
                                                             request: { session?.requestLinkPreview($0) }))
        .onChange(of: latest) { old, new in
            if old?.id == new?.id, new != nil { notes.load() }
        }
        // A connection that comes back, or the app returning, asks again; the text on screen stays.
        .onChange(of: session?.state) { _, state in
            if notes.isOpen, state == .connected || state == .connectedToApp { notes.load() }
        }
    }

    private func close() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        notes.close()
    }
}

/// The small line and title with X, then the summary, Copy note, Copy
/// transcript and Delete, a divider and the chat about the note, all
/// scrolling together over the text box, which stays at the bottom.
struct NoteSheet: View {
    let notes: NotesModel
    let note: NoteEntry
    let height: CGFloat
    let isUnreachable: Bool
    var startsFocused = false
    var startsArmed = false
    let close: () -> Void
    let dragHandle: AnyGesture<Void>

    @State private var viewport: CGFloat = 0
    @State private var position = ScrollPosition()
    @State private var fade = EdgeFade.none
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias M = CommandMenuSheetMetrics
    /// Who answers, as on the Mac (`NoteChatPanel.answererName`).
    static let answerer = "Notetaker"
    /// The summary's lines are set a little further apart than Body's (Figma 30c).
    private static let summaryStyle = RelayTextStyle(weight: .regular, size: 16, lineHeight: 22)

    private var conversation: NotesModel.Conversation { notes.conversation(note.id) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: M.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: M.spacing) {
            VStack(spacing: M.spacing) {
                SheetGrabber()
                header
            }
            .contentShape(Rectangle())
            .gesture(dragHandle)
            scroller
            NoteQuestionBox(draft: Binding(get: { conversation.draft }, set: { notes.setDraft($0, for: note.id) }),
                            canSend: conversation.canSend && !isUnreachable, focused: $fieldFocused) { notes.ask(note.id) }
        }
        .padding(.horizontal, M.horizontalPadding)
        .padding(.bottom, M.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: max(0, height))
        .background(RelayJetBackground(shape: shape))
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .onAppear { if startsFocused { fieldFocused = true } }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(note.eyebrow()).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                Text(note.title)
                    .relayTextStyle(M.titleStyle).foregroundStyle(RelayColor.neutral10)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Button(action: close) { LucideImage(.x, size: 18).foregroundStyle(RelayColor.neutral10) }
                .buttonStyle(MenuIconButtonStyle())
                .accessibilityLabel("Close")
        }
    }

    private var scroller: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: M.spacing) {
                VStack(alignment: .leading, spacing: M.spacing) {
                    summary
                    NoteActions(notes: notes, note: note, isUnreachable: isUnreachable, startsArmed: startsArmed)
                    // Why there is no title or summary yet, as the Mac says it.
                    if let status = note.status {
                        Text(status).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice = notes.notice { NoteNotice(text: notice).transition(.opacity) }
                    Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                }
                .animation(RelayMotion.enter, value: notes.notice)
                Spacer(minLength: 0)
                chat
            }
            // A short conversation sits against the text box, as in any chat.
            .frame(maxWidth: .infinity, minHeight: viewport, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { fieldFocused = false }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        // With a conversation the newest message stays in view as the
        // keyboard comes up; without one, the summary does.
        .defaultScrollAnchor(conversation.messages.isEmpty ? .top : .bottom)
        .scrollPosition($position)
        .modifier(ScrollEdgeFade(fade: $fade))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
        .onChange(of: conversation.messages.count) { showNewest() }
        .onChange(of: conversation.isPending) { showNewest() }
        .opacity(isUnreachable ? 0.3 : 1)
        .animation(RelayMotion.enter, value: isUnreachable)
    }

    private func showNewest() {
        withAnimation(reduceMotion ? nil : AgentChatFeed.feedChange) { position.scrollTo(edge: .bottom) }
    }

    // MARK: Summary

    private enum SummaryPhase: Equatable {
        case loading, ready(String?), failed(String)

        var kind: Int {
            switch self {
            case .loading: 0
            case .ready: 1
            case .failed: 2
            }
        }
    }

    private var summaryPhase: SummaryPhase {
        if let detail = notes.detail { return .ready(detail.summary) }
        return notes.detailFailure.map(SummaryPhase.failed) ?? .loading
    }

    /// A skeleton of the summary while it loads, then the text; nothing for a
    /// note that has none.
    @ViewBuilder
    private var summary: some View {
        let phase = summaryPhase
        if phase != .ready(nil) {
            ZStack(alignment: .topLeading) {
                switch phase {
                case .loading:
                    SkeletonField(label: "Loading the summary") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach([1, 0.94, 0.62], id: \.self) { SkeletonLine(fraction: $0) }
                        }
                        .padding(.vertical, 6)
                    }
                    .transition(.relaySkeleton)
                case .ready(let text):
                    Text(text ?? "")
                        .relayScaledTextStyle(Self.summaryStyle).foregroundStyle(RelayColor.neutral10)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .transition(reduceMotion ? .opacity : .relayAfterSkeleton)
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 12) {
                        Text(message).relayTextStyle(.body).foregroundStyle(RelayColor.neutral7)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Retry") { notes.load() }.buttonStyle(.relaySecondary)
                    }
                    .transition(reduceMotion ? .opacity : .relayAfterSkeleton)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(RelayMotion.enter, value: phase.kind)
        }
    }

    // MARK: Chat

    private var chat: some View {
        let conversation = conversation
        let rows = AgentChatFeed(name: Self.answerer, messages: [])
        return VStack(spacing: 20) {
            ForEach(conversation.messages) { message in
                VStack(alignment: .leading, spacing: 4) {
                    rows.row(ChatMessage(id: message.id, role: message.role == .user ? .user : .agent, text: message.text,
                                         date: message.date, rowKind: message.role == .user ? nil : .reply),
                             speaking: false, waiting: false)
                    if message.isCut {
                        Text("The answer was too long to send whole.")
                            .relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                    }
                }
                // The Agents chat's bubbles at the width they have there: the
                // sheet is 8 pt narrower on each side than that chat.
                .padding(message.role == .user ? .leading : .trailing, -2 * M.inset)
                .transition(Self.entrance(reduceMotion))
            }
            if let since = conversation.pendingSince {
                WorkingRow(name: Self.answerer, work: AgentWork(agent: "notetaker", working: true,
                                                                since: since.timeIntervalSince1970,
                                                                activity: "reading this note"))
                    .transition(.opacity)
            } else if let failure = conversation.failure {
                // Where the answer would go; the question stays above it.
                HStack(alignment: .center, spacing: 12) {
                    NoteNotice(text: failure)
                    Button("Retry") { notes.retry(note.id) }
                        .buttonStyle(.relaySecondary)
                        .disabled(isUnreachable)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? RelayMotion.enter : AgentChatFeed.feedChange, value: conversation.messages.map(\.id))
        .animation(RelayMotion.enter, value: conversation.isPending)
        .animation(RelayMotion.enter, value: conversation.failure)
    }

    /// A message rises in from below, as in the Agents chat.
    private static func entrance(_ reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .relaySurface.combined(with: .offset(y: 32)), removal: .opacity)
    }
}

/// Why something was not done, as the slash command sheet says it.
private struct NoteNotice: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            LucideImage(.triangleExclamationPoint, size: 14)
            Text(text).relayTextStyle(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(RelayColor.brand)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Copy note, Copy transcript and Delete on one row. One that cannot work
/// yet is disabled.
private struct NoteActions: View {
    let notes: NotesModel
    let note: NoteEntry
    let isUnreachable: Bool
    var startsArmed = false

    var body: some View {
        HStack(spacing: 8) {
            copyButton("Copy note", .markdown, available: notes.detail?.hasMarkdown == true)
            copyButton("Copy transcript", .transcript, available: notes.detail?.hasTranscript == true)
            // The Mac refuses to delete a note that is still being recorded.
            NoteDeleteButton(isEnabled: note.recordingState == .completed && !isUnreachable && !notes.deleting.contains(note.id),
                             startsArmed: startsArmed) { notes.delete() }
        }
    }

    private func copyButton(_ title: String, _ format: NoteTextFormat, available: Bool) -> some View {
        let phase = notes.copies[format]
        let label = phase == .copied ? "Copied" : phase == .fetching ? "Copying…" : title
        return Button { notes.copy(format) } label: {
            RelaySwap(label) { label in
                // The label keeps its size while Delete, armed, takes more of the row.
                Text(label).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, -10)
            }
        }
        .buttonStyle(RelayButtonStyle(role: .secondary, fullWidth: true))
        .disabled(!available || isUnreachable || phase == .fetching)
        .accessibilityLabel(label)
    }
}

/// The red bin. The first tap asks "Confirm?" for four seconds; only a second
/// tap in that time deletes (`TwoStepConfirmation`).
private struct NoteDeleteButton: View {
    let isEnabled: Bool
    var startsArmed = false
    let action: () -> Void

    @State private var confirmation = TwoStepConfirmation()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The label's width inside the button's 16 pt sides: a 44 pt square,
    /// and wide enough for "Confirm?".
    private static let iconWidth: CGFloat = 12
    private static let confirmWidth: CGFloat = 56

    var body: some View {
        let armed = confirmation.isArmed
        Button(action: press) {
            RelaySwap(armed) { armed in
                if armed {
                    Text("Confirm?").fixedSize()
                } else {
                    LucideImage(.trash, size: 18)
                }
            }
            .frame(width: armed ? Self.confirmWidth : Self.iconWidth)
        }
        .buttonStyle(.relayDanger)
        .animation(reduceMotion ? nil : RelayMotion.move, value: armed)
        .disabled(!isEnabled)
        .accessibilityLabel(armed ? "Confirm delete" : "Delete")
        .accessibilityHint(armed ? "Deletes the note" : "Asks you to confirm")
        .onChange(of: isEnabled) { if !isEnabled { confirmation.disarm() } }
        .onChange(of: scenePhase) { if scenePhase != .active { confirmation.disarm() } }
        .onAppear { if startsArmed { _ = confirmation.press() } }
        .task(id: confirmation.armedAt) {
            guard confirmation.isArmed, !startsArmed else { return }
            try? await Task.sleep(for: .seconds(TwoStepConfirmation.armedDuration))
            if !Task.isCancelled { confirmation.disarm() }
        }
    }

    private func press() {
        if confirmation.press() {
            action()
        } else {
            AccessibilityNotification.Announcement("Confirm delete?").post()
        }
    }
}

/// "Ask about this note" and Send, as the Agents dock's text box.
private struct NoteQuestionBox: View {
    @Binding var draft: String
    let canSend: Bool
    var focused: FocusState<Bool>.Binding
    let send: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("", text: $draft, prompt: Text("Ask about this note").foregroundStyle(RelayColor.neutral7), axis: .vertical)
                .lineLimit(1...AgentDock.maxLines)
                .relayTextStyle(.body)
                .foregroundStyle(RelayColor.neutral10)
                .tint(RelayColor.neutral10)
                .focused(focused)
                .submitLabel(.send)
                // A field that grows types Return as a new line, so the
                // keyboard's Send key sends (as in `AgentDock`).
                .onChange(of: draft) { old, new in
                    guard new.count == old.count + 1,
                          new.filter({ $0 == "\n" }).count > old.filter({ $0 == "\n" }).count else { return }
                    draft = old
                    sendIfPossible()
                }
                .accessibilityLabel("Ask about this note")
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .frame(minHeight: 44, alignment: .leading)
            Button(action: sendIfPossible) {
                AgentDock.sendFace(.arrowUp, lit: canSend, iconColor: canSend ? RelayColor.neutral10 : RelayColor.neutral7)
            }
            .buttonStyle(.relayPlain)
            .disabled(!canSend)
            .animation(RelayMotion.dockSwap, value: canSend)
            .accessibilityLabel("Send")
            .padding(4)
        }
        .modifier(FieldSurface(stroke: AgentDock.sendFill))
    }

    private func sendIfPossible() {
        if canSend { send() }
    }
}
