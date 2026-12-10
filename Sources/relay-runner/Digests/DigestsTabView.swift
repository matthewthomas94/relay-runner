import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// RR-627: the Digests tab. It mirrors the Notes tab: the list in a left
/// panel as wide as the Workspace's Projects panel, and the open digest in
/// its own panel beside it, with New digest at its top right.
struct DigestsLibraryView: View {
    @Bindable var model: DigestsViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.loaded {
                content
                    .transition(.relayAfterDots(.surface))
            } else {
                SkeletonLoader(layout: .digests, label: "Loading digests")
                    .transition(.dotDisintegrateReplacing)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.loaded)
        .task {
            // Quick while a digest is being made, so its progress moves.
            while !Task.isCancelled {
                await model.refresh()
                do { try await Task.sleep(for: model.refreshInterval) }
                catch { break }
            }
        }
    }

    private var content: some View {
        GeometryReader { geometry in
            HStack(alignment: .top, spacing: BoardSurfaceLayout.columnSpacing) {
                DigestsListPanel(model: model)
                    .frame(width: BoardSurfaceLayout.boardColumnWidth(rowWidth: geometry.size.width))
                    .frame(maxHeight: .infinity)
                    .background(BoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius, panelGlass: true))
                    .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius))
                DigestsDetailPanel(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius, panelGlass: true))
                    .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius))
            }
        }
    }
}

// MARK: - List

private struct DigestsListPanel: View {
    @Bindable var model: DigestsViewModel
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Digests")
                    .font(AppTypography.font(.sectionHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                Spacer()
            }
            .padding(.horizontal, 22)
            .frame(height: 60)
            if let message = model.loadErrorMessage {
                ProgramDetailNotice(message: message)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .transition(.relayElement)
            }
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Search titles and summaries", text: $model.query, prompt: Text(""))
                        .appPlaceholder("Search titles and summaries", when: model.query.isEmpty)
                        .textFieldStyle(.plain)
                        .font(AppTypography.font(.field))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, GraphicalTheme.spaceS)
                        .frame(height: ProgramTicketPanelStyle.compactFieldHeight)
                        .background(ProgramTicketFieldBackground(isFocused: searchFocused))
                        .focused($searchFocused)
                        .onSubmit { searchFocused = false }
                        .accessibilityLabel("Search digests")
                    ProgramIconButton(icon: .search, help: "Search digests") {
                        searchFocused = true
                    }
                }
                RelayFadingScrollView {
                    LazyVStack(spacing: 8) {
                        if model.visibleItems.isEmpty {
                            RelaySwap(model.query.isEmpty, style: .text, alignment: .leading) { isEmpty in
                                Text(isEmpty ? "Your digests will appear here." : "No matching digests.")
                                    .font(AppTypography.font(.supporting))
                                    .foregroundStyle(ProgramBoardStyle.mutedText)
                            }
                            .padding(.top, 28)
                            .transition(.relayReplacing(.text))
                        }
                        ForEach(model.visibleItems) { digest in
                            DigestListCard(
                                digest: digest,
                                isSelected: model.selectedID == digest.id,
                                retryDisabled: model.actionInFlight,
                                onSelect: { model.open(digest.id) },
                                onRetry: { Task { await model.retry(digest.id) } }
                            )
                            .transition(.relayReplacing(.element))
                        }
                    }
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.items)
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.query)
                }
            }
            .padding(18)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.loadErrorMessage)
    }
}

/// What a digest's list card shows on its first line: the source, the
/// date and, once recorded, the length.
enum DigestCardPresentation {
    static func metadata(for digest: DigestCard) -> String {
        var parts = [digest.sourceLabel]
        if let date = ProgramBoardDate.label(iso8601: digest.createdAt) { parts.append(date) }
        if let duration = digest.duration, digest.status == .ready {
            parts.append(DigestTimeFormat.clock(duration))
        }
        return parts.joined(separator: " · ")
    }
}

private struct DigestListCard: View {
    let digest: DigestCard
    let isSelected: Bool
    let retryDisabled: Bool
    let onSelect: () -> Void
    let onRetry: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var presentation: ProgramBoardInteractionPresentation {
        ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isSelected: isSelected,
            isHovered: isHovered,
            isFocused: isFocused,
            reduceMotion: reduceMotion
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(DigestCardPresentation.metadata(for: digest))
                        .font(AppTypography.font(.metadata))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .lineLimit(1)
                    RelaySwap(digest.displayTitle, style: .text, alignment: .leading) { title in
                        Text(title)
                            .font(AppTypography.font(.button))
                            .foregroundStyle(ProgramBoardStyle.primaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    if digest.status.isInProgress, let status = digest.statusLabel {
                        RelaySwap(status, style: .text, alignment: .leading) { status in
                            Text(status)
                                .font(AppTypography.font(.supporting))
                                .foregroundStyle(ProgramBoardStyle.secondaryText)
                                .lineLimit(1)
                        }
                        .transition(.relayElement)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .focusable()
            .focusEffectDisabled(true)
            .focused($isFocused)
            .programButtonCursor(enabled: true)
            .notchHint("Open digest")
            .accessibilityLabel(accessibilityLabel)

            if digest.status == .failed {
                HStack(alignment: .center, spacing: 8) {
                    Text("Failed")
                        .font(AppTypography.font(.status))
                        .foregroundStyle(ProgramBoardStyle.red)
                    Spacer(minLength: 0)
                    ProgramDetailActionButton(
                        icon: .refreshCw,
                        title: "Retry",
                        disabled: retryDisabled,
                        help: "Retry digest",
                        action: onRetry
                    )
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .transition(.relayElement)
            }
        }
        .background(
            ProgramBoardInteractiveBackground(
                shape: .rounded(BoardDarkSurfaceStyle.nestedCardCornerRadius),
                presentation: presentation,
                disabled: false,
                usesCardStyle: true
            )
        )
        .animation(presentation.animation, value: presentation)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: digest.status)
        .onHover { isHovered = $0 }
    }

    private var accessibilityLabel: String {
        var parts = [digest.displayTitle, DigestCardPresentation.metadata(for: digest)]
        if let status = digest.statusLabel { parts.append(status) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Detail

private struct DigestsDetailPanel: View {
    @Bindable var model: DigestsViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                // Making a digest is the page's primary action, as Start
                // Notetaker is on Notes.
                SettingsActionButton(
                    title: "New digest",
                    icon: .plus,
                    prominence: model.composer == nil ? .primary : .secondary,
                    isEnabled: model.composer == nil,
                    accessibilityLabel: "New digest",
                    helpText: "Make a digest",
                    action: { model.beginComposer() }
                )
            }
            .padding(.horizontal, 22)
            .frame(height: 60)
            ZStack {
                if model.composer != nil {
                    DigestComposerView(model: model)
                        .transition(.relayReplacing(.surface))
                } else if let detail = model.detail {
                    DigestDetailView(model: model, digest: detail)
                        .id(detail.id)
                        .transition(ProgramWorkspaceModalMotion.transition(replacing: true))
                } else {
                    DigestsEmptyHint()
                        .padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.relayReplacing(.surface))
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: contentKey)
        }
    }

    private var contentKey: String {
        model.composer != nil ? "composer" : model.detail?.id ?? "empty"
    }
}

private struct DigestsEmptyHint: View {
    var body: some View {
        VStack(spacing: 6) {
            Text("Select a digest to play it")
                .font(AppTypography.font(.sectionHeading))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            Text("Or choose New digest to turn a link, text or a document into a short podcast with Isabella and Puck.")
                .font(AppTypography.font(.supporting))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 390)
        .accessibilityElement(children: .combine)
    }
}

private struct DigestDetailView: View {
    @Bindable var model: DigestsViewModel
    let digest: DigestCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var player: DigestPlayer { model.player }

    private var playerIsLoaded: Bool {
        digest.status == .ready && player.digestID == digest.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            actions
            if let status = digest.statusLabel, digest.status.isInProgress {
                RelaySwap(status, style: .text, alignment: .leading) { status in
                    Text(status)
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                .transition(.relayElement)
            }
            if let message = digest.failureMessage {
                ProgramDetailNotice(message: message)
                    .transition(.relayElement)
            }
            if let message = model.detailErrorMessage {
                ProgramDetailNotice(message: message)
                    .transition(.relayElement)
            }
            if playerIsLoaded, let message = player.errorMessage {
                ProgramDetailNotice(message: message)
                    .transition(.relayElement)
            }
            if playerIsLoaded, player.errorMessage == nil {
                DigestPlayerControls(player: player)
                    .transition(.relayElement)
            } else if digest.audioURL != nil, player.digestID != digest.id {
                // Another digest is playing; this one waits to be chosen.
                ProgramWorkspaceActionButton(
                    title: "Play this digest",
                    icon: .play,
                    prominence: .primary,
                    accessibilityLabel: "Play this digest",
                    help: "Play this digest",
                    action: { model.playOpenDigest() }
                )
                .transition(.relayReplacing(.element))
            }
            ZStack {
                if model.detailLoading, digest.script == nil {
                    SkeletonLoader(layout: .chat, label: "Opening digest")
                        .transition(.dotDisintegrateReplacing)
                } else {
                    transcriptArea(for: digest)
                        .transition(.relayAfterDots(.surface))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: motionState)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                RelaySwap(digest.displayTitle, style: .text, alignment: .leading) { title in
                    Text(title)
                        .font(AppTypography.font(.screenTitle))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                }
                HStack(spacing: 6) {
                    if let link = digest.sourceLink {
                        Button {
                            NSWorkspace.shared.open(link)
                        } label: {
                            HStack(spacing: 4) {
                                Text(digest.sourceLabel)
                                LucideImage(.externalLink, size: 11)
                            }
                            .font(AppTypography.font(.metadata))
                            .foregroundStyle(ProgramBoardStyle.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .programButtonCursor(enabled: true)
                        .notchHint("Open source")
                        .accessibilityLabel("Open source, \(digest.sourceLabel)")
                    } else {
                        Text(digest.sourceLabel)
                            .font(AppTypography.font(.metadata))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                    }
                    if let date = ProgramBoardDate.label(iso8601: digest.createdAt) {
                        Text("·")
                        Text(date)
                    }
                    if let duration = digest.duration, digest.status == .ready {
                        Text("·")
                        Text(DigestTimeFormat.clock(duration))
                    }
                }
                .font(AppTypography.font(.metadata))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .lineLimit(1)
                if !digest.summary.isEmpty {
                    RelaySwap(digest.summary, style: .text, alignment: .leading) { summary in
                        Text(summary)
                            .font(AppTypography.font(.label))
                            .foregroundStyle(ProgramBoardStyle.secondaryText)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .transition(.relayElement)
                }
                if digest.sourceTruncated {
                    Text("The source was cut to its first 100,000 characters.")
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
            }
            Spacer(minLength: 0)
            ProgramIconButton(icon: .x, help: "Close digest") { model.close() }
        }
    }

    private var actions: some View {
        HStack(alignment: .center, spacing: 8) {
            ConfirmDeleteButton(
                disabled: model.actionInFlight,
                help: "Delete digest",
                action: { Task { await model.delete(digest.id) } }
            )
            if digest.status == .failed {
                ProgramDetailActionButton(
                    icon: .refreshCw,
                    title: "Retry",
                    disabled: model.actionInFlight,
                    help: "Retry digest"
                ) {
                    Task { await model.retry(digest.id) }
                }
                .transition(.relayElement)
            }
            if model.detailErrorMessage != nil {
                ProgramDetailActionButton(
                    icon: .refreshCw,
                    title: "Reload",
                    disabled: false,
                    help: "Reload digest"
                ) {
                    Task { await model.loadDetail(digest.id) }
                }
                .transition(.relayElement)
            }
        }
    }

    /// The transcript beside the chapters and the space for the digest's chat.
    @ViewBuilder
    private func transcriptArea(for digest: DigestCard) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Transcript")
                    .font(AppTypography.font(.cardHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                if let script = digest.script {
                    DigestTranscriptView(
                        script: script,
                        player: player,
                        isPlayable: playerIsLoaded
                    )
                } else {
                    Text(digest.status == .failed
                        ? "No transcript was written."
                        : "The transcript appears once the script is written.")
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 16) {
                if let script = digest.script, !script.chapters.isEmpty {
                    DigestChapterList(
                        chapters: script.chapters,
                        timings: digest.timings,
                        player: player,
                        isPlayable: playerIsLoaded
                    )
                }
                // RR-628: "Ask about this digest" (a NoteChatPanel over a
                // digest chat scope) takes this space, as Notes' chat does.
                DigestChatPlaceholder()
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var motionState: [AnyHashable] {
        [
            digest.status,
            digest.summary.isEmpty,
            digest.failureMessage,
            model.detailErrorMessage,
            playerIsLoaded,
            player.errorMessage,
            model.detailLoading,
            digest.script == nil,
        ]
    }
}

/// RR-627 leaves this space for RR-628's chat about the open digest.
private struct DigestChatPlaceholder: View {
    var body: some View {
        VStack(spacing: 6) {
            Text("Ask about this digest")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            Text("Coming soon: questions answered from the source and the script.")
                .font(AppTypography.font(.supporting))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius)
                .strokeBorder(ProgramBoardStyle.mutedText.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Player

private struct DigestPlayerControls: View {
    let player: DigestPlayer

    private var scrubTime: Binding<Double> {
        Binding(
            get: { player.currentTime },
            set: { time in player.seek(to: time) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgramIconButton(icon: .rotateCcw, help: "Back 15 seconds") {
                    player.skip(by: -DigestPlayer.skipInterval)
                }
                ProgramWorkspaceActionButton(
                    title: player.isPlaying ? "Pause" : "Play",
                    icon: player.isPlaying ? .pause : .play,
                    prominence: .primary,
                    accessibilityLabel: player.isPlaying ? "Pause" : "Play",
                    help: player.isPlaying ? "Pause" : "Play",
                    action: { player.togglePlayback() }
                )
                .frame(minWidth: 92)
                ProgramIconButton(icon: .rotateCw, help: "Forward 15 seconds") {
                    player.skip(by: DigestPlayer.skipInterval)
                }
                Spacer(minLength: 12)
                SettingsSegmentedPicker(
                    "Speed",
                    selection: Binding(get: { player.speed }, set: { player.setSpeed($0) }),
                    options: DigestPlaybackSpeed.allCases.map { (label: $0.label, value: $0) }
                )
                .frame(width: 240)
                .programButtonCursor()
                .notchHint("Playback speed")
            }
            HStack(spacing: 10) {
                Text(DigestTimeFormat.clock(player.currentTime))
                    .frame(minWidth: 40, alignment: .leading)
                SettingsSlider(
                    value: scrubTime,
                    in: 0...max(player.duration, 0.1),
                    step: 0.1,
                    label: { time in chapterTitle(at: time) }
                )
                .overlay { chapterMarkers.allowsHitTesting(false) }
                .accessibilityLabel("Position")
                Text("-" + DigestTimeFormat.clock(player.remaining))
                    .frame(minWidth: 44, alignment: .trailing)
            }
            .font(AppTypography.font(.caption))
            .monospacedDigit()
            .foregroundStyle(ProgramBoardStyle.mutedText)
        }
    }

    private func chapterTitle(at time: Double) -> String {
        guard let timings = player.timings, let index = timings.chapterIndex(at: time) else { return "" }
        return timings.chapters[index].title
    }

    /// A tick where each chapter after the first begins.
    private var chapterMarkers: some View {
        GeometryReader { proxy in
            let inset = SettingsSlider.thumbInset
            let track = max(1, proxy.size.width - inset * 2)
            ForEach(Array((player.timings?.chapters ?? []).enumerated()), id: \.offset) { _, chapter in
                if chapter.start > 0, player.duration > 0 {
                    Capsule()
                        .fill(ProgramBoardStyle.mutedText.opacity(0.7))
                        .frame(width: 2, height: 8)
                        .position(
                            x: inset + track * CGFloat(min(1, chapter.start / player.duration)),
                            y: proxy.size.height - 6
                        )
                }
            }
        }
    }
}

// MARK: - Transcript

private struct DigestTranscriptView: View {
    let script: DigestScript
    let player: DigestPlayer
    /// False until the audio is ready: no highlight and no seeking.
    let isPlayable: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentTurn: Int? { isPlayable ? player.currentTurnIndex : nil }

    var body: some View {
        let chapterStarts = Dictionary(
            script.chapters.map { ($0.turnIndex, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )
        ScrollViewReader { proxy in
            RelayFadingScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(script.dialogue.enumerated()), id: \.offset) { index, turn in
                        if let chapter = chapterStarts[index] {
                            Text(chapter)
                                .font(AppTypography.font(.metadata))
                                .foregroundStyle(ProgramBoardStyle.mutedText)
                                .textCase(.uppercase)
                                .padding(.top, index == 0 ? 0 : 12)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 2)
                        }
                        DigestTurnRow(
                            turn: turn,
                            isCurrent: currentTurn == index,
                            isPlayable: isPlayable,
                            onSelect: { player.seek(toTurn: index) }
                        )
                        .id(index)
                    }
                }
                .padding(.vertical, 4)
            }
            .onAppear {
                // A digest reopened mid-play shows the turn being spoken.
                if let currentTurn, currentTurn > 0 { proxy.scrollTo(currentTurn, anchor: .center) }
            }
            .onChange(of: currentTurn) { _, turn in
                guard let turn else { return }
                withAnimation(RelayMotion.change(reduceMotion: reduceMotion)) {
                    proxy.scrollTo(turn, anchor: .center)
                }
            }
        }
    }
}

private struct DigestTurnRow: View {
    let turn: DigestTurn
    let isCurrent: Bool
    let isPlayable: Bool
    let onSelect: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                Text(turn.speakerName)
                    .font(AppTypography.font(.metadata))
                    .foregroundStyle(isCurrent ? ProgramBoardStyle.primaryText : ProgramBoardStyle.mutedText)
                Text(turn.text)
                    .font(AppTypography.font(.label))
                    .foregroundStyle(isCurrent ? ProgramBoardStyle.primaryText : ProgramBoardStyle.secondaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius)
                    .fill(isCurrent
                        ? BoardDarkSurfaceStyle.cardActiveFill
                        : (isHovered && isPlayable ? BoardDarkSurfaceStyle.cardFill : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isPlayable)
        .onHover { isHovered = $0 }
        .programButtonCursor(enabled: isPlayable)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isCurrent)
        .accessibilityLabel("\(turn.speakerName): \(turn.text)")
        .accessibilityHint(isPlayable ? "Plays from here" : "")
    }
}

private struct DigestChapterList: View {
    let chapters: [DigestChapter]
    let timings: DigestTimings?
    let player: DigestPlayer
    let isPlayable: Bool

    private var currentChapter: Int? { isPlayable ? player.currentChapterIndex : nil }

    private func chapterStart(_ index: Int) -> Double? {
        guard let chapters = timings?.chapters, chapters.indices.contains(index) else { return nil }
        return chapters[index].start
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Chapters")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    Button {
                        player.seek(toChapter: index)
                    } label: {
                        HStack(spacing: 8) {
                            Text(chapter.title)
                                .lineLimit(1)
                                .foregroundStyle(currentChapter == index ? ProgramBoardStyle.primaryText : ProgramBoardStyle.secondaryText)
                            Spacer(minLength: 8)
                            if let start = chapterStart(index) {
                                Text(DigestTimeFormat.clock(start))
                                    .monospacedDigit()
                                    .foregroundStyle(ProgramBoardStyle.mutedText)
                            }
                        }
                        .font(AppTypography.font(.label))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius)
                                .fill(currentChapter == index ? BoardDarkSurfaceStyle.cardActiveFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isPlayable)
                    .programButtonCursor(enabled: isPlayable)
                    .accessibilityLabel("Chapter \(index + 1), \(chapter.title)")
                }
            }
        }
    }
}

// MARK: - Composer

private struct DigestComposerView: View {
    @Bindable var model: DigestsViewModel
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: DigestComposerState { model.composer ?? DigestComposerState() }

    var body: some View {
        VStack(alignment: .leading, spacing: ProgramTicketPanelStyle.sectionSpacing) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("New digest")
                        .font(AppTypography.font(.screenTitle))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                    Text("Isabella and Puck talk it through in about three minutes, longer for a long source.")
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                Spacer(minLength: 0)
                ProgramIconButton(icon: .x, help: "Cancel new digest") { model.cancelComposer() }
            }

            SettingsSegmentedPicker(
                "Source",
                selection: Binding(get: { state.mode }, set: { model.setComposerMode($0) }),
                options: DigestComposerMode.allCases.map { (label: $0.title, value: $0) }
            )
            .frame(width: SettingsLayout.controlMaxWidth)
            .programButtonCursor()
            .disabled(state.isBusy)

            ZStack(alignment: .topLeading) {
                switch state.mode {
                case .link: linkInput.transition(.relayReplacing(.element))
                case .text: textInput.transition(.relayReplacing(.element))
                case .file: fileInput.transition(.relayReplacing(.element))
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: state.mode)

            if let extracted = state.extracted {
                VStack(alignment: .leading, spacing: 4) {
                    Text(extracted.title)
                        .font(AppTypography.font(.cardHeading))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(2)
                    if let length = state.extractedLengthLabel {
                        Text(length)
                            .font(AppTypography.font(.supporting))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                    }
                }
                .transition(.relayElement)
            }
            if let message = state.errorMessage {
                ProgramDetailNotice(message: message)
                    .transition(.relayElement)
            }

            HStack(spacing: 8) {
                if state.mode != .file {
                    ProgramDetailActionButton(
                        icon: .fileText,
                        title: state.isExtracting ? "Reading…" : "Read source",
                        disabled: !state.canExtract,
                        help: "Read source"
                    ) {
                        Task { await model.extract() }
                    }
                }
                ProgramWorkspaceActionButton(
                    title: state.isCreating ? "Starting…" : "Make digest",
                    icon: .sparkles,
                    prominence: .primary,
                    isEnabled: state.canCreate,
                    accessibilityLabel: "Make digest",
                    help: state.extracted == nil ? "Read source first" : "Make digest",
                    action: { Task { await model.create() } }
                )
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: state)
    }

    private var linkInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Link")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
            DigestComposerLinkField(
                text: Binding(
                    get: { model.composer?.link ?? "" },
                    set: { model.setComposerLink($0) }
                ),
                onSubmit: { Task { await model.extract() } }
            )
        }
    }

    private var textInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Text")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
            TextEditor(text: Binding(
                get: { model.composer?.text ?? "" },
                set: { model.setComposerText($0) }
            ))
            .font(AppTypography.font(.field))
            .foregroundStyle(ProgramBoardStyle.secondaryText)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 140, maxHeight: 260)
            .relayAppKitScrollEdgeFade()
            .padding(GraphicalTheme.spaceS)
            .background(ProgramTicketFieldBackground())
            .overlay(alignment: .topLeading) {
                if (model.composer?.text ?? "").isEmpty {
                    Text("Paste the text to turn into a digest")
                        .font(AppTypography.font(.field))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .padding(GraphicalTheme.spaceS + 5)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Text to digest")
        }
    }

    private var fileInput: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("File")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
            VStack(spacing: 10) {
                LucideImage(.fileText, size: 20)
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                Text(state.fileURL?.lastPathComponent ?? "Drop a PDF, Word, RTF, HTML, Markdown or text file")
                    .font(AppTypography.font(.label))
                    .foregroundStyle(state.fileURL == nil ? ProgramBoardStyle.mutedText : ProgramBoardStyle.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                ProgramDetailActionButton(
                    icon: .folderOpen,
                    title: state.isExtracting ? "Reading…" : "Choose file…",
                    disabled: state.isBusy,
                    help: "Choose a document"
                ) {
                    guard let url = DigestFilePicker.run() else { return }
                    Task { await model.chooseFile(url) }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, minHeight: 160)
            .background(
                RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius)
                    .fill(isDropTargeted ? BoardDarkSurfaceStyle.cardActiveFill : BoardDarkSurfaceStyle.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius)
                    .strokeBorder(ProgramBoardStyle.mutedText.opacity(isDropTargeted ? 0.8 : 0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL), !state.isBusy else { return false }
                Task { await model.chooseFile(url) }
                return true
            } isTargeted: { isDropTargeted = $0 }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isDropTargeted)
        }
    }
}

private struct DigestComposerLinkField: View {
    @Binding var text: String
    let onSubmit: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Paste a link to an article", text: $text, prompt: Text(""))
            .appPlaceholder("Paste a link to an article", when: text.isEmpty)
            .font(AppTypography.font(.field))
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .lineLimit(1)
            .onSubmit(onSubmit)
            .padding(.horizontal, GraphicalTheme.spaceS)
            .frame(height: ProgramTicketPanelStyle.compactFieldHeight)
            .background(ProgramTicketFieldBackground(isFocused: isFocused))
            .accessibilityLabel("Link")
            .onAppear {
                DispatchQueue.main.async { isFocused = true }
            }
    }
}

enum DigestFilePicker {
    static func run() -> URL? {
        WorkspaceDirectoryPicker.runAppKitDocumentPanel(
            message: "Choose a document to turn into a digest.",
            allowedContentTypes: DigestSourceExtractor.supportedFileExtensions.compactMap {
                UTType(filenameExtension: $0)
            }
        )
    }
}
