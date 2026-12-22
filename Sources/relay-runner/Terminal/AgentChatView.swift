import AppKit
import SwiftUI

enum AgentChatLayout {
    /// The chat's column: wide windows keep it centred instead of stretching
    /// lines from edge to edge.
    static let columnMaxWidth: CGFloat = 820
    /// A reply's longest line, about 80 characters of body text.
    static let replyMaxWidth: CGFloat = 720
    static let userBubbleMaxWidth: CGFloat = 560
    /// Relay Remote's chat bubbles: 16 pt corners (`RelayMetrics.panelRadius`).
    static let bubbleCornerRadius: CGFloat = 16
    /// An agent's reply: Relay Remote's dark panel glass, #0c0f13 at 75%,
    /// in place of the shell's black.
    static let replyFill = GraphicalTheme.neutral2.opacity(0.75)
    static let rowSpacing: CGFloat = 18
    static let sideInset: CGFloat = 20
    /// RR-632: the chat box's bottom sits level with the bottom of the split's
    /// divider, this far above the panel's bottom edge.
    static let bottomInset: CGFloat = AgentPanelLayout.inset
    /// How close to the newest row still counts as following the chat.
    static let followDistance: CGFloat = 48
    /// The text box grows to this many lines, then scrolls.
    static let composerMaxLines = 8
    /// How many of the newest messages the feed lays out (20 since the user
    /// asked, 2026-12-15: they rarely read past ten); "Show earlier" adds
    /// this many more. Every paragraph is selectable, and each selectable
    /// paragraph is its own AppKit view, so a full 200-row chat made every
    /// layout of the window slow (user, 2026-12-15: the app lagged).
    static let feedPage = 20
    /// Rows past `feedPage` a feed gathers before it goes back to one page.
    static let feedSlack = 10
    /// The furthest rows glide for one change: gliding a long reply's whole
    /// height would read as scrolling.
    static let riseLimit: CGFloat = 200
}

/// RR-556: the selected agent's chat, in the Workspace panel where its
/// terminal is. The Mac's counterpart of the iPhone's `AgentChatFeed` and
/// `AgentDock`: the user's turns, the agent's full replies as Markdown, quiet
/// progress and status rows, and a text box that sends through the bridge.
struct AgentChatPanel: View {
    @Bindable var model: AgentChatModel
    let agent: SessionAgent
    /// False while the agent cannot take a message: starting, or stopped.
    var canMessage = true
    /// The agent's session is starting: a skeleton of the chat stands in for
    /// it, over a row where the agent powers up.
    var isStarting = false
    /// Why the text box is off, shown in it.
    var unavailableReason: String?
    /// The session's working folder, which relative paths in a reply are under.
    var workingDirectory: String?
    /// Bumped by the app to move keyboard focus to the text box.
    var focusRequest = 0
    var chooseFiles: (@escaping ([URL]) -> Void) -> Void = { _ in }
    /// RR-634: starts the stopped agent, as its tab does.
    var startAgent: () -> Void = {}
    /// RR-634: drops the message the Mac is recording for this agent.
    var cancelRecording: () -> Void = {}
    var switchToTerminal: () -> Void = {}
    /// A web page or HTML file opens in the browser beside the chat.
    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The CLI the agent runs, whose commands and skills `/` and `$` list.
    var provider: GeneralConfig.AgentProvider = .claude

    /// Whether the feed follows its newest row; a test passes its own to read it.
    @State var follow = AgentChatFollowState()
    /// The oldest message the feed shows. Held by id, so a new message at the
    /// bottom never takes one off the top as it arrives.
    @State private var firstShown: AgentChatMessage.ID?
    /// How far the rows above glide when the feed's end changes, and the
    /// working row or card when a waiting message arrives under it.
    @State private var feedRise = AgentChatRise()
    @State private var waitingRise = AgentChatRise()
    /// Keeps a working row or card that is leaving with the rows above it.
    @State private var leavingRise = AgentChatRise()

    @FocusState private var composerFocused: Bool
    @State private var pasteMonitor: Any?
    /// The commands and skills `/` and `$` list, read when first typed.
    @State private var commands = AgentChatCommandList()
    /// Up and Down through the typed messages; rebuilt when the box is edited.
    @State private var history: AgentChatHistory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let bottomID = "agent-chat-bottom"

    /// RR-634: the chat, then the spoken messages still waiting to be sent.
    private var messages: [AgentChatMessage] { model.feed(agent) }
    private var isWorking: Bool { model.isWorking(agent) }
    private var screen: AgentChatScreenState { model.screen(agent) }
    private var need: AgentTerminalNeed.Reason? { model.terminalNeeds[agent] }
    /// RR-636: the prompt the agent waits on, answerable here.
    private var card: AgentPromptCard? { model.promptCards[agent] }

    var body: some View {
        VStack(spacing: 0) {
            feed
            // RR-636 (10d): the banner sits on the text box. It animates in
            // its own stack, so the feed above is resized once and not on
            // every frame of the transition.
            VStack(spacing: 0) {
                if let need {
                    AgentTerminalNeedBanner(reason: need, agentName: agent.name, switchToTerminal: switchToTerminal)
                        .padding(.top, 10)
                        .transition(.relayElement)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: need)
            modeLine
            composer
                // The list rises over the feed from the box's top edge.
                .overlay(alignment: .top) {
                    ZStack(alignment: .bottom) { commandList }
                        .frame(maxWidth: AgentChatLayout.columnMaxWidth)
                        .alignmentGuide(.top) { $0[.bottom] + 8 }
                        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: commandMatches.map(\.id))
                }
                .zIndex(1)
                .padding(.top, 10)
            // The mode and context use sit under the box, as the TUI draws them.
            modeRow
                .frame(maxWidth: AgentChatLayout.columnMaxWidth)
                .padding(.top, hasModeRow ? 6 : 0)
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.permissionModes[agent])
        }
        .padding(.horizontal, AgentChatLayout.sideInset)
        .padding(.top, 14)
        .padding(.bottom, AgentChatLayout.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // RR-632: a click anywhere in the chat pane gives the text box the
        // keyboard, as a click in the terminal pane gives it the terminal.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { composerFocused = true })
        .environment(\.colorScheme, .dark)
        .environment(\.openURL, OpenURLAction { url in
            // Web pages and HTML files open in the browser beside the chat.
            if AgentBrowser.opensHere(url) {
                openInBrowser(url)
                return .handled
            }
            // Any other path in a reply is shown in Finder, not opened or run.
            guard url.isFileURL else { return .systemAction }
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return .handled
        })
        .dropDestination(for: URL.self) { urls, _ in
            model.attach(urls, to: agent)
            return urls.contains(where: \.isFileURL)
        }
        .onAppear {
            composerFocused = true
            installPasteMonitor()
        }
        .onDisappear {
            if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
            pasteMonitor = nil
            model.stopDictation()
        }
        .onChange(of: focusRequest) { _, _ in composerFocused = true }
        .onChange(of: draft) { _, new in
            loadCommandsIfNeeded()
            // An edit, or a message sent, starts the history over.
            if let history, !history.owns(new) { self.history = nil }
        }
        .onChange(of: canMessage) { _, _ in installPasteMonitor() }
        .onChange(of: agent) { _, _ in
            // The words heard so far stay in the previous agent's box.
            model.stopDictation()
            installPasteMonitor()
            follow.isFollowing = true
            follow.hasUnseen = false
            composerFocused = true
        }
    }

    // MARK: Feed

    /// An agent waiting on its terminal is not loading; its banner says why.
    private var isLoading: Bool { isStarting && need == nil }

    private var feed: some View {
        ZStack {
            if isLoading {
                VStack(alignment: .leading, spacing: AgentChatLayout.rowSpacing) {
                    SkeletonLoader(layout: .agentChat, label: "Loading \(agent.name)'s chat")
                    AgentChatWorkingRow(agentName: agent.name, orbPhase: Double(agent.order) * 2.3,
                                        orbActivity: .starting, agent: agent,
                                        text: "\(agent.name) is powering up", stop: nil)
                        .padding(.bottom, 8)
                }
                .frame(maxWidth: AgentChatLayout.columnMaxWidth)
                .padding(.top, 8)
                .transition(.asymmetric(
                    insertion: .dotDisintegrateReplacing.combined(with: .opacity.animation(RelayMotion.replacingEnter)),
                    removal: .dotDisintegrateReplacing.combined(with: .opacity.animation(DotPresence.exit))
                ))
            } else {
                conversation.transition(.relayAfterDots(.surface))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isLoading)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ZStack {
                if messages.isEmpty, !isWorking, card == nil {
                    hint.transition(.relayReplacing(.text))
                } else {
                    thread(proxy).transition(.relayReplacing(.surface))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: messages.isEmpty && !isWorking && card == nil)
            .overlay(alignment: .bottom) {
                ZStack {
                    if !follow.isFollowing, !messages.isEmpty {
                        AgentChatJumpButton(hasUnseen: follow.hasUnseen) { jumpToLatest(proxy) }
                            .padding(.bottom, 8)
                            .transition(.relayElement)
                    }
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: follow.isFollowing)
            }
        }
    }

    private var hint: some View {
        VStack(spacing: 6) {
            Text("Message \(agent.name)")
                .font(AppTypography.font(.sectionHeading))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            Text("Type below or talk as usual. Replies show here in full, and the terminal is one tab away.")
                .font(AppTypography.font(.supporting))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 390)
        .accessibilityElement(children: .combine)
    }

    private func thread(_ proxy: ScrollViewProxy) -> some View {
        RelayFadingScrollView {
            // Not lazy: a lazy stack estimates the rows it has not laid out,
            // and with the bottom anchor the feed can land short of a long
            // reply. A chat holds at most `AgentChatStore.limit` rows.
            VStack(spacing: AgentChatLayout.rowSpacing) {
                let screen = screen
                let all = model.messages(agent)
                let shown = Self.shown(all, from: firstShown)
                Group {
                    if shown.count < all.count {
                        Button("Show earlier") {
                            firstShown = all.suffix(shown.count + AgentChatLayout.feedPage).first?.id
                        }
                        .buttonStyle(.plain)
                        .font(AppTypography.font(.metadata))
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                        .padding(.vertical, 4)
                    }
                    ForEach(shown) { message in
                        AgentChatRow(message: message, agentName: agent.name, workingDirectory: workingDirectory,
                                     playback: AgentChatRow.Playback(message.id, screen: screen))
                            .equatable()
                            .transition(.relayElement)
                    }
                }
                .agentChatRise(feedRise, reduceMotion: reduceMotion)
                Group {
                    if let card {
                        // The agent waits on the person, so the card replaces "working".
                        AgentPromptCardView(
                            card: card, agentName: agent.name, workingDirectory: workingDirectory,
                            act: { model.answerPrompt($0, for: agent) },
                            setOther: { model.setOtherDraft($0, for: agent) },
                            actOnPanel: { model.actOnPanel($0, for: agent) }
                        )
                        .transition(.relayElement)
                    } else if isWorking {
                        AgentChatWorkingRow(agentName: agent.name, since: model.workingSince[agent],
                                            activity: model.activity(agent),
                                            orbPhase: Double(agent.order) * 2.3, agent: agent) { model.stop(agent) }
                            .transition(.relayElement)
                    }
                    if card == nil, let menu = model.workStyleMenus[agent] {
                        AgentWorkStyleMenuView(menu: menu, agentName: agent.name,
                                               choose: { model.chooseWorkStyle($0, for: agent) },
                                               close: { model.closeWorkStyleMenu(for: agent) })
                            .transition(.relayElement)
                    }
                }
                .agentChatRise(waitingRise, reduceMotion: reduceMotion)
                .agentChatRise(leavingRise, reduceMotion: reduceMotion)
                // RR-634 (Figma 04): spoken messages still waiting, under the working row.
                VStack(spacing: AgentChatLayout.rowSpacing) {
                    ForEach(model.pending[agent] ?? []) { message in
                        AgentChatRow(message: message, agentName: agent.name, workingDirectory: workingDirectory)
                            .equatable()
                            .transition(.relayElement)
                    }
                    // The feed's last points, and what "the newest row" scrolls to.
                    Color.clear
                        .frame(height: 8)
                        .id(Self.bottomID)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    waitingRise.resized(to: height, feed: agent.slug, following: follow.isFollowing)
                }
            }
            .frame(maxWidth: AgentChatLayout.columnMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .onGeometryChange(for: RelayScrollExtent.self) { geometry in
                RelayScrollExtent(offset: -geometry.frame(in: .scrollView).minY,
                                  content: geometry.size.height,
                                  viewport: geometry.bounds(of: .scrollView)?.height ?? 0)
            } action: { extent in
                let feed = riseFeed
                let hasTail = isWorking || card != nil || model.workStyleMenus[agent] != nil
                feedRise.resized(to: extent.content, feed: feed, following: follow.isFollowing)
                leavingRise.resized(to: extent.content, feed: feed, following: follow.isFollowing && !hasTail)
                // A reply that grows, or a panel that shrinks, under a feed
                // that is following keeps it on its newest row.
                if follow.scrolled(to: extent) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
        .defaultScrollAnchor(.bottom)
        .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        .onChange(of: messages.last?.id) { _, _ in arrived(proxy) }
        .onChange(of: messages.last?.text) { _, _ in arrived(proxy) }
        .onChange(of: isWorking) { _, _ in arrived(proxy) }
        .onChange(of: card?.prompt.fingerprint) { _, _ in arrived(proxy) }
        .onChange(of: model.messages(agent).count, initial: true) { _, _ in holdFirstShown() }
        .task(id: messages.last?.id) { await trimFeed() }
        .onChange(of: agent) { _, _ in
            firstShown = nil
            holdFirstShown()
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }

    static func shown(_ all: [AgentChatMessage], from first: AgentChatMessage.ID?) -> ArraySlice<AgentChatMessage> {
        if let first, let index = all.firstIndex(where: { $0.id == first }) { return all[index...] }
        return all.suffix(AgentChatLayout.feedPage)
    }

    /// The rows whose heights can be compared: another agent's feed, or one
    /// that gained or lost rows at its top, starts over.
    private var riseFeed: String {
        "\(agent.slug) \(Self.shown(model.messages(agent), from: firstShown).first?.id.uuidString ?? "")"
    }

    private func holdFirstShown() {
        let first = Self.shown(model.messages(agent), from: firstShown).first?.id
        if first != firstShown { firstShown = first }
    }

    /// Once the newest row has settled, a feed being followed goes back to one
    /// page of rows, which keeps the window's layout quick.
    private func trimFeed() async {
        try? await Task.sleep(for: .seconds(1))
        let all = model.messages(agent)
        guard !Task.isCancelled, follow.isFollowing,
              Self.shown(all, from: firstShown).count > AgentChatLayout.feedPage + AgentChatLayout.feedSlack
        else { return }
        // Not animated: rows fading out would sit over the ones still shown.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { firstShown = all.suffix(AgentChatLayout.feedPage).first?.id }
    }

    /// Something new is at the bottom: follow it, unless the user scrolled up
    /// to read, in which case "jump to latest" says so.
    private func arrived(_ proxy: ScrollViewProxy) {
        guard follow.isFollowing else {
            follow.hasUnseen = true
            return
        }
        // Not animated: the feed is at its end at once, and `AgentChatRise`
        // glides the rows above from where they were.
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) {
        follow.isFollowing = true
        follow.hasUnseen = false
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    // MARK: Composer

    private var draft: String { model.drafts[agent] ?? "" }
    private var files: [AgentChatAttachment] { model.attachments[agent] ?? [] }

    private var canSend: Bool {
        AgentChatComposerLayout.canSend(canMessage: canMessage, draft: draft, attachmentCount: files.count)
    }

    private var placeholder: String {
        guard canMessage else { return unavailableReason ?? "\(agent.name) is not ready" }
        return card.map { AgentPromptText.placeholder($0.prompt, agent: agent.name) } ?? "Message \(agent.name)"
    }

    /// RR-636: with the text box empty, the number keys pick a card's
    /// choice: Allow, the session option and Deny in the card's order, or a
    /// question's option by its number.
    private func pickWithNumberKey(_ characters: String) -> Bool {
        guard draft.isEmpty, let card, !card.isSending, let digit = Int(characters), (1...9).contains(digit) else {
            return false
        }
        switch card.prompt.kind {
        case .permission(let permission):
            let actions: [AgentPromptAction] = permission.session == nil
                ? [.allow, .deny] : [.allow, .allowForSession, .deny]
            guard digit <= actions.count else { return false }
            model.answerPrompt(actions[digit - 1], for: agent)
        case .question(let question):
            if question.isSubmitStep {
                guard question.options.first(where: { $0.number == digit })?.label == "Submit answers" else { return false }
                model.answerPrompt(.choose(digit), for: agent)
            } else if question.options.contains(where: { $0.number == digit }) {
                model.answerPrompt(question.multiSelect ? .toggle(digit) : .choose(digit), for: agent)
            } else {
                return false
            }
        case .picker(let picker):
            guard picker.options.contains(where: { $0.position == digit }) else { return false }
            model.answerPrompt(.choose(digit), for: agent)
        case .panel:
            // RR-641: digits are typed, into the panel's field when it has one.
            return false
        }
        return true
    }

    private var isDictating: Bool { model.dictation.isListening(for: agent) }

    /// RR-633 (Figma B, B2, 05, 06): every control inside the box. The
    /// paperclip on the left, the text (with any files above it), then the mic
    /// and Send, all on the box's bottom line as the text grows upward.
    @ViewBuilder
    private var composer: some View {
        // RR-634 (Figma 03): a stopped agent's box is a bar with Start.
        RelaySwap(screen.notRunning && !isStarting, style: .surface) { notRunning in
            if notRunning { notRunningBar } else { messageBox }
        }
        .frame(maxWidth: AgentChatLayout.columnMaxWidth)
        .frame(maxWidth: .infinity)
    }

    private var notRunningBar: some View {
        HStack(spacing: AgentChatComposerLayout.textSpacing) {
            Text("\(agent.name) isn't running")
                .font(AgentChatComposerLayout.font)
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
            Button(action: startAgent) {
                Text("Start \(agent.name)")
                    .font(AppTypography.font(.label, size: 13))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 12)
                    .frame(height: SecondaryIconButtonStyle.size)
                    .background(RoundedRectangle(cornerRadius: SecondaryIconButtonStyle.cornerRadius, style: .continuous)
                        .fill(Color.white))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .notchHint("Start \(agent.name), resuming its conversation")
            .accessibilityLabel("Start \(agent.name)")
        }
        .padding(AgentChatComposerLayout.padding)
        .background(
            RoundedRectangle(cornerRadius: AgentChatComposerLayout.cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AgentChatComposerLayout.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private var messageBox: some View {
        AgentChatTextBox(
            draft: Binding(get: { draft }, set: { model.editDraft($0, for: agent) }),
            placeholder: placeholder,
            accessibilityLabel: "Message \(agent.name)",
            isEnabled: canMessage,
            canSend: canSend,
            isDictating: isDictating,
            micUnavailableReason: AgentChatComposerLayout.micUnavailableReason(
                canMessage: canMessage, agentName: agent.name,
                dictating: isDictating, availability: model.dictationAvailability
            ),
            dictationModel: model,
            focused: $composerFocused,
            send: send,
            toggleMic: { model.toggleDictation(for: agent, selection: $0) },
            stopDictation: model.stopDictation,
            keyPress: pickWithNumberKey,
            commandKey: commandKey,
            leading: {
                Button {
                    chooseFiles { urls in model.attach(urls, to: agent) }
                } label: {
                    LucideImage(.paperclip, size: SecondaryIconButtonStyle.iconSize)
                }
                .buttonStyle(.secondaryIcon)
                .disabled(!canMessage)
                .notchHint("Attach files")
                .accessibilityLabel("Attach files")
            },
            above: {
                if !files.isEmpty {
                    // The chips wrap onto more rows instead of scrolling sideways.
                    AgentChatFlowLayout(spacing: 8) {
                        ForEach(files) { file in
                            AgentChatAttachmentChip(file: file) { model.removeAttachment(file.id, from: agent) }
                                .transition(.relayElement)
                        }
                    }
                }
            },
            accessory: {
                if let face = screen.face {
                    AgentChatPlaybackButton(face: face, action: { playback(face) })
                        .transition(.relayElement)
                }
            }
        )
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: files.map(\.id))
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: screen.face == nil)
    }

    // MARK: Mode

    /// The agent's to-do list over the box while something on it is left.
    private var modeLine: some View {
        VStack(spacing: 8) {
            if let list = model.todos[agent], list.isOpen {
                AgentChatTodoCard(items: list.items)
                    .transition(.relayElement)
            }
        }
        .frame(maxWidth: AgentChatLayout.columnMaxWidth)
        .padding(.top, model.todos[agent]?.isOpen == true ? 10 : 0)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.todos[agent])
    }

    private var hasModeRow: Bool {
        model.permissionModes[agent] != nil || model.contextUse[agent] != nil
            || model.providerStatus[agent]?.fiveHourUsed != nil
    }

    /// Claude Code's permission mode when it is not the default (a click, or
    /// Shift-Tab in the box, steps it), and how much context the conversation
    /// fills, under the box.
    @ViewBuilder
    private var modeRow: some View {
        if hasModeRow {
            modeButtons
        }
    }

    private var modeButtons: some View {
        HStack(spacing: 8) {
            if let mode = model.permissionModes[agent], provider == .claude {
                AgentChatModePill(mode: mode) { model.cycleMode(agent) }
                    .transition(.relayElement)
            }
            Spacer(minLength: 0)
            if let use = model.contextUse[agent] {
                RelaySwap(use.label, style: .text, alignment: .trailing) {
                    Text($0)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                .notchHint("Context used")
                .accessibilityLabel("Context used: \(use.label)")
            }
            if let used = model.providerStatus[agent]?.fiveHourUsed(at: Date()) {
                if model.contextUse[agent] != nil {
                    Circle()
                        .fill(ProgramBoardStyle.mutedText)
                        .frame(width: 3, height: 3)
                        .accessibilityHidden(true)
                }
                AgentChatFiveHourLimit(used: used, resetsAt: model.providerStatus[agent]?.fiveHourResetsAt)
            }
        }
        .frame(height: 24)
    }

    // MARK: Commands

    private var commandQuery: AgentChatCommandQuery? {
        guard canMessage, !commands.isDismissed(draft) else { return nil }
        return AgentChatCommandQuery(draft: draft, provider: provider)
    }

    private var commandMatches: [AgentChatCommand] {
        guard let commandQuery else { return [] }
        return AgentChatCommandCatalog.matches(commandQuery, in: commands.candidates(for: commandQuery))
    }

    /// The list over the box while a command is being typed.
    @ViewBuilder
    private var commandList: some View {
        let matches = commandMatches
        if !matches.isEmpty {
            AgentChatCommandMenu(commands: matches, selected: min(commands.selected, matches.count - 1)) {
                complete(with: $0)
            }
            .transition(.relayElement)
        }
    }

    /// Up and Down move through the list, Tab and Return complete the
    /// highlighted command, Escape closes the list. Return sends instead
    /// once the whole name is typed. With no list, as in the TUI, Up and
    /// Down in an empty box go back through the typed messages, and Escape
    /// interrupts the agent's turn.
    private func commandKey(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> Bool {
        if let panel = card?.prompt.panel, panelKey(key, modifiers, panel: panel) { return true }
        if card == nil, model.workStyleMenus[agent] != nil, draft.isEmpty, workStyleKey(key) { return true }
        // Shift-Tab steps Claude Code's permission mode, as in the TUI.
        if key == .tab, modifiers.contains(.shift) {
            guard provider == .claude, canMessage else { return false }
            model.cycleMode(agent)
            return true
        }
        let matches = commandMatches
        guard let commandQuery, !matches.isEmpty else { return boxKey(key) }
        let selected = min(commands.selected, matches.count - 1)
        switch key {
        case .upArrow:
            commands.selected = (selected - 1 + matches.count) % matches.count
        case .downArrow:
            commands.selected = (selected + 1) % matches.count
        case .tab:
            complete(with: matches[selected])
        case .return:
            guard matches[selected].name != commandQuery.prefix else { return false }
            complete(with: matches[selected])
        case .escape:
            commands.dismiss(draft)
        default:
            return false
        }
        return true
    }

    /// RR-641: while a panel card shows, the box's arrows, Tab, Return and
    /// Esc go to the panel as the terminal's own keys. Left and Right move
    /// the box's caret while it holds text.
    private func panelKey(_ key: KeyEquivalent, _ modifiers: EventModifiers, panel: AgentPanel) -> Bool {
        let keys: [UInt8]
        switch key {
        case .upArrow: keys = AgentPromptPlan.up
        case .downArrow: keys = AgentPromptPlan.down
        case .leftArrow where draft.isEmpty: keys = AgentPromptPlan.left
        case .rightArrow where draft.isEmpty: keys = AgentPromptPlan.right
        case .tab where !modifiers.contains(.shift): keys = [9]
        case .escape: keys = [27]
        case .return:
            if panel.field != nil, !draft.isEmpty { return model.send(to: agent) }
            model.actOnPanel(.keys(AgentPromptPlan.enter), for: agent)
            return true
        default: return false
        }
        model.pressPanelKeys(keys, for: agent)
        return true
    }

    /// `/work-style`'s menu takes Up, Down, Return and Esc while the box is empty.
    private func workStyleKey(_ key: KeyEquivalent) -> Bool {
        switch key {
        case .upArrow: model.moveWorkStyleHighlight(by: -1, for: agent)
        case .downArrow: model.moveWorkStyleHighlight(by: 1, for: agent)
        case .return:
            guard let menu = model.workStyleMenus[agent] else { return false }
            model.chooseWorkStyle(menu.highlighted, for: agent)
        case .escape: model.closeWorkStyleMenu(for: agent)
        default: return false
        }
        return true
    }

    private func boxKey(_ key: KeyEquivalent) -> Bool {
        switch key {
        case .upArrow, .downArrow:
            var steps = history ?? AgentChatHistory(messages)
            guard steps.owns(draft),
                  let text = key == .upArrow ? steps.older() : steps.newer() else { return false }
            history = steps
            model.drafts[agent] = text
            return true
        case .escape:
            // Esc with the box empty skips a question card, as "Esc to cancel" does in the terminal.
            if let card, card.prompt.question != nil, draft.isEmpty, !isDictating {
                guard !card.isSending else { return true }
                model.answerPrompt(.cancel, for: agent)
                return true
            }
            // Esc while dictating stops the dictation, in the box itself.
            guard isWorking, !isDictating, card == nil else { return false }
            model.stop(agent)
            return true
        default:
            return false
        }
    }

    private func complete(with command: AgentChatCommand) {
        guard let commandQuery else { return }
        model.drafts[agent] = commandQuery.complete(draft, with: command)
        commands.selected = 0
        composerFocused = true
    }

    private func loadCommandsIfNeeded() {
        guard let query = AgentChatCommandQuery(draft: draft, provider: provider) else {
            commands.selected = 0
            return
        }
        if query.trigger == "@" {
            commands.loadFilesIfStale(workingDirectory: workingDirectory)
        } else {
            commands.loadIfStale(provider: provider, workingDirectory: workingDirectory)
        }
    }

    /// RR-634: the playback control's action for its face.
    private func playback(_ face: AgentChatReplayFace) {
        let screen = screen
        switch face {
        case .cancel: cancelRecording()
        case .preparing, .stop: model.stopPlayback(screen.stopTarget ?? agent)
        case .play: model.play(agent, skipping: screen.waiting?.skipping ?? [])
        case .replay: model.replay(agent)
        }
    }

    /// Command-V in the text box attaches copied files or a copied image;
    /// plain text still pastes into the box. Command-Z and Shift-Command-Z
    /// undo and redo in the box.
    private func installPasteMonitor() {
        // Reinstalled when the agent or its availability changes, so the
        // monitor never acts on a previous agent.
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if composerFocused, let editor = event.window?.firstResponder as? NSTextView,
               AgentChatUndo.perform(event, in: editor) {
                return nil
            }
            guard composerFocused, canMessage, AgentChatPaste.isPaste(event),
                  let urls = AgentChatPaste.attachments(from: .general, imageDirectory: AgentChatPaste.standardDirectory)
            else { return event }
            model.attach(urls, to: agent)
            return nil
        }
    }

    private func send() {
        guard canSend, model.send(to: agent) else { return }
        // Sending is the user's own move to the newest row.
        follow.isFollowing = true
        follow.hasUnseen = false
    }
}

/// Glides the rows above a feed's newest one to their new places. The feed
/// itself always sits at its end, so a row that arrives moves the ones above
/// it by its height in one step; this starts them where they were and eases
/// them up. Nothing else about the feed's layout animates, so rows never pass
/// over each other.
struct AgentChatRise: Equatable {
    /// Every height the rows have glided, which the view animates towards.
    private(set) var total: CGFloat = 0
    private var height: CGFloat = 0
    private var feed = ""

    /// Takes the height of what sits at the feed's end. A first layout, or a
    /// feed someone has scrolled up in, lands in place.
    mutating func resized(to new: CGFloat, feed newFeed: String, following: Bool) {
        if following, height > 0, feed == newFeed {
            total += min(max(new - height, -AgentChatLayout.riseLimit), AgentChatLayout.riseLimit)
        }
        height = new
        feed = newFeed
    }
}

/// A geometry effect, whose offset is only ever `total` less the animated
/// value: an `.offset` would be animated a second time.
private struct AgentChatRiseEffect: GeometryEffect {
    var animatableData: CGFloat
    let total: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: total - animatableData))
    }
}

extension View {
    func agentChatRise(_ rise: AgentChatRise, reduceMotion: Bool) -> some View {
        modifier(AgentChatRiseEffect(animatableData: rise.total, total: rise.total))
            .animation(reduceMotion ? nil : RelayMotion.changeCurve.animation(duration: RelayMotion.largeEnterDuration),
                       value: rise.total)
    }
}

/// Whether the feed is following its newest row. A reference the bottom
/// marker writes while scrolling, so a scroll redraws only what reads it.
@Observable
final class AgentChatFollowState {
    var isFollowing = true
    /// Something arrived while the user was scrolled up.
    var hasUnseen = false
    /// Where the feed last was.
    @ObservationIgnored private var extent = RelayScrollExtent()

    /// Takes the feed's new scroll extent, and returns whether to put the feed
    /// back on its newest row. Only scrolling up stops the feed following:
    /// content that grows, or a viewport that changes, never does.
    func scrolled(to new: RelayScrollExtent) -> Bool {
        guard new.viewport > 0 else { return false }
        let old = extent
        extent = new
        if new.content - new.viewport - new.offset <= AgentChatLayout.followDistance {
            if !isFollowing { isFollowing = true }
            if hasUnseen { hasUnseen = false }
            return false
        }
        if new.content != old.content || new.viewport != old.viewport { return isFollowing }
        if new.offset < old.offset - 0.5, isFollowing { isFollowing = false }
        return false
    }
}

// MARK: - Rows

struct AgentChatRow: View, Equatable {
    /// RR-634: what the Mac's voice is doing with this row.
    struct Playback: Equatable {
        var speaking = false
        var preparing = false
        /// The reply Play will play: the playback beam runs round it.
        var waiting = false

        init(speaking: Bool = false, preparing: Bool = false, waiting: Bool = false) {
            (self.speaking, self.preparing, self.waiting) = (speaking, preparing, waiting)
        }

        init(_ id: AgentChatMessage.ID, screen: AgentChatScreenState) {
            self.init(speaking: screen.speakingID == id, preparing: screen.preparingID == id,
                      waiting: screen.waiting?.id == id)
        }
    }

    let message: AgentChatMessage
    let agentName: String
    var workingDirectory: String?
    var playback = Playback()
    @State private var copied = false

    static func == (lhs: AgentChatRow, rhs: AgentChatRow) -> Bool {
        lhs.message == rhs.message && lhs.agentName == rhs.agentName && lhs.workingDirectory == rhs.workingDirectory
            && lhs.playback == rhs.playback
    }

    /// RR-634: a reply's meta line: "speaking" while it plays and "preparing
    /// audio…" until it starts, otherwise its time.
    static func replyMeta(agentName: String, time: String, playback: Playback) -> String {
        if playback.speaking { return "\(agentName) · speaking" }
        if playback.preparing { return "\(agentName) · preparing audio…" }
        return "\(agentName) · \(time)"
    }

    var body: some View {
        switch message.role {
        case .user: user
        case .agent: agent
        case .status:
            if let tools = message.tools {
                AgentChatToolRow(steps: tools, workingDirectory: workingDirectory)
            } else {
                status
            }
        }
    }

    private var user: some View {
        VStack(alignment: .trailing, spacing: 5) {
            // Attached images show as previews, as an agent's do.
            ForEach(message.sentImages ?? [], id: \.id) { AgentChatMediaBubble(media: $0) }
            if !message.text.isEmpty || !otherFiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    if !message.text.isEmpty {
                        AgentChatMarkdown.text(AgentChatMarkdown.codeSpans(message.text))
                            .font(AppTypography.font(.body))
                            .foregroundStyle(ProgramBoardStyle.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .agentChatCodeSpans(message.text)
                    }
                    // The other files sent with it, by name.
                    ForEach(Array(otherFiles.enumerated()), id: \.offset) { _, name in
                        HStack(spacing: 6) {
                            LucideImage(.paperclip, size: 14)
                            Text(name)
                                .font(AppTypography.font(.caption))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(BoardDarkSurfaceBackground(cornerRadius: AgentChatLayout.bubbleCornerRadius,
                                                       fill: BoardDarkSurfaceStyle.cardActiveFill))
                .frame(maxWidth: AgentChatLayout.userBubbleMaxWidth, alignment: .trailing)
                .modifier(AgentChatCopyable(text: message.text, copied: $copied))
                // RR-634 (Figma 04): a spoken message its agent has not taken yet.
                .opacity(message.pending == true ? 0.6 : 1)
            }
            AgentChatLinkCards(text: message.text)
            meta(message.userMeta(time: Self.time(message.date)))
                .opacity(message.pending == true ? 0.6 : 1)
        }
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You: \(message.text)")
    }

    /// The files sent with a message of the user's that are not previewed.
    private var otherFiles: [String] {
        let previewed = Set((message.sentImages ?? []).map(\.filename))
        return (message.files ?? []).filter { !previewed.contains($0) }
    }

    @ViewBuilder
    private var agent: some View {
        if let media = message.media { mediaRow(media) } else { reply }
    }

    /// RR-635: an image, GIF, video or snippet the agent sent. The caption
    /// leads the meta line, as in the design, unless it is too long for one.
    private func mediaRow(_ media: AgentChatMedia) -> some View {
        let caption = Self.captionInMeta(media)
        return VStack(alignment: .leading, spacing: 5) {
            if media.kind == .snippet {
                AgentChatSnippetBubble(title: media.caption, language: media.language, text: message.text)
                AgentChatLinkCards(text: message.text)
            } else {
                AgentChatMediaBubble(media: media)
                if let long = media.caption, caption == nil {
                    Text(long)
                        .font(AppTypography.font(.body))
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: AgentChatMediaBubble.width, alignment: .leading)
                }
            }
            meta([caption, "\(agentName) · \(Self.time(message.date))"].compactMap { $0 }.joined(separator: " · "))
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A media caption short enough for the meta line, else nil.
    static func captionInMeta(_ media: AgentChatMedia) -> String? {
        guard media.kind != .snippet, let caption = media.caption, caption.count <= 80,
              !caption.contains(where: \.isNewline) else { return nil }
        return caption
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 6) {
                // RR-638: the messenger's acknowledgement, above the reply it led to.
                if let acknowledgement = message.acknowledgement {
                    Text(acknowledgement)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let report = message.report {
                    AgentChatCommandReportView(report: report, workingDirectory: workingDirectory)
                        .equatable()
                } else {
                    AgentChatMarkdownView(text: message.text, workingDirectory: workingDirectory)
                        .equatable()
                }
            }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(BoardDarkSurfaceBackground(cornerRadius: AgentChatLayout.bubbleCornerRadius,
                                                       fill: AgentChatLayout.replyFill))
                // RR-634 (Figma 07): the purple beam runs round the reply Play
                // will play, on the bubble only, never on the buttons.
                .agentChatPlaybackBeam(active: playback.waiting, cornerRadius: AgentChatLayout.bubbleCornerRadius)
                .modifier(AgentChatCopyable(text: message.text, copied: $copied))
                // The width limit goes outside the background, as on the
                // user's bubble, so a short reply's bubble fits its text
                // (user, 2026-12-15: it filled the column).
                .frame(maxWidth: AgentChatLayout.replyMaxWidth, alignment: .leading)
            AgentChatLinkCards(text: message.text)
            meta(Self.replyMeta(agentName: agentName, time: Self.time(message.date), playback: playback))
        }
        .padding(.trailing, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            LucideImage(Self.icon(message.status), size: 14)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(message.text)
                .font(AppTypography.font(.caption))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .foregroundStyle(ProgramBoardStyle.mutedText)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// "Copied" takes the meta line's place for a moment after a copy.
    private func meta(_ text: String) -> some View {
        RelaySwap(copied ? "Copied" : text, style: .text, alignment: message.role == .user ? .trailing : .leading) {
            Text($0)
                .font(AppTypography.font(.caption))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
    }

    static func icon(_ kind: AgentChatMessage.StatusKind?) -> LucideIcon {
        switch kind {
        case .ticket: return .ticket
        case .worker: return .gitBranch
        case .notice: return .info
        case .allowed: return .circleCheck
        case .denied: return .circleX
        case .answered: return .messageCircle
        case .compaction: return .layers
        case .progress, nil: return .sparkles
        }
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }
}

/// Right-click, or a long press as on the iPhone, copies the whole message:
/// the reply's Markdown source, not only the text selected in it.
private struct AgentChatCopyable: ViewModifier {
    let text: String
    @Binding var copied: Bool

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Copy Message") { copy() }
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.6).onEnded { _ in copy() })
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
    }
}

/// The compact working indicator under the newest row: the agent's orb in
/// miniature, "Puck is reading files · 1m 12s" (Figma B), and Stop, which
/// interrupts the turn. RR-639: the Notetaker's chats show it with their own
/// text ("Reading your notes…") and no Stop.
struct AgentChatWorkingRow: View {
    let agentName: String
    /// RR-634: when the turn started.
    var since: Date?
    /// What the agent is doing: "thinking", "reading files", "running a command".
    var activity: String = "working"
    /// Where this agent's orb starts in its cycle, as on its card.
    var orbPhase: Double = 0
    /// Thinking, or starting while the session does.
    var orbActivity: ParticleFieldRenderer.OrbActivity = .thinking
    /// RR-648: the agent whose tools and moments the orb plays.
    var agent: SessionAgent? = nil
    /// RR-639: what the row says instead of "… is working".
    var text: String? = nil
    var stop: (() -> Void)? = {}
    @State private var stopHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let orbSize = CGSize(width: 28, height: 24)

    var body: some View {
        HStack(spacing: 8) {
            AgentChatWorkingOrb(phase: orbPhase, reduceMotion: reduceMotion, activity: orbActivity, agent: agent)
                .frame(width: Self.orbSize.width, height: Self.orbSize.height)
                .accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                Text(label(at: timeline.date))
                    .font(AppTypography.font(.caption))
                    .monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text ?? "\(agentName) is \(activity)")
            if let stop {
                Button(action: stop) {
                    Text("Stop")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(stopHovered ? ProgramBoardStyle.primaryText : ProgramBoardStyle.secondaryText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.graphicalPress)
                .onHover { stopHovered = $0 }
                .animation(RelayMotion.hover, value: stopHovered)
                .notchHint("Stop \(agentName)'s turn")
                .accessibilityLabel("Stop \(agentName)")
            }
        }
        .foregroundStyle(ProgramBoardStyle.mutedText)
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func label(at date: Date) -> String {
        if let text { return text }
        guard let since else { return "\(agentName) is \(activity)" }
        return "\(agentName) is \(activity) · \(AgentChatModel.elapsed(date.timeIntervalSince(since)))"
    }
}

/// The agent's card orb in miniature, thinking, for the working row. RR-648:
/// it plays the agent's tools and moments as its card does.
struct AgentChatWorkingOrb: NSViewRepresentable {
    let phase: Double
    let reduceMotion: Bool
    var activity: ParticleFieldRenderer.OrbActivity = .thinking
    var agent: SessionAgent? = nil

    func makeNSView(context: Context) -> SettingsAgentParticleHostView {
        SettingsAgentParticleHostView(phase: phase, fit: .preview, agent: agent)
    }

    func updateNSView(_ nsView: SettingsAgentParticleHostView, context: Context) {
        nsView.update(theme: .idle, activity: activity, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ nsView: SettingsAgentParticleHostView, coordinator: ()) {
        nsView.stop()
    }
}

/// RR-634: the playback control in the text box ("Button / Secondary icon":
/// Play, Stop, Replay, Cancel, Preparing), left of the mic. Its face swaps in
/// place, the old icon gone before the new one arrives.
struct AgentChatPlaybackButton: View {
    let face: AgentChatReplayFace
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RelaySwap(face) { face in
                if let icon = face.icon {
                    LucideImage(icon, size: SecondaryIconButtonStyle.iconSize)
                } else {
                    AgentChatPreparingSpinner()
                }
            }
        }
        .buttonStyle(.secondaryIcon)
        .notchHint(face.label)
        .accessibilityLabel(face.label)
    }
}

/// The Preparing face: a three-quarter ring turning, as Lucide's loader; still
/// under Reduce Motion.
private struct AgentChatPreparingSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let turn = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: SecondaryIconButtonStyle.iconSize - 4, height: SecondaryIconButtonStyle.iconSize - 4)
    }
}

/// The commands and skills matching what is typed after `/` or `$`, over
/// the text box, as the TUI lists them (user, 2026-12-15). The highlighted
/// row is the one Tab and Return complete; a click completes any row.
struct AgentChatCommandMenu: View {
    let commands: [AgentChatCommand]
    let selected: Int
    let choose: (AgentChatCommand) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AgentPromptCardStyle.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                AgentChatCommandRow(command: command, isSelected: index == selected) { choose(command) }
            }
        }
        .padding(8)
        // The question card's glass (user, 2026-12-19), over the floating
        // blur because the list sits on top of the conversation.
        .background(
            shape.fill(AgentPromptCardStyle.fill)
                .background(
                    LiquidGlassBackdrop(blurRadius: ShellGlassEffectView.floatingBlurRadius)
                        .overlay(BoardDarkSurfaceStyle.floatingBaseFill)
                        .clipShape(shape)
                )
                .overlay(shape.strokeBorder(AgentPromptCardStyle.stroke, lineWidth: 1))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Commands")
    }
}

private struct AgentChatCommandRow: View {
    let command: AgentChatCommand
    let isSelected: Bool
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                Text(command.invocation)
                    .font(AppTypography.font(.label, size: 13))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(command.detail)
                    .font(AppTypography.font(.supporting))
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(height: 18)
            // A plain row that fills when chosen or under the pointer, as the
            // app's menus do, not an outline (user, 2026-12-20).
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.graphicalPress)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .animation(RelayMotion.hover, value: isSelected)
        .accessibilityLabel(command.invocation)
        .accessibilityValue(command.detail)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var fill: Color {
        if isSelected { return BoardDarkSurfaceStyle.cardActiveFill }
        return isHovered ? BoardDarkSurfaceStyle.tabActionHoverFill : Color.clear
    }
}

/// Claude Code's permission mode, under the box: a click steps it. It
/// lightens under the pointer, so it reads as a control.
private struct AgentChatModePill: View {
    let mode: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            RelaySwap(mode, style: .text, alignment: .leading) { mode in
                Text(mode)
                    .font(AppTypography.font(.label, size: 12))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(isHovered ? Self.hoverFill : BoardDarkSurfaceStyle.cardActiveFill))
            .contentShape(Capsule())
        }
        .buttonStyle(.graphicalPress)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint("Change mode")
        .accessibilityLabel("\(mode). Change mode")
    }

    /// One neutral step above the pill's resting fill.
    static let hoverFill = GraphicalTheme.neutral5.opacity(BoardDarkSurfaceStyle.actionOpacity)
}

/// "5hr" and a small dot-matrix ring that fills, clockwise from the top,
/// with the share of the 5-hour usage limit used; the whole ring turns from
/// white to yellow, orange, red and dark red as the share grows.
struct AgentChatFiveHourLimit: View {
    let used: Double
    let resetsAt: Date?

    var body: some View {
        HStack(spacing: 5) {
            Text("5hr")
                .font(AppTypography.font(.caption))
                .foregroundStyle(ProgramBoardStyle.mutedText)
            AgentChatLimitRing(used: used)
        }
        .notchHint(hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hint)
    }

    private var hint: String {
        let percent = "\(Int(used.rounded()))% of the 5-hour limit used"
        guard let resetsAt else { return percent }
        return percent + ", resets at " + resetsAt.formatted(.dateTime.hour().minute())
    }
}

struct AgentChatLimitRing: View {
    let used: Double

    static let dots = 12
    /// The notch glyph's and the working orb's dot: 3 pt.
    static let dotRadius = DotMatrixStyle.dotRadius
    /// Wide enough that neighbouring dots sit one glyph pitch (5 pt) apart,
    /// as the glyph's do, instead of crowding into a smaller circle.
    static let radius: CGFloat = DotMatrixStyle.pitch / (2 * sin(CGFloat.pi / CGFloat(dots)))
    static let size = ((radius + dotRadius) * 2).rounded(.up)

    /// Dots lit for a share used: any use lights the first.
    static func lit(_ used: Double) -> Int {
        guard used > 0 else { return 0 }
        return min(dots, max(1, Int((used / 100 * Double(dots)).rounded())))
    }

    /// The ring's colours as use grows: white, yellow, orange, red and dark
    /// red. Orange, red and dark red are the listening beam's warm steps; the
    /// palette has no yellow.
    static let stops: [SIMD3<Double>] = {
        let warm = DotMatrixStyle.Palette.warm.steps
        return [warm[7], SIMD3(1, 0xC6 / 255.0, 0x33 / 255.0), warm[4], warm[3], warm[2]]
    }()

    /// The share used where each colour after white takes over.
    static let thresholds: [Double] = [25, 50, 75, 90]

    /// Every lit dot shares one colour, picked by the share used (user,
    /// 2026-12-16): the whole ring turns yellow at 25%, and so on.
    static func stage(_ used: Double) -> Int {
        thresholds.filter { used >= $0 }.count
    }

    static func color(_ used: Double) -> Color {
        let c = stops[stage(used)]
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1)
    }

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let lit = Self.lit(used)
        let litColor = Self.color(used)
        let scale = max(1, displayScale)
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = Self.dotRadius
            for index in 0..<Self.dots {
                // Typed steps: Xcode 16's compiler times out on the one-line form.
                let turn: CGFloat = CGFloat(index) / CGFloat(Self.dots)
                let angle: CGFloat = turn * 2 * CGFloat.pi - CGFloat.pi / 2
                let x: CGFloat = center.x + Self.radius * cos(angle)
                let y: CGFloat = center.y + Self.radius * sin(angle)
                // On whole screen pixels, like the glyph's dots, so each one
                // draws as a crisp full-size dot instead of a blurred smaller one.
                let left: CGFloat = ((x - r) * scale).rounded() / scale
                let top: CGFloat = ((y - r) * scale).rounded() / scale
                let dot = Path(ellipseIn: CGRect(x: left, y: top, width: r * 2, height: r * 2))
                context.fill(dot, with: .color(index < lit ? litColor : Self.unlit))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .animation(nil, value: lit)
    }

    static let unlit = Color(.sRGB, red: 42 / 255, green: 42 / 255, blue: 42 / 255, opacity: 1)
}

private struct AgentChatJumpButton: View {
    let hasUnseen: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                LucideImage(.arrowDown, size: 14)
                RelaySwap(hasUnseen ? "New messages" : "Jump to latest", style: .text) {
                    Text($0).font(AppTypography.font(.caption))
                }
            }
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(BoardDarkSurfaceBackground(
                cornerRadius: 15,
                fill: isHovered ? BoardDarkSurfaceStyle.cardActiveFill : BoardDarkSurfaceStyle.cardFill,
                floating: true
            ))
            .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .accessibilityLabel(hasUnseen ? "New messages, jump to latest" : "Jump to latest")
    }
}

/// A file waiting in the text box (Figma 06): an image or file icon, its
/// name and a remove button, on #212529 at 65%.
private struct AgentChatAttachmentChip: View {
    let file: AgentChatAttachment
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            LucideImage(AgentChatComposerLayout.isImage(file.url) ? .image : .file, size: 14)
            Text(file.name)
                .font(AppTypography.font(.label, size: 13))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 220)
            Button(action: remove) {
                LucideImage(.x, size: 12)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .notchHint("Remove \(file.name)")
            .accessibilityLabel("Remove \(file.name)")
        }
        .foregroundStyle(ProgramBoardStyle.secondaryText)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(GraphicalTheme.neutral4.opacity(0.65)))
    }
}

/// Rows of chips that wrap at the container's width.
private struct AgentChatFlowLayout: Layout {
    var spacing: CGFloat = 6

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

// MARK: - Banner

/// "Puck needs you in the terminal": shown while only the terminal can
/// answer. It never switches the panel itself; the button does. RR-636:
/// frame 10d, one row on the text box.
struct AgentTerminalNeedBanner: View {
    let reason: AgentTerminalNeed.Reason
    let agentName: String
    let switchToTerminal: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            LucideImage(.squareTerminal, size: 18)
                .foregroundStyle(ProgramBoardStyle.primaryText)
            Text(AgentTerminalNeed.title(reason, agent: agentName))
                .font(AppTypography.font(.body, size: 14))
                .foregroundStyle(Color.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHint(AgentTerminalNeed.detail(reason))
            AgentPromptButton(title: "Open terminal", help: "Show \(agentName)'s terminal", action: switchToTerminal)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: GraphicalTheme.radiusS, style: .continuous)
                .fill(AgentPromptCardStyle.buttonFill)
                .overlay(RoundedRectangle(cornerRadius: GraphicalTheme.radiusS, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        )
        .frame(maxWidth: AgentChatLayout.columnMaxWidth)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Markdown

/// An agent reply laid out from its Markdown blocks.
struct AgentChatMarkdownView: View, Equatable {
    let text: String
    var workingDirectory: String?

    var body: some View {
        let context = AgentChatMarkdown.LinkContext(baseDirectory: workingDirectory)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(AgentChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(block, context: context)
            }
        }
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .tint(ProgramBoardStyle.primaryText)
        .agentChatCodeSpans(text)
    }

    @ViewBuilder
    private func view(_ block: AgentChatMarkdown.Block, context: AgentChatMarkdown.LinkContext) -> some View {
        switch block {
        case .heading(let level, let text):
            let size: CGFloat = level <= 1 ? GraphicalTheme.textM : (level == 2 ? 18 : GraphicalTheme.textS)
            AgentChatMarkdown.text(AgentChatMarkdown.inline(text, context: context, style: .init(size: size)))
                .font(AppTypography.font(.sectionHeading, size: size))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.top, level <= 2 ? 4 : 0)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            body(text, context: context)
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(AppTypography.font(.body))
                            .foregroundStyle(ProgramBoardStyle.secondaryText)
                            .monospacedDigit()
                        body(item.text, context: context)
                    }
                    .padding(.leading, CGFloat(item.level) * 18)
                }
            }
        case .code(_, let text):
            AgentChatCodeBlock(text: text)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(BoardDarkSurfaceStyle.fieldStroke)
                    .frame(width: 3)
                body(text, context: context)
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .table(let header, let rows):
            AgentChatTable(header: header, rows: rows, context: context)
        case .rule:
            Rectangle()
                .fill(BoardDarkSurfaceStyle.fieldStroke)
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    private func body(_ text: String, context: AgentChatMarkdown.LinkContext) -> some View {
        AgentChatMarkdown.text(AgentChatMarkdown.inline(text, context: context))
            .font(AppTypography.font(.body))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            // No full-width frame: a short reply's bubble fits its text
            // (user, 2026-12-15: it stretched far past it).
    }
}

/// A fenced block: monospaced, wrapped at the bubble's width so the chat
/// never scrolls sideways, with its own copy button.
struct AgentChatCodeBlock: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Text(text)
            .font(AppTypography.monospacedFont(size: 13))
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .padding(.trailing, 36)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS).fill(GraphicalTheme.neutral1))
            .overlay(alignment: .topTrailing) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    RelaySwap(copied) { copied in
                        LucideImage(copied ? .check : .copy, size: 14)
                    }
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.graphicalPress)
                .foregroundStyle(ProgramBoardStyle.secondaryText)
                .padding(4)
                .notchHint(copied ? "Copied" : "Copy code")
                .accessibilityLabel("Copy code")
            }
    }
}

/// A Markdown table as a grid whose cells wrap, so it fits any bubble width.
struct AgentChatTable: View {
    let header: [String]
    let rows: [[String]]
    let context: AgentChatMarkdown.LinkContext

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    self.cell(cell, style: .init(size: 14))
                        .font(AppTypography.font(.sectionHeading, size: 14))
                }
            }
            Rectangle()
                .fill(BoardDarkSurfaceStyle.fieldStroke)
                .frame(height: 1)
                .gridCellUnsizedAxes(.horizontal)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        self.cell(cell, style: .init(size: 14))
                            .font(AppTypography.font(.body, size: 14))
                    }
                }
            }
        }
    }

    private func cell(_ text: String, style: AgentChatMarkdown.InlineStyle) -> some View {
        AgentChatMarkdown.text(AgentChatMarkdown.inline(text, context: context, style: style))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
