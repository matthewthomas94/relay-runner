import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ProgramBoardBackdropStyle {
    static let backdropOpacity: Double = 1.0
    static let bottomPadding: CGFloat = 22
    static var bottomCornerRadius: CGFloat {
        BoardDarkSurfaceStyle.workspaceCornerRadius
    }

    static var backdropHeight: CGFloat {
        BoardSurfaceLayout.columnTopPadding + BoardSurfaceLayout.columnHeight + bottomPadding
    }

    /// RR-564: the shell's height in a viewport. Docked it hangs at its
    /// design height; a detached window's shell fills the window.
    static func surfaceHeight(viewportHeight: CGFloat, fillsViewport: Bool) -> CGFloat {
        fillsViewport ? max(0, viewportHeight) : min(max(0, viewportHeight), backdropHeight)
    }

    static func columnHeight(surfaceHeight: CGFloat) -> CGFloat {
        max(0, surfaceHeight - BoardSurfaceLayout.columnTopPadding - bottomPadding)
    }

    static func contains(_ point: CGPoint, viewportSize: CGSize) -> Bool {
        let rect = CGRect(
            origin: .zero,
            size: CGSize(width: viewportSize.width, height: min(viewportSize.height, backdropHeight))
        )
        return ProgramBoardBackdropShape(cornerRadius: bottomCornerRadius)
            .path(in: rect)
            .contains(point)
    }
}

enum ProgramBoardLayout {
    static let panelHorizontalPadding: CGFloat = 8
    static let panelVerticalPadding: CGFloat = 16
    static let headerHorizontalInset: CGFloat = 16
    static let headerLeadingInset: CGFloat = panelHorizontalPadding + headerHorizontalInset
    static let projectsHeaderHeight: CGFloat = workHeaderHeight
    static let projectActionButtonHeight: CGFloat = SharedActionButtonMetrics.controlHeight
    static let compactControlHeight: CGFloat = 24
    static let newTicketButtonSize: CGFloat = compactControlHeight
    static let workHeaderHeight: CGFloat = 36
    static let overviewSectionSpacing: CGFloat = 12
    /// The gap under the Projects header. It is as tall as the gap above the
    /// ticket columns' first card, so the first project and the first ticket
    /// share a top edge.
    static var projectHeaderToListSpacing: CGFloat {
        workCardTopOffset - panelVerticalPadding - projectsHeaderHeight
    }
    static let workSectionSpacing: CGFloat = 16
    static let dropIndicatorHeight: CGFloat = 3
    static let dropIndicatorBottomPadding: CGFloat = 4
    static let workCardTopOffset: CGFloat = 100
    static var workScrollTopPadding: CGFloat {
        workCardTopOffset
            - panelVerticalPadding
            - workHeaderHeight
            - workSectionSpacing
            - dropIndicatorHeight
            - dropIndicatorBottomPadding
    }
    static var projectListTopOffset: CGFloat {
        panelVerticalPadding
            + projectsHeaderHeight
            + projectHeaderToListSpacing
    }
    static var projectScrollContentInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: 0, bottom: 28, trailing: 0)
    }
    static var workScrollContentInsets: EdgeInsets {
        EdgeInsets(top: workScrollTopPadding, leading: 0, bottom: 28, trailing: 0)
    }
    static let projectCardHeight: CGFloat = 136
    static let projectRowHeight: CGFloat = 48
    /// Matches the ticket cards' text inset and the column headers.
    static let projectRowHorizontalInset: CGFloat = 16
    /// Insets the Finder button as far from the row's end as from its top.
    static var projectRowActionInset: CGFloat {
        (projectRowHeight - SharedActionButtonMetrics.controlHeight) / 2
    }
    /// One gap between cards in every column, projects and tickets alike.
    static let cardSpacing: CGFloat = GraphicalTheme.spaceXS
    static let projectCardSpacing: CGFloat = cardSpacing
    static let statePanelHeight: CGFloat = BoardSurfaceLayout.columnHeight
    static let statePanelHorizontalPadding: CGFloat = BoardSurfaceLayout.horizontalPadding
    static var workspaceContentHeight: CGFloat {
        ProgramBoardBackdropStyle.backdropHeight
    }
    static var workspaceContentCenterY: CGFloat {
        workspaceContentHeight / 2
    }
}

enum ProgramWorkspaceModalBackdropStyle {
    static let backdropOpacity: Double = 0.55
    static let backgroundBlurRadius: CGFloat = 6
    static let layerZIndex: Double = 2.5
    static let modalContentZIndex: Double = 3
    static let allowsHitTesting = false
}

enum ProgramWorkspaceModalMotion {
    static let panelStyle: RelayMotion.Style = .surface

    /// Eases the modal swap together with the board blur behind it.
    static func animation(reduceMotion: Bool) -> Animation {
        RelayMotion.change(reduceMotion: reduceMotion)
    }

    /// Modal panels expand in and contract out. A leaving modal stops taking clicks
    /// so its click catcher never swallows the next click on the board. A
    /// modal that takes the place of another one (ticket detail to edit and
    /// back) arrives only once the outgoing modal has left.
    static func transition(replacing: Bool) -> AnyTransition {
        .programBoardLeaving(panelStyle, replacing: replacing)
    }

    /// The full-bleed dim behind a modal only fades.
    static var backdropTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(RelayMotion.enter),
            removal: .opacity.animation(RelayMotion.exit)
        )
    }
}

/// A Relay transition whose leaving view no longer takes clicks.
private struct ProgramBoardLeavingTransition: Transition {
    let style: RelayMotion.Style

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .modifier(RelayMotionEffect(style: style, hidden: !phase.isIdentity))
            .allowsHitTesting(phase != .didDisappear)
    }
}

private extension AnyTransition {
    /// Workspace tab pages blur and shrink out while the new page blurs and
    /// grows in at once, with no rest between them, so a switch answers
    /// straight away and the screen never flashes empty.
    static var workspaceTabPage: AnyTransition {
        programBoardLeaving(.surface)
    }

    /// Pass `replacing` for a view that takes the place of one leaving, such
    /// as a page keyed by selection: it arrives only once the outgoing view
    /// has finished its exit.
    static func programBoardLeaving(_ style: RelayMotion.Style, replacing: Bool = false) -> AnyTransition {
        .asymmetric(
            insertion: AnyTransition(ProgramBoardLeavingTransition(style: style))
                .animation(replacing ? RelayMotion.replacingEnter : RelayMotion.enter),
            removal: AnyTransition(ProgramBoardLeavingTransition(style: style)).animation(RelayMotion.exit)
        )
    }
}

enum ProgramWorkspaceModalKind: Equatable {
    case none
    case history
    case ticketDetail
    case createTicket
    case editTicket
    case spikeFollowup
    /// A Graphical alert dialog, in its own panel above the board.
    case dialog
}

struct ProgramWorkspaceModalPresentation: Equatable {
    let modalKind: ProgramWorkspaceModalKind
    let isVisible: Bool
    let surfaceHeight: CGFloat
    let backdropOpacity: Double
    let allowsHitTesting: Bool
    let layerZIndex: Double
    let modalContentZIndex: Double

    static func resolve(
        showsTicketDetail: Bool,
        showsCreateTicket: Bool,
        showsEditTicket: Bool,
        showsSpikeFollowup: Bool,
        showsHistory: Bool = false,
        showsDialog: Bool = false,
        viewportHeight: CGFloat,
        fillsViewport: Bool = false
    ) -> ProgramWorkspaceModalPresentation {
        let modalKind: ProgramWorkspaceModalKind
        if showsHistory {
            modalKind = .history
        } else if showsEditTicket {
            modalKind = .editTicket
        } else if showsCreateTicket {
            modalKind = .createTicket
        } else if showsSpikeFollowup {
            modalKind = .spikeFollowup
        } else if showsTicketDetail {
            modalKind = .ticketDetail
        } else if showsDialog {
            modalKind = .dialog
        } else {
            modalKind = .none
        }
        return ProgramWorkspaceModalPresentation(
            modalKind: modalKind,
            isVisible: modalKind != .none,
            surfaceHeight: fillsViewport
                ? max(0, viewportHeight)
                : min(max(0, viewportHeight), ProgramBoardBackdropStyle.backdropHeight),
            backdropOpacity: ProgramWorkspaceModalBackdropStyle.backdropOpacity,
            allowsHitTesting: ProgramWorkspaceModalBackdropStyle.allowsHitTesting,
            layerZIndex: ProgramWorkspaceModalBackdropStyle.layerZIndex,
            modalContentZIndex: ProgramWorkspaceModalBackdropStyle.modalContentZIndex
        )
    }
}

enum ProgramTicketPanelStyle {
    static let width: CGFloat = 560
    static let height: CGFloat = 633
    // Kit dialog: 24 points of padding all round.
    static let horizontalPadding: CGFloat = GraphicalTheme.spaceL
    static let verticalPadding: CGFloat = GraphicalTheme.spaceL
    static let compactFieldHeight: CGFloat = GraphicalTheme.controlHeight
    /// The gap between the new-ticket form's groups.
    static let sectionSpacing: CGFloat = GraphicalTheme.spaceM
    /// The new-ticket description takes the panel's spare height, down to this.
    static let createDescriptionMinHeight: CGFloat = 72
    static let executionModeDescriptionHeight: CGFloat = 24
    static func detailSize(fitting availableSize: CGSize) -> CGSize {
        CGSize(
            width: min(width, max(0, availableSize.width)),
            height: min(height, max(0, availableSize.height))
        )
    }
}

struct ProgramBoardOverlayView: View {
    @Bindable var model: ProgramBoardViewModel
    @Bindable var workspace: WorkspaceViewModel
    let settingsContent: AnyView?
    let terminalContent: (String?) -> AnyView?
    let onDismiss: () -> Void
    let onWorkspaceTabChange: (WorkspaceTab) -> Void
    let onRefresh: () -> Void
    var onCreateDiagnostics: () -> Void = {}
    /// RR-566: opens setup at its first unfinished step.
    var onFinishSetup: (() -> Void)? = nil
    var onAddExistingProject: () -> Void = {}
    var onCreateProject: () -> Void = {}
    /// RR-523: starts the agent chosen from the Start Session menu.
    let onStartSession: (SessionAgent) -> Void
    let onEndSession: () -> Void
    var onStartNoteTaker: () -> Void = {}
    var onStopNoteTaker: () -> Void = {}
    var onNotesRefresh: () async -> Void = {}
    var onNoteOpen: (ProgramBoardNoteItem) -> Void = { _ in }
    var onNoteClose: () -> Void = {}
    var onNoteDelete: (ProgramBoardNoteItem) -> Void = { _ in }
    var onNoteRecovery: (MeetingNoteRecoveryResolution, STTModel?) -> Void = { _, _ in }
    var onResumeRecoveredNote: () -> Void = {}
    let onCreateStart: (ProgramBoardLane) -> Void
    let onCreateCommit: (ProgramBoardCreateRequest) -> Void
    let onCreateCancel: () -> Void
    let onEditStart: (ProgramTicketDetail) -> Void
    let onEditCommit: (ProgramBoardEditRequest) -> Void
    let onEditCancel: () -> Void
    let onDelete: (ProgramBoardDeleteRequest) -> Void
    var onChooseTicketImages: (@escaping ([URL]) -> Void) -> Void = { completion in
        completion(ProgramTicketImagePicker.run())
    }
    let onSpikeFollowupStart: (ProgramTicketDetail) -> Void
    let onSpikeFollowupReview: (SpikeFollowupBatch, SpikeFollowupProposal, String, [String: Any]?) -> Void
    let onSpikeFollowupClose: () -> Void
    let onDrop: (_ item: ProgramStatusItem, _ sourceLane: ProgramBoardLane, _ targetLane: ProgramBoardLane) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var notesSearchFocused: Bool
    /// The modal on screen before the current update, so a modal that takes
    /// another's place can wait for it to leave.
    @State private var presentedModalKind: ProgramWorkspaceModalKind = .none

    var body: some View {
        GeometryReader { proxy in
            boardContent(viewportSize: proxy.size)
        }
    }

    /// A Notetaker that failed before it had a note keeps its cause here,
    /// since the detail panel only shows errors for a selected note.
    private var noteStartFailureMessage: String? {
        ProgramNoteStartFailurePresentation.message(for: model.noteCaptureSnapshot)
    }

    private var notesLibrary: some View {
        ZStack {
            if model.notesLoaded {
                notesLibraryContent
                    .transition(.relayAfterDots(.surface))
            } else {
                SkeletonLoader(layout: .notes, label: "Loading notes")
                    .transition(.dotDisintegrateReplacing)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.notesLoaded)
        .task {
            while !Task.isCancelled {
                await onNotesRefresh()
                do { try await Task.sleep(for: .seconds(10)) }
                catch { break }
            }
        }
    }

    /// The Notes page: the list in a left panel as wide as the Workspace's
    /// Projects panel, and the open note in its own panel beside it, with
    /// Start Notetaker at its top right.
    private var notesLibraryContent: some View {
        GeometryReader { geometry in
            HStack(alignment: .top, spacing: BoardSurfaceLayout.columnSpacing) {
                notesListPanel
                    .frame(width: BoardSurfaceLayout.boardColumnWidth(rowWidth: geometry.size.width))
                    .frame(maxHeight: .infinity)
                    .background(BoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius, panelGlass: true))
                    .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius))
                notesDetailPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius, panelGlass: true))
                    .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius))
            }
        }
    }

    private var notesListPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Notes")
                    .font(AppTypography.font(.sectionHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                Spacer()
            }
            .padding(.horizontal, 22)
            .frame(height: 60)
            if let message = model.noteLoadErrorMessage {
                ProgramDetailNotice(message: message)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .transition(.relayElement)
            }
            if let message = noteStartFailureMessage {
                ProgramDetailNotice(message: message)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .transition(.relayElement)
            }
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Search titles and summaries", text: $model.noteQuery, prompt: Text(""))
                        .appPlaceholder("Search titles and summaries", when: model.noteQuery.isEmpty)
                        .textFieldStyle(.plain)
                        .font(AppTypography.font(.field))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, GraphicalTheme.spaceS)
                        .frame(height: ProgramTicketPanelStyle.compactFieldHeight)
                        .background(ProgramTicketFieldBackground(isFocused: notesSearchFocused))
                        .focused($notesSearchFocused)
                        .onSubmit { notesSearchFocused = false }
                        .accessibilityLabel("Search notes")
                    ProgramIconButton(icon: .search, help: "Search notes") {
                        notesSearchFocused = true
                    }
                }
                RelayFadingScrollView {
                    LazyVStack(spacing: 8) {
                        if model.visibleNotes.isEmpty {
                            RelaySwap(model.noteQuery.isEmpty, style: .text, alignment: .leading) { isEmpty in
                                Text(isEmpty ? "Your notes will appear here." : "No matching notes.")
                                    .font(AppTypography.font(.supporting))
                                    .foregroundStyle(ProgramBoardStyle.mutedText)
                            }
                            .padding(.top, 28)
                            .transition(.relayReplacing(.text))
                        }
                        ForEach(model.visibleNotes) { note in
                            ProgramNoteCard(
                                item: note,
                                isSelected: model.selectedNoteDetail?.item.id == note.id,
                                onSelect: { onNoteOpen(note) }
                            )
                            // Cards returning to an empty search wait for
                            // "No matching notes." to leave their place.
                            .transition(.relayReplacing(.element))
                        }
                    }
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.noteItems)
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.noteQuery)
                }
            }
            .padding(18)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.noteLoadErrorMessage)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: noteStartFailureMessage)
    }

    /// RR-639: the right panel chats with the library (Figma 01); an open
    /// note is a card on top of it, inset so the panel shows round its edges,
    /// with no scrim (Figma 02). The card covers Start Notetaker.
    private var notesDetailPanel: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    let ownsNote = model.noteCaptureSnapshot.phase.ownsForeground
                    let note = ProgramNoteToolbarPresentation.resolve(phase: model.noteCaptureSnapshot.phase)
                    // Starting is the page's primary action; Stop steps back to secondary.
                    SettingsActionButton(
                        title: note.title,
                        icon: nil,
                        prominence: ownsNote ? .secondary : .primary,
                        isEnabled: ownsNote || ProgramNoteControlPolicy.canStart(
                            selectedProjectPath: model.selectedSessionProjectPath
                        ),
                        accessibilityLabel: note.title,
                        helpText: note.help,
                        action: ownsNote ? onStopNoteTaker : onStartNoteTaker
                    )
                }
                .padding(.horizontal, 22)
                .frame(height: 60)
                // RR-549: with no note selected the panel chats with the library.
                NoteChatPanel(
                    chat: model.noteChat,
                    scope: .library,
                    placeholder: "Ask about your notes",
                    hintIcon: .notebookText,
                    hintTitle: "Ask about all your notes",
                    hintDetail: "Select a note to ask about just that note.",
                    workingText: "Reading your notes…",
                    dictation: model.chatDictation
                )
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityHidden(model.selectedNoteDetail != nil)

            if let detail = model.selectedNoteDetail {
                ProgramNoteDetailPanel(
                    detail: detail,
                    chat: model.noteChat,
                    dictation: model.chatDictation,
                    captureSnapshot: model.noteCaptureSnapshot,
                    onClose: onNoteClose,
                    onStop: onStopNoteTaker,
                    onDelete: { onNoteDelete(detail.item) },
                    recoveryOffer: model.selectedNoteRecoveryOffer,
                    recoveryInFlight: model.noteRecoveryInFlight,
                    recoveryErrorMessage: model.noteRecoveryErrorMessage,
                    onRecover: onNoteRecovery,
                    onResume: onResumeRecoveredNote
                )
                .padding(ProgramNoteCardStyle.inset)
                // Picking another note swaps the card's contents.
                .id(detail.item.id)
                .transition(.programBoardLeaving(.surface, replacing: true))
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.selectedNoteDetail?.item.id)
    }

    private func boardContent(viewportSize: CGSize) -> some View {
        let surfaceHeight = ProgramBoardBackdropStyle.surfaceHeight(
            viewportHeight: viewportSize.height,
            fillsViewport: workspace.isDetached
        )
        let detailSurfaceSize = CGSize(
            width: viewportSize.width,
            height: surfaceHeight
        )
        let modalPresentation = ProgramWorkspaceModalPresentation.resolve(
            showsTicketDetail: model.selectedTicketDetail != nil
                || model.noteBodyModal != nil,
            showsCreateTicket: model.creating != nil,
            showsEditTicket: model.editing != nil,
            showsSpikeFollowup: model.spikeFollowupBatch != nil,
            showsDialog: GraphicalDialogWorkspacePresence.shared.count > 0,
            viewportHeight: viewportSize.height,
            fillsViewport: workspace.isDetached
        )
        let backgroundBlurRadius = modalPresentation.isVisible
            ? ProgramWorkspaceModalBackdropStyle.backgroundBlurRadius
            : 0
        // A modal that replaces another (ticket detail to edit and back)
        // waits for it to leave; one opening over the board arrives at once.
        let modalTransition = ProgramWorkspaceModalMotion.transition(
            replacing: presentedModalKind != .none
        )
        return ZStack(alignment: .topLeading) {
            ProgramBoardGlassShell()
                .frame(maxWidth: .infinity)
                .frame(height: surfaceHeight)
                .allowsHitTesting(false)

            Color.clear
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in
                    if modalPresentation.isVisible {
                        dismissActiveModal()
                    } else if !workspace.isDetached,
                              !ProgramBoardBackdropStyle.contains(value.location, viewportSize: viewportSize) {
                        onDismiss()
                    }
                })

            if workspace.isDetached {
                // RR-564: the top bar moves the window; tabs and buttons sit above it.
                WorkspaceWindowDragArea()
                    .frame(maxWidth: .infinity)
                    .frame(height: WorkspaceWindowPlacement.topBarHeight + BoardSurfaceLayout.navigationTopPadding)
                    .zIndex(1)
            }

            WorkspaceMenuBarStrip(workspace: workspace)
            .frame(maxWidth: .infinity)
            .padding(.top, BoardSurfaceLayout.navigationTopPadding)
            .blur(radius: backgroundBlurRadius)
            .allowsHitTesting(!modalPresentation.isVisible)
            .zIndex(2)

            HStack(spacing: 12) {
                WorkspaceMenuBarUpdateButton(updater: workspace.updater)
                    .allowsHitTesting(!modalPresentation.isVisible)
            }
            .frame(height: BoardSurfaceLayout.navigationHeight)
            .padding(.top, BoardSurfaceLayout.navigationTopPadding)
            .padding(.trailing, BoardSurfaceLayout.horizontalPadding)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .blur(radius: backgroundBlurRadius)
            .zIndex(2)

            // Tabs, and the Workspace states within the work tab, swap as pages:
            // the old page blurs out as the new one blurs in, with no gap.
            ZStack(alignment: .topLeading) {
                if workspace.selectedTab == .terminal,
                   let terminalContent = terminalContent(workspace.isGeneralContext ? nil : workspace.contextPath) {
                    VStack(spacing: 0) {
                        terminalContent
                            .padding(.top, BoardSurfaceLayout.columnTopPadding)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, BoardSurfaceLayout.horizontalPadding)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .blur(radius: backgroundBlurRadius)
                    .allowsHitTesting(!modalPresentation.isVisible)
                    .transition(.workspaceTabPage)
                } else if workspace.selectedTab == .systemSettings, let settingsContent {
                    VStack(spacing: 0) {
                        settingsContent
                            .padding(.top, BoardSurfaceLayout.columnTopPadding)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, BoardSurfaceLayout.horizontalPadding)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .blur(radius: backgroundBlurRadius)
                    .allowsHitTesting(!modalPresentation.isVisible)
                    .transition(.workspaceTabPage)
                } else if workspace.selectedTab == .notes {
                    notesLibrary
                        .padding(.top, BoardSurfaceLayout.columnTopPadding)
                        .padding(.horizontal, BoardSurfaceLayout.horizontalPadding)
                        .padding(.bottom, 20)
                        .frame(height: surfaceHeight)
                        .transition(.workspaceTabPage)
                } else if workspace.showsWorkTab {
                    let contentPresentation = boardContentPresentation
                    VStack(spacing: 0) {
                        ProgramBoardContent(
                            model: model,
                            onRefresh: onRefresh,
                            onCreateDiagnostics: onCreateDiagnostics,
                            onDismiss: onDismiss,
                            onAddExistingProject: onAddExistingProject,
                            onCreateProject: onCreateProject,
                            onCreateStart: onCreateStart,
                            onNoteOpen: onNoteOpen,
                            onDrop: onDrop,
                            onFinishSetup: onFinishSetup
                        )
                        .padding(.top, contentPresentation.workspaceTopPadding)

                        if contentPresentation.usesTrailingSpacer {
                            Spacer(minLength: 0)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(
                        height: surfaceHeight,
                        alignment: contentPresentation.fillsWorkspace ? .center : .top
                    )
                    .blur(radius: backgroundBlurRadius)
                    .allowsHitTesting(!modalPresentation.isVisible)
                    .id(contentPresentation)
                    .transition(.workspaceTabPage)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.selectedTab)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: boardContentPresentation)

            ProgramDragPreviewLayer(model: model)
                .blur(radius: backgroundBlurRadius)
                .allowsHitTesting(!modalPresentation.isVisible)

            if modalPresentation.isVisible {
                ProgramWorkspaceModalDimLayer(presentation: modalPresentation)
                    .zIndex(modalPresentation.layerZIndex)
                    .transition(ProgramWorkspaceModalMotion.backdropTransition)
            }

            if let detail = model.selectedTicketDetail,
               model.creating == nil,
               model.editing == nil,
               model.spikeFollowupBatch == nil {
                ProgramBoardModalLayer(
                    onDismiss: model.clearSelectedTicket,
                    availableHeight: detailSurfaceSize.height
                ) {
                    ProgramTicketDetailPanel(
                        detail: detail,
                        theme: model.theme,
                        onClose: model.clearSelectedTicket,
                        onEdit: { onEditStart(detail) },
                        onDelete: onDelete,
                        onSpikeFollowup: { onSpikeFollowupStart(detail) },
                        panelSize: ProgramTicketPanelStyle.detailSize(fitting: detailSurfaceSize)
                    )
                }
                .transition(modalTransition)
            }


            if let detail = model.noteBodyModal {
                ProgramBoardModalLayer(
                    onDismiss: { model.closeViewedDetail() },
                    availableHeight: detailSurfaceSize.height
                ) {
                    ProgramNoteBodyPanel(
                        detail: detail,
                        theme: model.theme,
                        onClose: { model.closeViewedDetail() },
                        panelSize: ProgramTicketPanelStyle.detailSize(fitting: detailSurfaceSize)
                    )
                }
                .transition(modalTransition)
            }

            if let draft = model.creating {
                ProgramBoardModalLayer(onDismiss: onCreateCancel) {
                    ProgramTicketCreateModal(
                        draft: draft,
                        projects: model.projectTargets,
                        makeRequest: { selectedProjectPath, title, description, executionMode, imageURLs in
                            model.createRequest(
                                selectedProjectPath: selectedProjectPath,
                                title: title,
                                description: description,
                                executionMode: executionMode,
                                imageURLs: imageURLs
                            )
                        },
                        onCommit: onCreateCommit,
                        onCancel: onCreateCancel,
                        errorMessage: model.creatingErrorMessage,
                        isSaving: model.ticketSaveInFlight,
                        chooseImages: onChooseTicketImages
                    )
                }
                .id("\(draft.lane.id)-\(draft.selectedProjectPath ?? "all")")
                .transition(modalTransition)
            }

            if let draft = model.editing {
                ProgramBoardModalLayer(onDismiss: onEditCancel) {
                    ProgramTicketEditModal(
                        draft: draft,
                        makeRequest: { title, status, priority, executionMode, description, acceptanceCriteria, imageURLs in
                            model.editRequest(
                                title: title,
                                status: status,
                                priority: priority,
                                executionMode: executionMode,
                                description: description,
                                acceptanceCriteria: acceptanceCriteria,
                                imageURLs: imageURLs
                            )
                        },
                        onCommit: onEditCommit,
                        onCancel: onEditCancel,
                        onDelete: onDelete,
                        errorMessage: model.editingErrorMessage,
                        isSaving: model.ticketSaveInFlight,
                        chooseImages: onChooseTicketImages
                    )
                }
                .id(draft.id)
                .transition(modalTransition)
            }

            if let batch = model.spikeFollowupBatch {
                ProgramBoardModalLayer(onDismiss: onSpikeFollowupClose) {
                    ProgramSpikeFollowupReviewModal(
                        batch: batch,
                        onReview: onSpikeFollowupReview,
                        onClose: onSpikeFollowupClose
                    )
                }
                .id(batch.id)
                .transition(modalTransition)
            }
        }
        .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
        .environment(\.workspaceColumnHeight, ProgramBoardBackdropStyle.columnHeight(surfaceHeight: surfaceHeight))
        .coordinateSpace(name: "programBoard")
        .background(
            ProgramBoardWindowFrameReader { frame in
                model.updateBoardFrameInWindow(frame)
            }
        )
        .ignoresSafeArea(edges: .top)
        .onChange(of: workspace.selectedTab) { _, tab in
            // RR-595: View ticket and View note belong to the tab that opened them.
            model.closeViewedDetail()
            onWorkspaceTabChange(tab)
        }
        .onChange(of: modalPresentation.modalKind, initial: true) { _, kind in
            presentedModalKind = kind
        }
        .onPreferenceChange(ProgramColumnFramesKey.self) { model.columnFrames = $0 }
        .animation(
            ProgramWorkspaceModalMotion.animation(reduceMotion: reduceMotion),
            value: modalPresentation.modalKind
        )
    }

    private func dismissActiveModal() {
        if model.closeViewedDetail() {
            return
        } else if model.editing != nil {
            onEditCancel()
        } else if model.creating != nil {
            onCreateCancel()
        } else if model.spikeFollowupBatch != nil {
            onSpikeFollowupClose()
        } else if model.selectedNoteDetail != nil {
            onNoteClose()
        } else if model.selectedTicketDetail != nil {
            model.clearSelectedTicket()
        }
    }

    private var boardContentPresentation: ProgramBoardContentPresentation {
        ProgramBoardContentPresentation.resolve(
            hasSnapshot: model.snapshot != nil,
            hasRegisteredProjects: model.snapshot?.hasRegisteredProjects ?? false,
            reloadState: model.reloadState,
            gitReady: model.gitReady
        )
    }
}

/// The glass background level: Figma's lightly blurred desktop under a black that is
/// solid at the notch and eases to 75% at the foot, so the glass shows
/// through more toward the bottom.
private struct ProgramBoardGlassShell: View {
    var body: some View {
        let shape = ProgramBoardBackdropShape(cornerRadius: ProgramBoardBackdropStyle.bottomCornerRadius)
        LiquidGlassBackdrop(blurRadius: ShellGlassEffectView.shellBlurRadius)
            .overlay(BoardDarkSurfaceStyle.shellFill)
            .clipShape(shape)
    }
}

private struct ProgramBoardBackdropShape: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(cornerRadius, rect.width / 2, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - radius),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}

/// The dim over the board while a modal is open. The board behind it is
/// blurred separately.
private struct ProgramWorkspaceModalDimLayer: View {
    let presentation: ProgramWorkspaceModalPresentation

    var body: some View {
        ProgramBoardBackdropShape(cornerRadius: ProgramBoardBackdropStyle.bottomCornerRadius)
            .fill(Color.black.opacity(presentation.backdropOpacity))
            .frame(maxWidth: .infinity)
            .frame(height: presentation.surfaceHeight)
            .allowsHitTesting(presentation.allowsHitTesting)
            .accessibilityHidden(true)
    }
}

private struct ProgramBoardModalLayer<Content: View>: View {
    let onDismiss: () -> Void
    let availableHeight: CGFloat?
    @ViewBuilder let content: Content
    @Environment(\.workspaceColumnHeight) private var columnHeight

    init(
        onDismiss: @escaping () -> Void,
        availableHeight: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.onDismiss = onDismiss
        self.availableHeight = availableHeight
        self.content = content()
    }

    var body: some View {
        ZStack {
            ProgramWorkspaceModalClickCatcher(onDismiss: onDismiss)
            content
        }
        .frame(maxWidth: .infinity)
        .frame(height: availableHeight
            ?? BoardSurfaceLayout.columnTopPadding + columnHeight + ProgramBoardBackdropStyle.bottomPadding)
        .frame(maxHeight: .infinity, alignment: .top)
        .zIndex(ProgramWorkspaceModalBackdropStyle.modalContentZIndex)
    }
}

private struct ProgramWorkspaceModalClickCatcher: NSViewRepresentable {
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> WorkspaceModalBackdropHitView {
        WorkspaceModalBackdropHitView(onDismiss: onDismiss)
    }

    func updateNSView(_ nsView: WorkspaceModalBackdropHitView, context: Context) {
        nsView.onDismiss = onDismiss
    }
}

final class WorkspaceModalBackdropHitView: NSView {
    var onDismiss: () -> Void
    private weak var registeredPanel: BoardOverlayPanel?

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let panel = window as? BoardOverlayPanel
        guard registeredPanel !== panel else { return }
        registeredPanel?.unregisterWorkspaceModalBackdrop()
        registeredPanel = panel
        panel?.registerWorkspaceModalBackdrop()
    }

    override func mouseDown(with event: NSEvent) {
        // Keep the blocker mounted through mouse-up so one click cannot both
        // dismiss the modal and select content underneath it.
    }

    override func mouseUp(with event: NSEvent) {
        onDismiss()
    }
}

private struct ProgramColumnFramesKey: PreferenceKey {
    typealias Value = [ProgramBoardLane: CGRect]
    static var defaultValue: Value = [:]
    static func reduce(value: inout Value, nextValue: () -> Value) {
        value.merge(nextValue()) { $1 }
    }
}

private struct ProgramBoardWindowFrameReader: NSViewRepresentable {
    let onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> ProgramBoardWindowFrameReaderView {
        ProgramBoardWindowFrameReaderView(onChange: onChange)
    }

    func updateNSView(_ nsView: ProgramBoardWindowFrameReaderView, context: Context) {
        nsView.onChange = onChange
        nsView.reportFrame()
    }
}

private final class ProgramBoardWindowFrameReaderView: NSView {
    var onChange: (CGRect) -> Void
    private var lastFrame: CGRect = .null

    init(onChange: @escaping (CGRect) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        onChange = { _ in }
        super.init(coder: coder)
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        reportFrame()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportFrame()
    }

    func reportFrame() {
        guard window != nil else { return }
        let frame = convert(bounds, to: nil)
        guard frame.width > 0,
              frame.height > 0,
              frame != lastFrame else {
            return
        }
        lastFrame = frame
        DispatchQueue.main.async { [weak self] in
            self?.onChange(frame)
        }
    }
}

private struct ProgramDragPreviewLayer: View {
    @Bindable var model: ProgramBoardViewModel

    var body: some View {
        if let drag = model.dragPreview {
            ProgramWorkCard(
                item: drag.item,
                isSelected: false,
                showsProjectContext: true,
                isDraggingSource: false,
                isHovered: false,
                onSelect: {}
            )
            .accessibilityHidden(true)
            .frame(width: 246)
            .opacity(0.95)
            // RR-622: a released card lands at rest size as it reaches its place.
            .scaleEffect(drag.isSettling ? 1 : 1.03)
            .shadow(color: Color.black.opacity(drag.isSettling ? 0 : 0.55), radius: 22, x: 0, y: 14)
            .position(drag.cardCenter)
            .allowsHitTesting(false)
            .transaction { transaction in
                // The card follows the pointer exactly; only its flight
                // home after the release is animated.
                if !drag.isSettling {
                    transaction.animation = nil
                }
            }
        }
    }
}

private struct ProgramButtonCursor: ViewModifier {
    let enabled: Bool
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering {
                    guard enabled, !isPushed else { return }
                    (enabled ? NSCursor.pointingHand : NSCursor.arrow).push()
                    isPushed = true
                } else if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onChange(of: enabled) { _, isEnabled in
                guard !isEnabled, isPushed else { return }
                NSCursor.pop()
                isPushed = false
            }
            .onDisappear {
                guard isPushed else { return }
                NSCursor.pop()
                isPushed = false
            }
    }
}

extension View {
    func programButtonCursor(enabled: Bool = true) -> some View {
        modifier(ProgramButtonCursor(enabled: enabled))
    }
}

enum ProgramBoardControlShape {
    case capsule
    case circle
    case rounded(CGFloat)
    case custom(AnyShape)
}

struct ProgramBoardInteractiveBackground: View {
    let shape: ProgramBoardControlShape
    let presentation: ProgramBoardInteractionPresentation
    let disabled: Bool
    var usesCardStyle = false

    var body: some View {
        switch shape {
        case .capsule:
            Capsule()
                .fill(backgroundColor)
                .overlay(Capsule().fill(hoverOverlay))
                .overlay(Capsule().strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1))
                .overlay(Capsule().strokeBorder(strokeColor, lineWidth: GraphicalTheme.focusRingWidth))
        case .circle:
            Circle()
                .fill(backgroundColor)
                .overlay(Circle().fill(hoverOverlay))
                .overlay(Circle().strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1))
                .overlay(Circle().strokeBorder(strokeColor, lineWidth: GraphicalTheme.focusRingWidth))
        case .rounded(let radius):
            RoundedRectangle(cornerRadius: radius)
                .fill(backgroundColor)
                .overlay(
                    RoundedRectangle(cornerRadius: radius)
                        .fill(hoverOverlay)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(strokeColor, lineWidth: GraphicalTheme.focusRingWidth)
                )
        case .custom(let shape):
            shape
                .fill(backgroundColor)
                .overlay(shape.fill(hoverOverlay))
                .overlay(shape.stroke(strokeColor, lineWidth: GraphicalTheme.focusRingWidth))
        }
    }

    /// Cards and controls share the glass action fill: neutral-3 at 75%,
    /// lifting to neutral-4 at 75% on hover or when selected.
    private var backgroundColor: Color {
        if usesCardStyle {
            let fill = presentation.usesHoverFill
                ? BoardDarkSurfaceStyle.cardActiveFill
                : BoardDarkSurfaceStyle.cardFill
            return disabled ? fill.opacity(0.55) : fill
        }
        if disabled {
            return BoardDarkSurfaceStyle.cardFill.opacity(0.55)
        }
        return presentation.usesHoverFill
            ? BoardDarkSurfaceStyle.cardActiveFill
            : BoardDarkSurfaceStyle.cardFill
    }

    /// Hover swaps the fill for the lighter action fill rather than tinting it.
    private var hoverOverlay: Color { .clear }

    /// No borders in the kit; a focused control shows the soft white ring.
    private var strokeColor: Color {
        guard !disabled, !usesCardStyle, presentation.strokeOpacity >= 0.24 else { return .clear }
        return GraphicalTheme.focusRing
    }
}

private struct ProgramBoardControlChrome: ViewModifier {
    let disabled: Bool
    let selected: Bool
    let shape: ProgramBoardControlShape
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    private var presentation: ProgramBoardInteractionPresentation {
        ProgramBoardInteractionPresentation.resolve(
            surface: .control,
            isEnabled: !disabled,
            isSelected: selected,
            isHovered: isHovered,
            isFocused: isFocused,
            reduceMotion: reduceMotion
        )
    }

    func body(content: Content) -> some View {
        content
            .background(
                ProgramBoardInteractiveBackground(
                    shape: shape,
                    presentation: presentation,
                    disabled: disabled
                )
            )
            .contentShape(Rectangle())
            .animation(presentation.animation, value: presentation)
            .focusable(!disabled)
            .focusEffectDisabled(true)
            .focused($isFocused)
            .onHover { isHovered = !disabled && $0 }
    }
}

private extension View {
    func programControlChrome(
        disabled: Bool = false,
        selected: Bool = false,
        shape: ProgramBoardControlShape = .capsule
    ) -> some View {
        modifier(ProgramBoardControlChrome(disabled: disabled, selected: selected, shape: shape))
    }
}

enum ProgramBoardContentPresentation: Equatable {
    case board
    case noRegisteredProjects
    case loadFailure
    case settingUp

    static let settingUpTitle = "Setting up your project..."
    static let settingUpFontRole: AppTypography.Role = .sectionHeading
    static let settingUpForegroundOpacity = 0.92

    var fillsWorkspace: Bool { self == .settingUp }
    var usesTrailingSpacer: Bool { !fillsWorkspace }
    var workspaceTopPadding: CGFloat {
        fillsWorkspace ? 0 : BoardSurfaceLayout.columnTopPadding
    }

    /// RR-569: with no usable Git yet the board says it is still setting up,
    /// whatever it last loaded, until RR-566's failure names the missing
    /// developer tools.
    static func resolve(
        hasSnapshot: Bool,
        hasRegisteredProjects: Bool,
        reloadState: ProgramBoardReloadState,
        gitReady: Bool = true
    ) -> ProgramBoardContentPresentation {
        guard gitReady else {
            if case .failed = reloadState { return .loadFailure }
            return .settingUp
        }
        guard hasSnapshot else {
            if case .failed = reloadState { return .loadFailure }
            return .settingUp
        }
        return hasRegisteredProjects ? .board : .noRegisteredProjects
    }
}

private struct ProgramBoardContent: View {
    @Bindable var model: ProgramBoardViewModel
    let onRefresh: () -> Void
    let onCreateDiagnostics: () -> Void
    let onDismiss: () -> Void
    let onAddExistingProject: () -> Void
    let onCreateProject: () -> Void
    let onCreateStart: (ProgramBoardLane) -> Void
    var onNoteOpen: (ProgramBoardNoteItem) -> Void = { _ in }
    let onDrop: (_ item: ProgramStatusItem, _ sourceLane: ProgramBoardLane, _ targetLane: ProgramBoardLane) -> Void
    var onFinishSetup: (() -> Void)? = nil

    var body: some View {
        switch ProgramBoardContentPresentation.resolve(
            hasSnapshot: model.snapshot != nil,
            hasRegisteredProjects: model.snapshot?.hasRegisteredProjects ?? false,
            reloadState: model.reloadState,
            gitReady: model.gitReady
        ) {
        case .board:
            if let snapshot = model.snapshot {
                HStack(alignment: .top, spacing: BoardSurfaceLayout.columnSpacing) {
                    ProgramOverviewColumn(
                        snapshot: snapshot,
                        projectTargets: model.projectTargets,
                        selectedProjectPaths: model.selectedProjectPaths,
                        errorMessage: model.errorMessage,
                        isDiagnosticsExporting: model.isDiagnosticsExporting,
                        theme: model.theme,
                        usesProjectRegistryV2: ProjectRegistryV2Rollout.isEnabled(),
                        onSelectAll: model.selectAllProjects,
                        onAddExistingProject: onAddExistingProject,
                        onCreateProject: onCreateProject,
                        onToggleProject: model.toggleProject(path:),
                        onRetry: onRefresh,
                        onCreateDiagnostics: onCreateDiagnostics,
                        onDismiss: onDismiss
                    )
                    ForEach(ProgramBoardLane.allCases) { lane in
                        ProgramWorkColumnPanel(
                            model: model,
                            lane: lane,
                            showsProjectContext: model.showsProjectContext,
                            theme: model.theme,
                            canCreate: !model.projectTargets.isEmpty,
                            onCreate: { onCreateStart(lane) },
                            onNoteOpen: onNoteOpen,
                            onDrop: onDrop
                        )
                    }
                }
                .padding(.horizontal, BoardSurfaceLayout.horizontalPadding)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        case .noRegisteredProjects:
            if model.snapshot != nil {
                ProgramStatePanel(
                    title: "No registered projects",
                    detail: nil,
                    reloadState: model.reloadState,
                    theme: model.theme,
                    onRefresh: nil,
                    onDismiss: onDismiss,
                    primaryActionTitle: "Add existing project",
                    primaryAction: onAddExistingProject,
                    secondaryActionTitle: "Create Project",
                    secondaryAction: onCreateProject
                )
                .padding(.horizontal, ProgramBoardLayout.statePanelHorizontalPadding)
            }
        case .loadFailure:
            ProgramStatePanel(
                title: "Work temporarily unavailable",
                detail: model.errorMessage ?? "Relay Runner orchestrator is not reachable.",
                reloadState: model.reloadState,
                theme: model.theme,
                onRefresh: onRefresh,
                onDismiss: onDismiss,
                // RR-566: unfinished setup links to the step that fixes it.
                primaryActionTitle: model.setupBlocked && onFinishSetup != nil
                    ? WorkspaceSetupBlocker.finishSetupTitle : nil,
                primaryAction: onFinishSetup,
                primaryActionIcon: .settings,
                primaryActionHelp: "Open setup at the step that isn't finished",
                diagnosticsPreview: model.supportBundlePreview,
                isDiagnosticsExporting: model.isDiagnosticsExporting,
                onCreateDiagnostics: onCreateDiagnostics
            )
            .padding(.horizontal, ProgramBoardLayout.statePanelHorizontalPadding)
        case .settingUp:
            settingUpSurface
        }
    }

    private var settingUpSurface: some View {
        Text(ProgramBoardContentPresentation.settingUpTitle)
            .font(AppTypography.font(ProgramBoardContentPresentation.settingUpFontRole))
            .foregroundStyle(Color.white.opacity(ProgramBoardContentPresentation.settingUpForegroundOpacity))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

private struct ProgramOverviewColumn: View {
    let snapshot: ProgramDashboardSnapshot
    let projectTargets: [ProgramBoardProjectTarget]
    let selectedProjectPaths: [String]
    let errorMessage: String?
    let isDiagnosticsExporting: Bool
    let theme: ParticleFieldRenderer.Theme?
    let usesProjectRegistryV2: Bool
    let onSelectAll: () -> Void
    let onAddExistingProject: () -> Void
    let onCreateProject: () -> Void
    let onToggleProject: (String) -> Void
    let onRetry: () -> Void
    let onCreateDiagnostics: () -> Void
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleProjects: [ProgramStatusItem] {
        ProgramProjectRowFilter.visibleProjects(snapshot.projects, query: "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProgramProjectsHeader(
                isAllSelected: selectedProjectPaths.isEmpty,
                usesProjectRegistryV2: usesProjectRegistryV2,
                onSelectAll: onSelectAll,
                onAddExistingProject: onAddExistingProject,
                onCreateProject: onCreateProject
            )

            if let errorMessage {
                ProgramErrorStrip(
                    message: errorMessage,
                    isDiagnosticsExporting: isDiagnosticsExporting,
                    onRetry: onRetry,
                    onCreateDiagnostics: onCreateDiagnostics
                )
                    .padding(.top, ProgramBoardLayout.overviewSectionSpacing)
                    .transition(.relayElement)
            }

            // The gap that lines the first project up with the first ticket.
            Color.clear
                .frame(height: ProgramBoardLayout.projectHeaderToListSpacing)

            BoardOverlayScrollView(contentInsets: ProgramBoardLayout.projectScrollContentInsets) {
                VStack(alignment: .leading, spacing: ProgramBoardLayout.projectCardSpacing) {
                    ForEach(visibleProjects) { item in
                        let itemPath = item.project?.path
                        let scopedPath = itemPath.flatMap { path in
                            projectTargets.first {
                                ProgramBoardProjectPath.matches($0.path, path)
                            }?.path ?? path
                        }
                        ProgramProjectCard(
                            item: item,
                            isSelected: ProgramBoardProjectPath.contains(selectedProjectPaths, scopedPath),
                            onSelect: {
                                if let path = scopedPath {
                                    onToggleProject(path)
                                }
                            },
                            onOpenInFinder: onDismiss
                        )
                        .transition(.relayElement)
                    }
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: visibleProjects)
            }

            Spacer(minLength: 0)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: errorMessage)
        .programColumnChrome(theme: theme)
    }
}

struct ProgramProjectsHeaderPresentation: Equatable {
    let isAllSelected: Bool
    let usesProjectRegistryV2: Bool

    var actionTitle: String { usesProjectRegistryV2 ? "Add project" : "Select all" }
    var actionProminence: SharedActionButtonProminence { .secondary }
}

struct ProgramEditButtonPresentation: Equatable {
    let isEnabled: Bool
    let help: String
    let accessibilityLabel: String

    static func resolve(
        isEnabled: Bool,
        help: String,
        accessibilityLabel: String = "Edit ticket"
    ) -> ProgramEditButtonPresentation {
        ProgramEditButtonPresentation(
            isEnabled: isEnabled,
            help: help,
            accessibilityLabel: accessibilityLabel
        )
    }
}

struct ProgramSpikeFollowupActionPresentation: Equatable {
    let isVisible: Bool

    static func resolve(
        executionMode: Ticket.ExecutionMode?,
        status: Ticket.Status?,
        runID: Int?,
        spikeReport: String?
    ) -> ProgramSpikeFollowupActionPresentation {
        ProgramSpikeFollowupActionPresentation(
            isVisible: executionMode == .spike
                && status == .done
                && runID != nil
                && spikeReport?.isEmpty == false
        )
    }
}

private struct ProgramProjectsHeader: View {
    let isAllSelected: Bool
    let usesProjectRegistryV2: Bool
    let onSelectAll: () -> Void
    let onAddExistingProject: () -> Void
    let onCreateProject: () -> Void

    private var presentation: ProgramProjectsHeaderPresentation {
        ProgramProjectsHeaderPresentation(
            isAllSelected: isAllSelected,
            usesProjectRegistryV2: usesProjectRegistryV2
        )
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            Text("Projects")
                .font(AppTypography.font(.programProjectsHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            if presentation.usesProjectRegistryV2 {
                ProgramAddProjectMenu(
                    title: presentation.actionTitle,
                    onAddExistingProject: onAddExistingProject,
                    onCreateProject: onCreateProject
                )
            } else {
                ProgramWorkspaceActionButton(
                    title: presentation.actionTitle,
                    icon: nil,
                    prominence: presentation.actionProminence,
                    accessibilityLabel: "Show tickets from all projects",
                    help: "Show all projects",
                    action: onSelectAll
                )
            }
        }
        .padding(.horizontal, ProgramBoardLayout.headerHorizontalInset)
        .frame(height: ProgramBoardLayout.projectsHeaderHeight)
    }
}

private enum ProgramAddProjectMenuMetrics {
    static let disclosureWidth: CGFloat = 32
    static let dividerWidth: CGFloat = 1
    /// The divider is the label colour at this opacity, so it shows at rest.
    static let dividerOpacity: Double = 0.14
}

private struct ProgramAddProjectMenu: View {
    let title: String
    let onAddExistingProject: () -> Void
    let onCreateProject: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var palette: SharedActionButtonPalette { .settingsSecondary }

    private var presentation: SettingsActionPresentation {
        SettingsActionPresentation.resolve(
            isEnabled: true,
            isHovered: isHovered,
            isFocused: false,
            reduceMotion: reduceMotion
        )
    }

    @State private var isPresented = false

    private enum Choice: Hashable { case existing, create }

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(alignment: .center, spacing: 0) {
                Text(title)
                    .font(AppTypography.font(.programAction))
                    .lineLimit(1)
                    .padding(.horizontal, SharedActionButtonMetrics.horizontalPadding)
                    .frame(height: SharedActionButtonMetrics.controlHeight)
                Rectangle()
                    .fill(palette.foreground.opacity(ProgramAddProjectMenuMetrics.dividerOpacity))
                    .frame(
                        width: ProgramAddProjectMenuMetrics.dividerWidth,
                        height: SharedActionButtonMetrics.controlHeight
                    )
                LucideImage(.chevronDown, size: 12)
                    .frame(
                        width: ProgramAddProjectMenuMetrics.disclosureWidth,
                        height: SharedActionButtonMetrics.controlHeight
                    )
                    .accessibilityHidden(true)
            }
            .foregroundStyle(palette.foreground.opacity(presentation.foregroundOpacity))
            .frame(height: SharedActionButtonMetrics.controlHeight)
            .background(
                SharedActionButtonSurface(
                    prominence: .secondary,
                    presentation: presentation,
                    palette: palette
                )
            )
            .contentShape(
                RoundedRectangle(
                    cornerRadius: SharedActionButtonMetrics.cornerRadius,
                    style: .continuous
                )
            )
        }
        .buttonStyle(.graphicalPress)
        .fixedSize()
        .focusEffectDisabled(SettingsLayout.systemFocusEffectDisabled)
        .keyboardFocusRing(
            RoundedRectangle(cornerRadius: SharedActionButtonMetrics.cornerRadius, style: .continuous),
            isInset: false
        )
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: presentation.animationDuration), value: presentation)
        .programButtonCursor(enabled: true)
        .accessibilityLabel("Add project")
        .notchHint("Add project")
        .background {
            SettingsDropdownPresenter(isPresented: $isPresented, alignsTrailing: true) {
                SettingsMenuOptions(
                    title: "Add project",
                    selection: Binding<Choice?>(
                        get: { nil },
                        set: { choice in
                            switch choice {
                            case .existing: onAddExistingProject()
                            case .create: onCreateProject()
                            case nil: break
                            }
                        }
                    ),
                    options: [("Add existing project", .existing), ("Create new project", .create)],
                    showsCheckmarks: false
                ) { isPresented = false }
                .environment(\.colorScheme, .dark)
            }
        }
    }
}

/// A project in the Projects panel, styled like a Settings category: no fill
/// at rest, the active action fill on hover, and a solid fill while it filters the
/// board. Several rows can be selected at once.
private struct ProgramProjectCard: View {
    let item: ProgramStatusItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenInFinder: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isIconHovered = false
    @State private var isPickingIcon = false

    private static let iconSlotSize: CGFloat = 24
    /// Puts the icon's glyph under the "Projects" heading's leading edge.
    private static let leadingInset: CGFloat = ProgramBoardLayout.projectRowHorizontalInset - 4

    private var iconStore: ProjectIconStore { .shared }

    private var isEnabled: Bool {
        item.project?.path != nil
    }

    private var presentation: ProgramBoardInteractionPresentation {
        SettingsNavigationPresentation.resolve(
            selected: isSelected,
            isHovered: isHovered,
            // A clicked row never keeps a focus ring: deselecting returns it
            // to no background. The keyboard's ring is drawn over the row.
            isFocused: false,
            reduceMotion: reduceMotion
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous)
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 8) {
                // Reserves room for the icon button overlaid outside the row button.
                Color.clear
                    .frame(width: Self.iconSlotSize, height: Self.iconSlotSize)
                    .accessibilityHidden(true)
                // A long name tightens a little, like the column headings; one
                // that still overflows loses its tail.
                Text(item.project?.name ?? "Unknown project")
                    .font(AppTypography.font(.button))
                    .foregroundStyle(ProgramBoardStyle.primaryText.opacity(presentation.foregroundOpacity))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                // Reserves room for the actions overlaid outside the row button.
                // Fixed size: if this copy could shrink, a long name would run
                // under the real actions drawn on top.
                actions.fixedSize().hidden().accessibilityHidden(true)
            }
            .padding(.leading, Self.leadingInset)
            .padding(.trailing, ProgramBoardLayout.projectRowHorizontalInset)
            .frame(maxWidth: .infinity, minHeight: ProgramBoardLayout.projectRowHeight, alignment: .leading)
            .background {
                ZStack {
                    // Hover lifts the row to the same active action fill a
                    // selected row has and the Workspace tabs share.
                    shape.fill(isSelected || isHovered ? BoardDarkSurfaceStyle.cardActiveFill : .clear)
                    shape.fill(Color.white.opacity(presentation.fillOverlayOpacity))
                }
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    Color.white.opacity(isSelected || isHovered ? 0 : presentation.strokeOpacity),
                    lineWidth: 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.graphicalPress)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .animation(presentation.animationDuration > 0 ? RelayMotion.hover : nil, value: presentation)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isSelected)
        .focusEffectDisabled(true)
        .keyboardFocusRing(shape)
        .onHover { isHovered = isEnabled && $0 }
        .programButtonCursor(enabled: isEnabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .notchHint(isSelected ? "Stop filtering" : "Show project tickets")
        .overlay(alignment: .leading) {
            iconButton.padding(.leading, Self.leadingInset)
        }
        .overlay(alignment: .trailing) {
            actions.fixedSize().padding(.trailing, ProgramBoardLayout.projectRowActionInset)
        }
    }

    /// The project's icon; clicking it opens the picker.
    @ViewBuilder
    private var iconButton: some View {
        if let path = item.project?.path {
            let shape = RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS, style: .continuous)
            Button { isPickingIcon.toggle() } label: {
                LucideImage(iconStore.icon(for: path), size: 16)
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .frame(width: Self.iconSlotSize, height: Self.iconSlotSize)
                    .background(shape.fill(Color.white.opacity(isIconHovered || isPickingIcon ? 0.1 : 0)))
                    .contentShape(shape)
            }
            .buttonStyle(.graphicalPress)
            .focusEffectDisabled(true)
            .onHover { isIconHovered = $0 }
            .animation(reduceMotion ? nil : RelayMotion.hover, value: isIconHovered)
            .programButtonCursor()
            .accessibilityLabel("Choose an icon for \(item.project?.name ?? "this project")")
            .notchHint("Choose icon")
            .background {
                SettingsDropdownPresenter(isPresented: $isPickingIcon, minWidth: ProgramProjectIconPicker.width) {
                    ProgramProjectIconPicker(
                        selection: iconStore.icon(for: path),
                        onSelect: { icon in
                            iconStore.setIcon(icon, for: path)
                            isPickingIcon = false
                        },
                        dismiss: { isPickingIcon = false }
                    )
                    .environment(\.colorScheme, .dark)
                }
            }
        }
    }

    /// Finder, centred in the row's trailing square. Work style belongs to
    /// each agent, on its card in Settings, not to a row.
    @ViewBuilder
    private var actions: some View {
        if let path = item.project?.path {
            ProgramIconButton(
                icon: .folder,
                help: "Open in Finder"
            ) {
                NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true))
                // The Workspace sits above Finder, so close it to reveal the window.
                onOpenInFinder()
            }
        }
    }
}

/// A grid of every bundled icon, for choosing a project's icon.
private struct ProgramProjectIconPicker: View {
    let selection: LucideIcon
    let onSelect: (LucideIcon) -> Void
    let dismiss: () -> Void
    @State private var hovered: LucideIcon?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let columnCount = 8
    private static let cellSize: CGFloat = 28
    private static let spacing: CGFloat = GraphicalTheme.spaceXXS
    private static let padding: CGFloat = GraphicalTheme.spaceXS
    static let width = CGFloat(columnCount) * cellSize + CGFloat(columnCount - 1) * spacing + padding * 2

    var body: some View {
        RelayFadingScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(Self.cellSize), spacing: Self.spacing), count: Self.columnCount),
                spacing: Self.spacing
            ) {
                ForEach(LucideIcon.allCases, id: \.self) { icon in
                    Button { onSelect(icon) } label: {
                        LucideImage(icon, size: 16)
                            .foregroundStyle(SettingsSurfaceColor.primaryText)
                            .frame(width: Self.cellSize, height: Self.cellSize)
                            .background(
                                icon == selection ? GraphicalTheme.neutral4
                                    : hovered == icon ? GraphicalTheme.neutral3 : .clear,
                                in: RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(SettingsLayout.systemFocusEffectDisabled)
                    .onHover { hovered = $0 ? icon : (hovered == icon ? nil : hovered) }
                    .accessibilityLabel(icon.rawValue.replacingOccurrences(of: "-", with: " "))
                    .accessibilityAddTraits(icon == selection ? .isSelected : [])
                }
            }
            .padding(Self.padding)
        }
        .frame(width: Self.width, height: 236)
        // The same floating glass as every other menu.
        .background(
            BoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius, floating: true)
                .graphicalShadow(.m)
        )
        .onExitCommand(perform: dismiss)
        .animation(reduceMotion ? nil : RelayMotion.hover, value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project icon")
    }
}

struct ProgramWorkColumnPanel: View {
    @Bindable var model: ProgramBoardViewModel
    let lane: ProgramBoardLane
    let showsProjectContext: Bool
    let theme: ParticleFieldRenderer.Theme?
    let canCreate: Bool
    let onCreate: () -> Void
    var onNoteOpen: (ProgramBoardNoteItem) -> Void = { _ in }
    let onDrop: (_ item: ProgramStatusItem, _ sourceLane: ProgramBoardLane, _ targetLane: ProgramBoardLane) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: ProgramBoardViewModel,
        lane: ProgramBoardLane,
        showsProjectContext: Bool,
        theme: ParticleFieldRenderer.Theme?,
        canCreate: Bool,
        onCreate: @escaping () -> Void,
        onNoteOpen: @escaping (ProgramBoardNoteItem) -> Void = { _ in },
        onDrop: @escaping (_ item: ProgramStatusItem, _ sourceLane: ProgramBoardLane, _ targetLane: ProgramBoardLane) -> Void
    ) {
        self.model = model
        self.lane = lane
        self.showsProjectContext = showsProjectContext
        self.theme = theme
        self.canCreate = canCreate
        self.onCreate = onCreate
        self.onNoteOpen = onNoteOpen
        self.onDrop = onDrop
    }

    private var items: [ProgramBoardWorkItem] {
        model.workItems(in: lane)
    }

    private var activeTarget: ProgramBoardDropTarget? {
        guard let target = model.dragTarget, target.lane == lane else {
            return nil
        }
        return target
    }

    private var scrollResetID: String {
        let scopeID = model.selectionScopeID
        return "\(lane.id)-\(scopeID)-tickets"
    }

    var body: some View {
        let laneItems = items
        VStack(alignment: .leading, spacing: ProgramBoardLayout.workSectionSpacing) {
            HStack(alignment: .center, spacing: 8) {
                Text(lane.title)
                    .font(AppTypography.font(.sectionHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if lane != .done, canCreate {
                    ProgramIconButton(
                        icon: .plus,
                        help: "Create new ticket",
                        size: ProgramBoardLayout.newTicketButtonSize,
                        action: onCreate
                    )
                    .transition(.relayElement)
                }
            }
            .padding(.horizontal, ProgramBoardLayout.headerHorizontalInset)
            .frame(height: ProgramBoardLayout.workHeaderHeight)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: canCreate)

            ProgramColumnTicketScrollView(resetID: scrollResetID, isEmpty: laneItems.isEmpty) {
                VStack(alignment: .leading, spacing: 0) {
                    ProgramDropIndicator(target: activeTarget)
                    if laneItems.isEmpty {
                        ProgramColumnEmpty(text: lane.emptyText)
                            .transition(.relayReplacing(.text))
                    } else {
                        VStack(alignment: .leading, spacing: ProgramBoardLayout.cardSpacing) {
                            ForEach(laneItems) { item in
                                switch item {
                                case .ticket(let ticket):
                                    DraggableProgramWorkCard(
                                        model: model,
                                        item: ticket,
                                        lane: lane,
                                        isFirst: item.id == laneItems.first?.id,
                                        isLast: item.id == laneItems.last?.id,
                                        isSelected: model.selectedTicketDetail?.id == ticket.id,
                                        showsProjectContext: showsProjectContext,
                                        onSelect: { model.selectTicket(ticket) },
                                        onDrop: onDrop
                                    )
                                    .transition(.programBoardLeaving(.element))
                                case .note(let note):
                                    ProgramNoteCard(
                                        item: note,
                                        isSelected: model.selectedNoteDetail?.item.id == note.id,
                                        onSelect: { onNoteOpen(note) }
                                    )
                                    .transition(.programBoardLeaving(.element))
                                }
                            }
                        }
                        .transition(.programBoardLeaving(.element, replacing: true))
                    }
                }
                // Reloads insert, remove, and reflow cards; drag updates run
                // with animations disabled so the preview is never chased.
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: laneItems)
                .background {
                    ProgramLaneLiveCardsMarker(liveItemIDs: Set(laneItems.compactMap(\.ticketItemID)))
                }
            }
            Spacer(minLength: 0)
        }
        .programColumnChrome(theme: theme)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ProgramColumnFramesKey.self,
                    value: [lane: proxy.frame(in: .named("programBoard"))]
                )
            }
        )
    }
}

private struct ProgramNoteCard: View {
    let item: ProgramBoardNoteItem
    let isSelected: Bool
    let onSelect: () -> Void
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
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(item.code)
                        .font(AppTypography.font(.metadata))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                    if let date = ProgramBoardDate.label(iso8601: item.card.createdAt) {
                        Text(date)
                            .font(AppTypography.font(.metadata))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                    }
                    Spacer(minLength: 0)
                }
                RelaySwap(item.title, style: .text, alignment: .leading) { title in
                    Text(title)
                        .font(AppTypography.font(.button))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(2)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ProgramBoardInteractiveBackground(
                    shape: .rounded(BoardDarkSurfaceStyle.nestedCardCornerRadius),
                    presentation: presentation,
                    disabled: false,
                    usesCardStyle: true
                )
            )
        }
        .buttonStyle(.graphicalPress)
        .animation(presentation.animation, value: presentation)
        .focusable()
        .focusEffectDisabled(true)
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .programButtonCursor(enabled: true)
        .notchHint("Open transcript")
        .accessibilityLabel("\(item.code), \(ProgramBoardDate.label(iso8601: item.card.createdAt) ?? ""), \(item.title)")
    }


}

struct ProgramColumnTicketScrollView<Content: View>: View {
    let resetID: AnyHashable?
    let isEmpty: Bool
    @ViewBuilder let content: Content

    init(resetID: AnyHashable? = nil, isEmpty: Bool = false, @ViewBuilder content: () -> Content) {
        self.resetID = resetID
        self.isEmpty = isEmpty
        self.content = content()
    }

    var body: some View {
        Group {
            if isEmpty {
                content
                    .padding(ProgramBoardLayout.workScrollContentInsets)
            } else {
                BoardOverlayScrollView(contentInsets: ProgramBoardLayout.workScrollContentInsets, resetID: resetID) {
                    content
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

private struct ProgramDropIndicator: View {
    let target: ProgramBoardDropTarget?

    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(indicatorColor)
            .frame(height: ProgramBoardLayout.dropIndicatorHeight)
            .padding(.horizontal, 4)
            .padding(.bottom, ProgramBoardLayout.dropIndicatorBottomPadding)
            .animation(.easeOut(duration: 0.10 * RelayMotion.durationScale), value: target)
    }

    private var indicatorColor: Color {
        guard let target else { return Color.clear }
        return target.isValid ? Color.white.opacity(0.55) : ProgramBoardStyle.red.opacity(0.75)
    }
}

private struct DraggableProgramWorkCard: View {
    @Bindable var model: ProgramBoardViewModel
    let item: ProgramStatusItem
    let lane: ProgramBoardLane
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool
    let showsProjectContext: Bool
    let onSelect: () -> Void
    let onDrop: (_ item: ProgramStatusItem, _ sourceLane: ProgramBoardLane, _ targetLane: ProgramBoardLane) -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Held by the pointer, or let go and still travelling to its place.
    private var isBeingDragged: Bool {
        model.dragItemID == item.id || model.dragPreview?.item.id == item.id
    }

    private var canDrag: Bool {
        item.isProgramBoardDraggable
    }

    var body: some View {
        ProgramWorkCard(
            item: item,
            isSelected: isSelected,
            showsProjectContext: showsProjectContext,
            isDraggingSource: isBeingDragged,
            isHovered: isHovered,
            onSelect: onSelect
        )
            .opacity(isBeingDragged ? 0.25 : 1.0)
            .contentShape(Rectangle())
            .overlay(
                ProgramWorkCardDragEventLayer(
                    interactionID: "\(model.selectionScopeID)|\(lane.id)|\(item.id)",
                    workItemID: item.id,
                    canDrag: canDrag,
                    scrollBoundary: scrollBoundary,
                    onHoverChange: { isHovered = $0 },
                    onSelect: onSelect,
                    windowLocationToBoardLocation: { location in
                        model.boardLocation(fromWindowLocation: location)
                    },
                    onChanged: { location, startLocation, cardCenterOffset in
                        updateDrag(
                            location: location,
                            startLocation: startLocation,
                            cardCenterOffset: cardCenterOffset
                        )
                    },
                    onEnded: endDrag,
                    onCancelled: cancelDrag
                )
            )
            // RR-622: the pointer layer above takes every click, so the card
            // is a button to the keyboard and to VoiceOver in its own right.
            .focusable(interactions: .activate)
            .focusEffectDisabled(true)
            .keyboardFocusRing(
                RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius)
            )
            .onKeyPress(.return) { onSelect(); return .handled }
            .onKeyPress(.space) { onSelect(); return .handled }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.programCardAccessibilityLabel)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onSelect)
            .notchHint("Open ticket details")
    }

    private var scrollBoundary: BoardOverlayScrollBoundary? {
        guard isFirst || isLast else { return nil }
        return BoardOverlayScrollBoundary(
            topInset: isFirst
                ? ProgramBoardLayout.workScrollContentInsets.top
                    + ProgramBoardLayout.dropIndicatorHeight
                    + ProgramBoardLayout.dropIndicatorBottomPadding
                : nil,
            bottomInset: isLast ? ProgramBoardLayout.workScrollContentInsets.bottom : nil
        )
    }

    private func updateDrag(
        location: CGPoint,
        startLocation: CGPoint,
        cardCenterOffset: CGSize
    ) {
        guard canDrag else { return }
        let target = model.dropTarget(
            at: location,
            for: item,
            sourceLane: lane
        )
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            // A card still settling from the last drag gives way to this one.
            if model.dragItemID == nil {
                model.beginDrag(
                    item: item,
                    sourceLane: lane,
                    location: location,
                    startLocation: startLocation,
                    cardCenterOffset: cardCenterOffset,
                    target: target
                )
            } else {
                model.updateDrag(location: location, target: target)
            }
        }
    }

    private func endDrag() {
        guard model.dragItemID == item.id else { return }
        if canDrag, let target = model.dragTarget, target.isValid {
            onDrop(item, lane, target.lane)
            releaseDrag(into: target.lane)
        } else {
            releaseDrag(into: nil)
        }
    }

    private func cancelDrag() {
        guard model.dragItemID == item.id else { return }
        releaseDrag(into: nil)
    }

    /// RR-622: the released card travels to its place in `lane`, or with no
    /// lane back to where the drag began, instead of blinking there.
    private func releaseDrag(into lane: ProgramBoardLane?) {
        let itemID = item.id
        let model = model
        var transaction = Transaction()
        transaction.disablesAnimations = true
        guard !reduceMotion else {
            withTransaction(transaction) {
                model.endDrag()
            }
            return
        }
        withTransaction(transaction) {
            model.releaseDrag()
        }
        // The lane lays the dropped card out over the next frames; its place
        // is only known then. A card that never mounts, in a lane scrolled
        // away from it, goes from where it was released.
        func settle(attemptsLeft: Int) {
            // A drag begun meanwhile has taken the preview over.
            guard model.dragItemID == nil,
                  let released = model.dragPreview,
                  released.item.id == itemID, !released.isSettling else { return }
            var destination: CGPoint?
            if let lane {
                destination = model.settledCardCenter(itemID: itemID, lane: lane)
                guard destination != nil else {
                    if attemptsLeft > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
                            settle(attemptsLeft: attemptsLeft - 1)
                        }
                    } else {
                        model.endDrag()
                    }
                    return
                }
            }
            withAnimation(RelayMotion.changeCurve.animation(duration: ProgramBoardViewModel.dragSettleDuration)) {
                model.settleDrag(to: destination)
            }
        }
        DispatchQueue.main.async { settle(attemptsLeft: 4) }
    }

}

private struct ProgramWorkCardDragEventLayer: NSViewRepresentable {
    let interactionID: String
    let workItemID: String
    let canDrag: Bool
    let scrollBoundary: BoardOverlayScrollBoundary?
    let onHoverChange: (Bool) -> Void
    let onSelect: () -> Void
    let windowLocationToBoardLocation: (CGPoint) -> CGPoint?
    let onChanged: (
        _ location: CGPoint,
        _ startLocation: CGPoint,
        _ cardCenterOffset: CGSize
    ) -> Void
    let onEnded: () -> Void
    let onCancelled: () -> Void

    func makeNSView(context: Context) -> ProgramWorkCardDragEventView {
        ProgramWorkCardDragEventView()
    }

    func updateNSView(_ nsView: ProgramWorkCardDragEventView, context: Context) {
        nsView.interactionID = interactionID
        nsView.boardOverlayScrollBoundary = scrollBoundary
        nsView.onHoverChange = onHoverChange
        nsView.onSelect = onSelect
        nsView.windowLocationToBoardLocation = windowLocationToBoardLocation
        nsView.onChanged = onChanged
        nsView.onEnded = onEnded
        nsView.onCancelled = onCancelled
        nsView.canDrag = canDrag
        nsView.workItemID = workItemID
        nsView.refreshMountedWorkCardRegistration()
        nsView.schedulePointerReconciliation()
    }
}

/// Marks the cards a reload removed from a lane as leaving. SwiftUI keeps a
/// removed card mounted, with its last inputs, while its exit transition
/// plays, so without this its event view would keep claiming the pointer
/// from the card that replaces it.
private struct ProgramLaneLiveCardsMarker: NSViewRepresentable {
    let liveItemIDs: Set<String>

    func makeNSView(context: Context) -> ProgramLaneLiveCardsView {
        ProgramLaneLiveCardsView()
    }

    func updateNSView(_ nsView: ProgramLaneLiveCardsView, context: Context) {
        nsView.update(liveItemIDs: liveItemIDs)
    }
}

final class ProgramLaneLiveCardsView: NSView {
    private var liveItemIDs: Set<String>?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func update(liveItemIDs: Set<String>) {
        guard liveItemIDs != self.liveItemIDs else { return }
        self.liveItemIDs = liveItemIDs
        guard let container = boardOverlayScrollContainerAncestor else { return }
        Self.markLeavingCards(in: container, liveItemIDs: liveItemIDs)
    }

    private static func markLeavingCards(in view: NSView, liveItemIDs: Set<String>) {
        for subview in view.subviews {
            if let card = subview as? ProgramWorkCardDragEventView {
                if !card.workItemID.isEmpty, !liveItemIDs.contains(card.workItemID) {
                    card.isLeaving = true
                }
            } else {
                markLeavingCards(in: subview, liveItemIDs: liveItemIDs)
            }
        }
    }
}

private extension ProgramBoardWorkItem {
    var ticketItemID: String? {
        if case .ticket(let item) = self { return item.id }
        return nil
    }
}

enum ProgramWorkCardCursorPresentation: Equatable {
    case arrow
    case openHand
    case closedHand

    static func resolve(canDrag: Bool, isDragging: Bool) -> Self {
        guard canDrag else { return .arrow }
        return isDragging ? .closedHand : .openHand
    }

    var cursor: NSCursor {
        switch self {
        case .arrow:
            return .arrow
        case .openHand:
            return .openHand
        case .closedHand:
            return .closedHand
        }
    }
}

final class ProgramWorkCardDragEventView: NSView, BoardOverlayScrollBoundaryProviding {
    static let dragThreshold: CGFloat = 5

    var interactionID = "" {
        didSet {
            guard interactionID != oldValue else { return }
            cancelPointerInteraction()
        }
    }
    var canDrag = false {
        didSet {
            guard canDrag != oldValue else { return }
            if !canDrag, isDragActive {
                cancelDrag()
            }
            refreshCursorPresentation()
        }
    }
    var workItemID = ""
    /// Set while the card plays its exit transition. A leaving card leaves the
    /// scroll container's hit index so the card replacing it owns the pointer.
    var isLeaving = false {
        didSet {
            guard isLeaving, !oldValue else { return }
            cancelPointerInteraction()
            registeredScrollContainer?.unregisterMountedWorkCard(self)
            registeredScrollContainer = nil
        }
    }
    var boardOverlayScrollBoundary: BoardOverlayScrollBoundary?
    var onHoverChange: (Bool) -> Void = { _ in }
    var onSelect: () -> Void = {}
    var windowLocationToBoardLocation: (CGPoint) -> CGPoint? = { _ in nil }
    var onChanged: (
        _ location: CGPoint,
        _ startLocation: CGPoint,
        _ cardCenterOffset: CGSize
    ) -> Void = { _, _, _ in }
    var onEnded: () -> Void = {}
    var onCancelled: () -> Void = {}

    private(set) var isPointerInside = false
    private(set) var isDragActive = false
    var pointerLocationOverride: CGPoint?

    private var mouseDownLocation: CGPoint?
    private var mouseDownCardCenterOffset: CGSize?
    private weak var registeredScrollContainer: BoardOverlayScrollContainer?
    private var pointerReconciliationScheduled = false

    override var isFlipped: Bool { true }

    deinit {
        registeredScrollContainer?.unregisterMountedWorkCard(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the superview's coordinates, not this view's.
        guard !isLeaving else { return nil }
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseEntered(with event: NSEvent) {
        if let registeredScrollContainer {
            registeredScrollContainer.reconcileMountedPointer(
                atWindowLocation: event.locationInWindow
            )
            return
        }
        setPointerInside(true)
    }

    override func mouseExited(with event: NSEvent) {
        if let registeredScrollContainer {
            registeredScrollContainer.reconcileMountedPointer(
                atWindowLocation: event.locationInWindow
            )
            return
        }
        setPointerInside(false)
    }

    override func mouseMoved(with event: NSEvent) {
        if let registeredScrollContainer {
            registeredScrollContainer.routeMountedPointer(
                to: self,
                atWindowLocation: event.locationInWindow
            )
            return
        }
        reconcilePointerContainment(atWindowLocation: event.locationInWindow)
    }

    override func cursorUpdate(with event: NSEvent) {
        cursorPresentation.cursor.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursorPresentation.cursor)
    }

    override func layout() {
        super.layout()
        refreshMountedWorkCardRegistration()
        schedulePointerReconciliation()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            registeredScrollContainer?.unregisterMountedWorkCard(self)
            registeredScrollContainer = nil
            cancelPointerInteraction()
        } else {
            refreshMountedWorkCardRegistration()
            schedulePointerReconciliation()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            registeredScrollContainer?.unregisterMountedWorkCard(self)
            registeredScrollContainer = nil
            cancelPointerInteraction()
        } else {
            refreshMountedWorkCardRegistration()
            schedulePointerReconciliation()
        }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = boardLocation(for: event)
        mouseDownCardCenterOffset = mouseDownLocation.flatMap { startLocation in
            let centerInWindow = convert(
                CGPoint(x: bounds.midX, y: bounds.midY),
                to: nil
            )
            return windowLocationToBoardLocation(centerInWindow).map { center in
                CGSize(
                    width: center.x - startLocation.x,
                    height: center.y - startLocation.y
                )
            }
        }
        isDragActive = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard canDrag,
              let startLocation = mouseDownLocation,
              let cardCenterOffset = mouseDownCardCenterOffset,
              let location = boardLocation(for: event) else {
            return
        }
        guard isDragActive || hypot(location.x - startLocation.x, location.y - startLocation.y) >= Self.dragThreshold else {
            return
        }
        if !isDragActive {
            isDragActive = true
            refreshCursorPresentation()
        }
        NSCursor.closedHand.set()
        onChanged(location, startLocation, cardCenterOffset)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragActive {
            finishDrag()
        } else {
            onSelect()
            mouseDownLocation = nil
            mouseDownCardCenterOffset = nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        cancelPointerInteraction()
    }

    func reconcilePointerContainment(atWindowLocation location: CGPoint? = nil) {
        if let registeredScrollContainer {
            registeredScrollContainer.reconcileMountedPointer(
                atWindowLocation: location ?? pointerLocationOverride
            )
            return
        }
        guard let window, let contentView = window.contentView else {
            setPointerInside(false)
            return
        }
        let pointerLocation = location ?? pointerLocationOverride ?? window.mouseLocationOutsideOfEventStream
        let contentLocation = contentView.convert(pointerLocation, from: nil)
        var hitView = contentView.hitTest(contentLocation)
        while let candidate = hitView {
            if candidate === self {
                setPointerInside(true)
                return
            }
            hitView = candidate.superview
        }
        setPointerInside(false)
    }

    func schedulePointerReconciliation() {
        if let registeredScrollContainer {
            registeredScrollContainer.schedulePointerReconciliation()
            return
        }
        guard !pointerReconciliationScheduled else { return }
        pointerReconciliationScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pointerReconciliationScheduled = false
            self.reconcilePointerContainment()
        }
    }

    var cursorPresentation: ProgramWorkCardCursorPresentation {
        ProgramWorkCardCursorPresentation.resolve(
            canDrag: canDrag,
            isDragging: isDragActive
        )
    }

    private func setPointerInside(_ isInside: Bool) {
        guard isPointerInside != isInside else { return }
        isPointerInside = isInside
        let hoverChange = onHoverChange
        DispatchQueue.main.async {
            hoverChange(isInside)
        }
        if isInside {
            refreshCursorPresentation()
        } else {
            window?.invalidateCursorRects(for: self)
        }
    }

    private func refreshCursorPresentation() {
        window?.invalidateCursorRects(for: self)
        guard isPointerInside || isDragActive else { return }
        cursorPresentation.cursor.set()
    }

    private func finishDrag() {
        guard isDragActive else { return }
        let onEnded = onEnded
        resetDragState()
        onEnded()
    }

    private func cancelDrag() {
        guard isDragActive else { return }
        let onCancelled = onCancelled
        resetDragState()
        onCancelled()
    }

    private func resetDragState() {
        mouseDownLocation = nil
        mouseDownCardCenterOffset = nil
        isDragActive = false
        if isPointerInside {
            refreshCursorPresentation()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func cancelPointerInteraction() {
        let ownedCursor = isPointerInside || isDragActive
        cancelDrag()
        mouseDownLocation = nil
        mouseDownCardCenterOffset = nil
        setPointerInside(false)
        window?.invalidateCursorRects(for: self)
        if ownedCursor {
            NSCursor.arrow.set()
        }
    }

    private func boardLocation(for event: NSEvent) -> CGPoint? {
        windowLocationToBoardLocation(event.locationInWindow)
    }

    func setMountedPointerInside(_ isInside: Bool) {
        setPointerInside(isInside)
    }

    func refreshMountedWorkCardRegistration() {
        guard !isLeaving else { return }
        let container = boardOverlayScrollContainerAncestor
        if registeredScrollContainer !== container {
            registeredScrollContainer?.unregisterMountedWorkCard(self)
            registeredScrollContainer = container
        }
        container?.registerMountedWorkCard(self)
    }
}

private struct ProgramWorkCard: View {
    let item: ProgramStatusItem
    let isSelected: Bool
    let showsProjectContext: Bool
    let isDraggingSource: Bool
    let isHovered: Bool
    let onSelect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presentation: ProgramBoardInteractionPresentation {
        ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isSelected: isSelected,
            isHovered: isHovered,
            isDraggingSource: isDraggingSource,
            reduceMotion: reduceMotion
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 7) {
                Text(metadataLine)
                    .font(AppTypography.font(.metadata))
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)

                if let issue = item.programCardIssue {
                    ProgramIssuePill(issue: issue)
                        .transition(.relayElement)
                }
            }
            .frame(minHeight: ProgramIssuePill.height)

            Text(title)
                .font(AppTypography.font(.button))
                .foregroundStyle(ProgramBoardStyle.primaryText)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)

            if let activityLine {
                RelaySwap(activityLine, style: .text, alignment: .leading) { activityLine in
                    Text(activityLine)
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityLabel("Agent activity: \(activityLine)")
                }
                .transition(.relayText)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ProgramBoardInteractiveBackground(
                shape: .rounded(BoardDarkSurfaceStyle.columnCornerRadius),
                presentation: presentation,
                disabled: false,
                usesCardStyle: true
            )
        )
        .animation(presentation.animation, value: presentation)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private var projectName: String {
        cleaned(item.project?.name) ?? "Unknown project"
    }

    private var ticketID: String {
        cleaned(item.ticketID) ?? "No ticket"
    }

    private var metadataLine: String {
        item.programCardMetadataParts.joined(separator: "  ")
    }

    private var title: String {
        cleaned(item.title) ?? "Untitled work"
    }

    private var activityLine: String? {
        item.programAgentActivityLine
    }

    private func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// RR-639: the open note's actions (Figma 02), in order: Copy note, Copy
/// transcript and Delete, then Stop and Resume only while it is being captured.
enum ProgramNoteAction: Equatable {
    case copyNote
    case copyTranscript
    case delete
    case stop
    case resume

    static func actions(showsStop: Bool, showsResume: Bool) -> [ProgramNoteAction] {
        [.copyNote, .copyTranscript, .delete] + (showsStop ? [.stop] : []) + (showsResume ? [.resume] : [])
    }

    /// Stop while this note is the capture in progress, as before RR-639.
    static func showsStop(isCurrentCapture: Bool, phase: MeetingNoteCoordinatorPhase) -> Bool {
        isCurrentCapture && phase.ownsForeground && phase != .cancelling
    }

    /// Resume while this note's recovered capture is paused, as before RR-639.
    static func showsResume(hasRecoveryOffer: Bool, isCurrentCapture: Bool, phase: MeetingNoteCoordinatorPhase) -> Bool {
        hasRecoveryOffer && isCurrentCapture && phase == .paused
    }
}

/// RR-639: the open note's card over the Notetaker's right panel (Figma 02).
enum ProgramNoteCardStyle {
    /// From the panel's edges, which show round the card.
    static let inset: CGFloat = 8
    static let cornerRadius: CGFloat = 14
    static let fill = Color(.sRGB, red: 0x13 / 255, green: 0x16 / 255, blue: 0x19 / 255)
    static let borderOpacity: Double = 0.08
    /// The close X sits this far in from the card's top-right corner.
    static let closeInset: CGFloat = 12
    static let padding: CGFloat = 20
    /// The header (meta line, title and summary) takes at most this share of
    /// the card's height; a longer summary scrolls inside it.
    static let headerShare: CGFloat = 0.4
    /// About the meta line and a one-line title, above the summary.
    static let titleBlockHeight: CGFloat = 56

    /// The tallest the summary may be in a card `cardHeight` tall.
    static func summaryMaxHeight(cardHeight: CGFloat) -> CGFloat {
        max(60, cardHeight * headerShare - titleBlockHeight)
    }

    /// "N19 · 25 Sep 2026": the note's id and the day it was taken.
    static func meta(code: String, createdAt: String) -> String {
        [code, ProgramBoardDate.label(iso8601: createdAt)].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct ProgramNoteDetailPanel: View {
    let detail: ProgramBoardNoteDetail
    let chat: NoteChatModel
    let dictation: AgentChatModel?
    let captureSnapshot: MeetingNoteCoordinatorSnapshot
    let onClose: () -> Void
    let onStop: () -> Void
    let onDelete: () -> Void
    let recoveryOffer: MeetingNoteRecoveryOffer?
    let recoveryInFlight: Bool
    let recoveryErrorMessage: String?
    let onRecover: (MeetingNoteRecoveryResolution, STTModel?) -> Void
    let onResume: () -> Void
    @State private var chosenTranscriptionModel: STTModel?
    /// The whole summary's height, which its scroll box takes up to its limit.
    @State private var summaryHeight: CGFloat = 0

    /// Replay waits for an explicit model when the tail has no reproducible one.
    private var awaitsTranscriptionModel: Bool {
        recoveryOffer?.requiresTranscriptionModelChoice == true && chosenTranscriptionModel == nil
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isCurrentCapture: Bool {
        guard captureSnapshot.noteID == (detail.item.card.legacyRecovery?.noteID ?? detail.item.card.noteID),
              let project = captureSnapshot.project else { return false }
        return ProgramBoardProjectPath.matches(project.repositoryPath, detail.item.card.legacyRecovery?.repositoryPath ?? detail.item.projectPath)
    }

    private var showsStop: Bool {
        ProgramNoteAction.showsStop(isCurrentCapture: isCurrentCapture, phase: captureSnapshot.phase)
    }

    private var showsResume: Bool {
        ProgramNoteAction.showsResume(hasRecoveryOffer: recoveryOffer != nil, isCurrentCapture: isCurrentCapture,
                                      phase: captureSnapshot.phase)
    }

    var body: some View {
        GeometryReader { geometry in
            content(cardHeight: geometry.size.height)
                .padding(ProgramNoteCardStyle.padding)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .background(
            RoundedRectangle(cornerRadius: ProgramNoteCardStyle.cornerRadius, style: .continuous)
                .fill(ProgramNoteCardStyle.fill)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ProgramNoteCardStyle.cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(ProgramNoteCardStyle.borderOpacity), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .overlay(alignment: .topTrailing) {
            ProgramIconButton(icon: .x, help: "Close note", action: onClose)
                .padding(ProgramNoteCardStyle.closeInset)
        }
    }

    private func content(cardHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(cardHeight: cardHeight)
            actions

            if let status = detail.item.card.metadata?.statusLabel {
                RelaySwap(status, style: .text, alignment: .leading) { status in
                    Text(status)
                        .font(AppTypography.font(.supporting))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                .transition(.relayElement)
            }

            if let errorMessage = captureErrorMessage {
                ProgramDetailNotice(message: errorMessage)
                    .transition(.relayReplacing(.element))
            }
            if recoveryOffer != nil, !isCurrentCapture {
                ProgramDetailNotice(
                    message: "Interrupted recording found. Recovery uses the original note and project and stays paused until you choose Resume."
                )
                .transition(.relayReplacing(.element))
                if recoveryOffer?.requiresTranscriptionModelChoice == true {
                    ProgramDetailNotice(
                        message: "This recording's unsaved audio has no model this version can reproduce. Choose one to transcribe it; saved text is kept as is."
                    )
                    .transition(.relayReplacing(.element))
                }
            }
            if let recoveryErrorMessage {
                ProgramDetailNotice(message: recoveryErrorMessage)
                    .transition(.relayElement)
            }
            if let errorMessage = detail.errorMessage {
                ProgramDetailNotice(message: errorMessage)
                    .transition(.relayElement)
            }

            Rectangle()
                .fill(Color.white.opacity(ProgramNoteCardStyle.borderOpacity))
                .frame(height: 1)

            // RR-604: while the note opens, a skeleton of its chat stands in.
            ZStack {
                if detail.isLoading {
                    SkeletonLoader(layout: .chat, label: "Opening note")
                        .transition(.dotDisintegrateReplacing)
                } else {
                    NoteChatPanel(
                        chat: chat,
                        scope: .note(noteID: detail.item.card.noteID, projectPath: detail.item.projectPath),
                        placeholder: "Ask about this note",
                        hintIcon: .messageCircle,
                        hintTitle: "Ask about this note",
                        hintDetail: "Answers draw on its summary and transcript.",
                        workingText: "Reading this note…",
                        dictation: dictation
                    )
                    .transition(.relayAfterDots(.surface))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: motionState)
    }

    /// The meta line, the title and the whole summary. A summary too long for
    /// the header's share of the card scrolls inside it.
    private func header(cardHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ProgramNoteCardStyle.meta(code: detail.item.code, createdAt: detail.item.card.createdAt))
                .font(AppTypography.monospacedFont(size: 12, weight: .regular))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .lineLimit(1)
            RelaySwap(detail.item.title, style: .text, alignment: .leading) { title in
                Text(title)
                    .font(AppTypography.font(.screenTitle))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary = detail.item.card.metadata?.summary {
                RelaySwap(summary, style: .text, alignment: .leading) { summary in
                    ScrollView {
                        summaryText(summary)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { summaryHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // As tall as the summary, up to the header's share of the card.
                    .frame(height: min(summaryHeight, ProgramNoteCardStyle.summaryMaxHeight(cardHeight: cardHeight)))
                }
                .transition(.relayElement)
            }
        }
        // Clear of the close X.
        .padding(.trailing, 40)
    }

    private func summaryText(_ summary: String) -> some View {
        Text(summary)
            .font(AppTypography.font(.label))
            .foregroundStyle(ProgramBoardStyle.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private var actions: some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(ProgramNoteAction.actions(showsStop: showsStop, showsResume: showsResume), id: \.self) { action in
                actionButton(action)
            }
            if let recoveryOffer, !isCurrentCapture, recoveryOffer.phase == .cancelling {
                ProgramDetailActionButton(
                    icon: .circleX, title: "Retry cancellation",
                    disabled: recoveryInFlight,
                    help: "Discard note",
                    destructive: true
                ) {
                    onRecover(.discardIncompleteTail, nil)
                }
                .transition(.relayReplacing(.element))
            }
            if let recoveryOffer, !isCurrentCapture, recoveryOffer.phase != .cancelling {
                if recoveryOffer.requiresTranscriptionModelChoice {
                    SettingsMenuPicker(
                        "Transcription model",
                        selection: $chosenTranscriptionModel,
                        options: [("Choose model", nil)]
                            + recoveryOffer.transcriptionModelChoices.map { ($0.displayName, Optional($0)) }
                    )
                    .frame(width: 200)
                    .disabled(recoveryInFlight)
                    .notchHint("Choose transcription model")
                    .transition(.relayReplacing(.element))
                }
                ProgramDetailActionButton(
                    icon: .pause,
                    title: "Recover paused",
                    disabled: recoveryInFlight || awaitsTranscriptionModel,
                    help: "Replay tail"
                ) {
                    onRecover(.recoverPaused, chosenTranscriptionModel)
                }
                .transition(.relayReplacing(.element))
                ProgramDetailActionButton(
                    icon: .check,
                    title: "Finalize",
                    disabled: recoveryInFlight || awaitsTranscriptionModel,
                    help: "Replay and finish"
                ) {
                    onRecover(.finalize, chosenTranscriptionModel)
                }
                .transition(.relayReplacing(.element))
                ProgramDetailActionButton(
                    icon: .trash,
                    title: "Discard tail",
                    disabled: recoveryInFlight,
                    help: "Finish without replay"
                ) {
                    onRecover(.discardIncompleteTail, nil)
                }
                .transition(.relayReplacing(.element))
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: ProgramNoteAction) -> some View {
        switch action {
        case .copyNote:
            ProgramCopyActionButton(
                icon: .copy, title: "Copy note",
                disabled: !detail.canCopyNote,
                help: "Copy Markdown"
            ) {
                detail.copyNote()
            }
        case .copyTranscript:
            ProgramCopyActionButton(
                icon: .fileText, title: "Copy transcript",
                disabled: !detail.canCopyTranscript,
                help: detail.canCopyTranscript ? "Copy transcript text" : "No transcript yet"
            ) {
                detail.copyTranscript()
            }
        case .delete:
            ConfirmDeleteButton(
                disabled: detail.isLoading || detail.item.card.recordingState != .completed || showsStop || recoveryInFlight,
                help: detail.item.card.recordingState == .completed ? "Delete note" : "Stop before deleting",
                action: onDelete
            )
        case .stop:
            ProgramDetailActionButton(
                icon: .square,
                title: "Stop",
                disabled: false,
                help: "Stop and save"
            ) {
                onStop()
            }
            .transition(.relayReplacing(.element))
        case .resume:
            ProgramDetailActionButton(
                icon: .play,
                title: "Resume",
                disabled: recoveryInFlight,
                help: "Resume capture"
            ) {
                onResume()
            }
            .transition(.relayReplacing(.element))
        }
    }

    /// Everything that inserts or removes a control, notice or the summary above the chat.
    private var motionState: [AnyHashable] {
        [
            showsStop,
            recoveryOffer != nil,
            isCurrentCapture,
            captureSnapshot.phase,
            detail.item.isArchived,
            detail.item.card.metadata?.statusLabel,
            captureErrorMessage,
            recoveryErrorMessage,
            detail.errorMessage,
            detail.isLoading,
            detail.item.card.metadata?.summary != nil,
        ]
    }
    private var captureErrorMessage: String? {
        guard isCurrentCapture, let message = captureSnapshot.errorMessage else { return nil }
        if captureSnapshot.phase == .recording || captureSnapshot.phase == .paused {
            return "The latest transcript hasn't saved yet. Recording continues and saving retries automatically."
        }
        let normalized = message.lowercased()
        if normalized.contains("permission") || normalized.contains("microphone") {
            return "Microphone or computer-audio access is unavailable. Check permissions, then try again."
        }
        if normalized.contains("model") {
            return "The transcription model could not start. Check the model download, then try again."
        }
        if normalized.contains("save") || normalized.contains("disk") {
            return "This note could not be saved locally. Free space or restore project access, then press Stop again."
        }
        return "Recording could not continue. Press Stop to preserve any recoverable transcript."
    }
}

/// RR-595: an open note's full text, over the Workspace as a ticket's
/// details are, so the note pane keeps one scroll view.
private struct ProgramNoteBodyPanel: View {
    let detail: ProgramBoardNoteDetail
    let theme: ParticleFieldRenderer.Theme?
    let onClose: () -> Void
    var panelSize: CGSize? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(detail.item.code)
                        .font(AppTypography.monospacedFont(size: 12, weight: .semibold))
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                        .lineLimit(1)
                    Text(detail.item.title)
                        .font(AppTypography.font(.screenTitle))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                ProgramIconButton(icon: .x, help: "Close note", action: onClose)
            }

            BoardOverlayScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let summary = detail.item.card.metadata?.summary, !summary.isEmpty {
                        ProgramDetailSection(title: "Summary", text: summary)
                    }
                    ProgramDetailSection(
                        title: "Transcript",
                        text: detail.transcript.flatMap { $0.isEmpty ? nil : $0 } ?? "No transcript yet."
                    )
                }
            }
        }
        .programTicketPanelChrome(theme: theme, size: panelSize)
    }
}

struct ProgramTicketDetailPanel: View {
    let detail: ProgramTicketDetail
    let theme: ParticleFieldRenderer.Theme?
    let onClose: () -> Void
    let onEdit: () -> Void
    let onDelete: (ProgramBoardDeleteRequest) -> Void
    let onSpikeFollowup: () -> Void
    var panelSize: CGSize? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(detail.identity?.ticketID ?? "No ticket")
                            .font(AppTypography.monospacedFont(size: 12, weight: .semibold))
                            .foregroundStyle(ProgramBoardStyle.secondaryText)
                            .lineLimit(1)
                        if detail.item.isAwaitingMerge {
                            ProgramInlineBadge(label: "Awaiting review")
                                .transition(.relayElement)
                        }
                        if detail.item.isIntegrationBlocked {
                            ProgramInlineBadge(label: "Integration blocked")
                                .transition(.relayElement)
                        }
                        if detail.item.isVerificationBlocked {
                            ProgramInlineBadge(label: "Verification blocked")
                                .transition(.relayElement)
                        }
                    }
                    RelaySwap(detail.title, style: .text, alignment: .leading) { title in
                        Text(title)
                            .font(AppTypography.font(.screenTitle))
                            .foregroundStyle(ProgramBoardStyle.primaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                ProgramIconButton(icon: .x, help: "Close details", action: onClose)
            }

            HStack(alignment: .center, spacing: 8) {
                if detail.item.showsProgramBoardEditButton {
                    ProgramEditCapsuleButton(
                        presentation: ProgramEditButtonPresentation.resolve(
                            isEnabled: detail.ticket != nil,
                            help: detail.ticket == nil ? "Ticket unavailable" : "Edit child ticket"
                        )
                    ) {
                        onEdit()
                    }
                    .transition(.relayElement)
                }
                ConfirmDeleteButton(
                    disabled: deleteRequest == nil,
                    help: deleteRequest == nil ? "Ticket unavailable" : "Delete child ticket"
                ) {
                    if let deleteRequest {
                        onDelete(deleteRequest)
                    }
                }
                ProgramDetailActionButton(
                    icon: .folder,
                    title: "Reveal in Finder",
                    disabled: detail.ticket == nil,
                    help: detail.ticket == nil ? "Ticket unavailable" : "Reveal ticket file"
                ) {
                    revealTicket()
                }
                if canProposeSpikeFollowups {
                    ProgramDetailActionButton(
                        icon: .gitBranch,
                        title: "Follow-ups",
                        disabled: false,
                        help: "Propose follow-ups"
                    ) {
                        onSpikeFollowup()
                    }
                    .transition(.relayElement)
                }
            }

            if let unavailableMessage = detail.unavailableMessage {
                ProgramDetailNotice(message: unavailableMessage)
                    .transition(.relayElement)
            }

            BoardOverlayScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ProgramDetailMetadata(rows: detail.metadataRows)
                    ProgramDetailSection(
                        title: "Description",
                        text: detail.description ?? "No description in the ticket file."
                    )
                    ProgramDetailSection(
                        title: "Acceptance criteria",
                        text: detail.acceptanceCriteria ?? "No acceptance criteria in the ticket file."
                    )
                    if let spikeReport = detail.spikeReport {
                        ProgramDetailSection(title: "Spike report", text: spikeReport)
                            .transition(.relayElement)
                    }
                    if !detail.imageAttachments.isEmpty {
                        ProgramTicketImageSection(attachments: detail.imageAttachments)
                            .transition(.relayElement)
                    }
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: detail)
                .overlay(alignment: .topLeading) {
                    ProgramTicketDetailTopBoundaryMarker()
                        .frame(width: 1, height: 1)
                }
                .overlay(alignment: .bottomLeading) {
                    ProgramTicketDetailBottomBoundaryMarker()
                        .frame(width: 1, height: 1)
                }
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: detail)
        .programTicketPanelChrome(theme: theme, size: panelSize)
    }

    private var deleteRequest: ProgramBoardDeleteRequest? {
        guard let identity = detail.identity,
              detail.ticket != nil else {
            return nil
        }
        return ProgramBoardDeleteRequest(
            repoPath: identity.projectPath,
            ticketID: identity.ticketID
        )
    }

    private var canProposeSpikeFollowups: Bool {
        ProgramSpikeFollowupActionPresentation.resolve(
            executionMode: detail.ticket?.executionMode,
            status: detail.ticket?.status,
            runID: detail.ticket?.runId,
            spikeReport: detail.spikeReport
        ).isVisible
    }

    private func revealTicket() {
        guard let ticketPath = detail.ticketPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: ticketPath)])
    }
}

private struct ProgramTicketPanelChrome: ViewModifier {
    let theme: ParticleFieldRenderer.Theme?
    let size: CGSize?

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ProgramTicketPanelStyle.horizontalPadding)
            .padding(.vertical, ProgramTicketPanelStyle.verticalPadding)
            .frame(
                width: size?.width ?? ProgramTicketPanelStyle.width,
                height: size?.height ?? ProgramTicketPanelStyle.height,
                alignment: .topLeading
            )
            .background(
                BoardDarkSurfaceBackground(
                    cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius,
                    floating: true
                )
                // The ticket panels are the kit's dialog: the large shadow.
                .graphicalShadow(.l)
            )
            .overlay {
                ProgramTicketPanelBoundsMarker()
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { }
    }
}

final class ProgramTicketPanelBoundsView: NSView {}
final class ProgramTicketDetailTopBoundaryView: NSView, BoardOverlayScrollBoundaryProviding {
    let boardOverlayScrollBoundary: BoardOverlayScrollBoundary? = BoardOverlayScrollBoundary(
        topInset: BoardOverlayScrollContentInsets.standard.top,
        bottomInset: nil
    )
}

final class ProgramTicketDetailBottomBoundaryView: NSView, BoardOverlayScrollBoundaryProviding {
    let boardOverlayScrollBoundary: BoardOverlayScrollBoundary? = BoardOverlayScrollBoundary(
        topInset: nil,
        bottomInset: BoardOverlayScrollContentInsets.standard.bottom
    )
}

private struct ProgramTicketPanelBoundsMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> ProgramTicketPanelBoundsView {
        ProgramTicketPanelBoundsView()
    }

    func updateNSView(_ nsView: ProgramTicketPanelBoundsView, context: Context) {}
}

private struct ProgramTicketDetailTopBoundaryMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> ProgramTicketDetailTopBoundaryView {
        ProgramTicketDetailTopBoundaryView()
    }

    func updateNSView(_ nsView: ProgramTicketDetailTopBoundaryView, context: Context) {}
}

private struct ProgramTicketDetailBottomBoundaryMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> ProgramTicketDetailBottomBoundaryView {
        ProgramTicketDetailBottomBoundaryView()
    }

    func updateNSView(_ nsView: ProgramTicketDetailBottomBoundaryView, context: Context) {}
}

private extension View {
    func programTicketPanelChrome(
        theme: ParticleFieldRenderer.Theme? = nil,
        size: CGSize? = nil
    ) -> some View {
        modifier(ProgramTicketPanelChrome(theme: theme, size: size))
    }
}

private struct ProgramSpikeFollowupReviewModal: View {
    let batch: SpikeFollowupBatch
    let onReview: (SpikeFollowupBatch, SpikeFollowupProposal, String, [String: Any]?) -> Void
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Spike follow-up tickets")
                        .font(AppTypography.font(.screenTitle))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                    Text("Review each proposal separately. Accepted tickets stay in Backlog.")
                        .font(AppTypography.font(.label))
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                }
                Spacer(minLength: 0)
                ProgramIconButton(icon: .x, help: "Close follow-up proposals", action: onClose)
            }

            Text("\(batch.originTicketID) · spike run \(batch.originRunID)")
                .font(AppTypography.monospacedFont(size: 11, weight: .semibold))
                .foregroundStyle(ProgramBoardStyle.mutedText)

            BoardOverlayScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(batch.proposals) { proposal in
                        ProgramSpikeFollowupProposalCard(
                            batch: batch,
                            proposal: proposal,
                            onReview: onReview
                        )
                        .transition(.relayElement)
                        }
                }
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: batch.proposals)
            }
        }
        .padding(20)
        .frame(width: 760, height: 690, alignment: .topLeading)
        .background(
            BoardDarkSurfaceBackground(
                cornerRadius: BoardDarkSurfaceStyle.floatingPanelCornerRadius,
                floating: true
            )
        )
        .contentShape(Rectangle())
        .onTapGesture { }
    }
}

private struct ProgramSpikeFollowupProposalCard: View {
    let batch: SpikeFollowupBatch
    let proposal: SpikeFollowupProposal
    let onReview: (SpikeFollowupBatch, SpikeFollowupProposal, String, [String: Any]?) -> Void

    @State private var title: String
    @State private var description: String
    @State private var acceptanceCriteria: String
    @State private var priority: String
    @State private var dependsOn: String
    @State private var workerModel: String
    @State private var workerEffort: String
    @State private var workerSizingRationale: String
    @State private var workerProviderNotes: String
    @State private var targetRepoPath: String

    init(
        batch: SpikeFollowupBatch,
        proposal: SpikeFollowupProposal,
        onReview: @escaping (SpikeFollowupBatch, SpikeFollowupProposal, String, [String: Any]?) -> Void
    ) {
        self.batch = batch
        self.proposal = proposal
        self.onReview = onReview
        _title = State(initialValue: proposal.draft.title)
        _description = State(initialValue: proposal.draft.description)
        _acceptanceCriteria = State(initialValue: proposal.draft.acceptanceCriteria.joined(separator: "\n"))
        _priority = State(initialValue: proposal.draft.priority)
        _dependsOn = State(initialValue: proposal.draft.dependsOn.joined(separator: ", "))
        _workerModel = State(initialValue: proposal.draft.workerModel)
        _workerEffort = State(initialValue: proposal.draft.workerEffort)
        _workerSizingRationale = State(initialValue: proposal.draft.workerSizingRationale)
        _workerProviderNotes = State(initialValue: proposal.draft.workerProviderNotes)
        _targetRepoPath = State(initialValue: proposal.draft.targetRepoPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RelaySwap(proposal.state, style: .text, alignment: .leading) { state in
                    Text(state.displayLabel)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                }
                if let ticketID = proposal.ticketID {
                    Text(ticketID)
                        .font(AppTypography.monospacedFont(size: 11, weight: .semibold))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .transition(.relayText)
                }
                Spacer(minLength: 0)
            }

            TextField("Title", text: $title, prompt: Text(""))
                .appPlaceholder("Title", when: title.isEmpty)
                .graphicalInput()
                .disabled(!isDraft)
            TextField("Target project path", text: $targetRepoPath, prompt: Text(""))
                .appPlaceholder("Target project path", when: targetRepoPath.isEmpty)
                .graphicalInput()
                .font(AppTypography.monospacedFont(size: GraphicalTheme.textXS, weight: .regular))
                .disabled(!isDraft)

            ProgramEditTextArea(title: "Description", text: $description, minHeight: 64, maxHeight: 110)
                .disabled(!isDraft)
            ProgramEditTextArea(
                title: "Acceptance criteria (one per line)",
                text: $acceptanceCriteria,
                minHeight: 72,
                maxHeight: 130
            )
            .disabled(!isDraft)

            HStack(spacing: 8) {
                TextField("Priority", text: $priority, prompt: Text(""))
                    .appPlaceholder("Priority", when: priority.isEmpty)
                    .graphicalInput()
                TextField("Dependencies", text: $dependsOn, prompt: Text(""))
                    .appPlaceholder("Dependencies", when: dependsOn.isEmpty)
                    .graphicalInput()
                TextField("Worker model", text: $workerModel, prompt: Text(""))
                    .appPlaceholder("Worker model", when: workerModel.isEmpty)
                    .graphicalInput()
                TextField("Effort", text: $workerEffort, prompt: Text(""))
                    .appPlaceholder("Effort", when: workerEffort.isEmpty)
                    .graphicalInput()
            }
            .disabled(!isDraft)

            TextField("Sizing rationale", text: $workerSizingRationale, prompt: Text(""))
                .appPlaceholder("Sizing rationale", when: workerSizingRationale.isEmpty)
                .graphicalInput()
                .disabled(!isDraft)
            TextField("Provider notes", text: $workerProviderNotes, prompt: Text(""))
                .appPlaceholder("Provider notes", when: workerProviderNotes.isEmpty)
                .graphicalInput()
                .disabled(!isDraft)

            if let error = proposal.error, !error.isEmpty {
                ProgramDetailNotice(message: error)
                    .transition(.relayElement)
            }

            if isDraft {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Save changes") { onReview(batch, proposal, "edit", updates) }
                    Button("Reject") { onReview(batch, proposal, "reject", nil) }
                    Button("Accept to Backlog") { onReview(batch, proposal, "accept", updates) }
                        .keyboardShortcut(.defaultAction)
                }
                .transition(.relayElement)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(BoardDarkSurfaceStyle.contentFill)
        )
    }

    private var isDraft: Bool { proposal.state == "draft" }

    private var updates: [String: Any] {
        [
            "title": title,
            "description": description,
            "acceptance_criteria": acceptanceCriteria
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty },
            "priority": priority,
            "depends_on": dependsOn
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty },
            "worker_model": workerModel,
            "worker_effort": workerEffort,
            "worker_sizing_rationale": workerSizingRationale,
            "worker_provider_notes": workerProviderNotes,
            "target_repo_path": targetRepoPath,
        ]
    }
}

private struct ProgramTicketImageSection: View {
    let attachments: [ProgramTicketImageAttachment]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Images")
                .font(AppTypography.font(.body))
                .foregroundStyle(ProgramBoardStyle.secondaryText)

            ForEach(attachments) { attachment in
                switch attachment.state {
                case .preview(let url):
                    ProgramTicketImagePreview(url: url, attachment: attachment)
                case .failure(let reason):
                    ProgramTicketImageFailure(attachment: attachment, reason: reason)
                }
            }
        }
    }
}

private struct ProgramTicketImagePreview: View {
    let url: URL
    let attachment: ProgramTicketImageAttachment

    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel(attachment.accessibilityLabel)
        } else {
            ProgramTicketImageFailure(
                attachment: attachment,
                reason: "Image file could not be opened."
            )
        }
    }
}

private struct ProgramTicketImageFailure: View {
    let attachment: ProgramTicketImageAttachment
    let reason: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            LucideImage(.image, size: 16)
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.filename)
                    .font(AppTypography.font(.body))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineLimit(1)
                Text(reason)
                    .font(AppTypography.font(.label))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(BoardDarkSurfaceStyle.contentFill)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(attachment.accessibilityLabel). \(reason)")
    }
}

struct ProgramDetailRow: Identifiable, Equatable {
    let label: String
    let value: String
    var id: String { label }
}

extension ProgramTicketDetail {
    /// RR-593: the only fields the ticket modal shows, in order. Everything
    /// else stays in the ticket file for agents.
    static let metadataLabels = [
        "Status", "Priority", "Ticket state", "Branch", "Provider", "Worker effort", "Activity",
    ]

    var metadataRows: [ProgramDetailRow] {
        let values: [(String, String?, Bool)] = [
            ("Status", item.status ?? ticket?.status.rawValue, true),
            ("Priority", item.priority ?? ticket?.priority.rawValue, true),
            ("Ticket state", item.ticketState, true),
            ("Branch", item.branch, false),
            ("Provider", item.provider, false),
            ("Worker effort", item.workerEffort, true),
            ("Activity", item.activity, false),
        ]
        return values.compactMap { label, value, prettify in
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return ProgramDetailRow(label: label, value: prettify ? value.displayLabel : value)
        }
    }
}

/// Two equal columns filled row by row. Each cell keeps its identity, so a
/// row that appears mid-list lets later cells glide to their new places
/// instead of every one of them swapping its text.
private struct ProgramDetailMetadataGrid: Layout {
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let columnWidth = columnWidth(for: proposal.width, subviews: subviews)
        let heights = rowHeights(subviews: subviews, columnWidth: columnWidth)
        let height = heights.reduce(0, +) + rowSpacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: columnWidth * 2 + columnSpacing, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columnWidth = columnWidth(for: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (row, height) in rowHeights(subviews: subviews, columnWidth: columnWidth).enumerated() {
            for column in 0..<2 where subviews.indices.contains(row * 2 + column) {
                subviews[row * 2 + column].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (columnWidth + columnSpacing), y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: columnWidth, height: nil)
                )
            }
            y += height + rowSpacing
        }
    }

    private func columnWidth(for width: CGFloat?, subviews: Subviews) -> CGFloat {
        if let width, width.isFinite {
            return max(0, (width - columnSpacing) / 2)
        }
        return subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    private func rowHeights(subviews: Subviews, columnWidth: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { start in
            subviews[start..<min(start + 2, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
                .max() ?? 0
        }
    }
}

private struct ProgramDetailMetadata: View {
    let rows: [ProgramDetailRow]

    var body: some View {
        if !rows.isEmpty {
            // The surrounding AppKit scroll document translates its hosted
            // content to preserve exact endpoints. A lazy grid can cull these
            // few rows against the untranslated viewport while retaining their
            // height, which presents as a large blank spacer.
            ProgramDetailMetadataGrid(columnSpacing: 10, rowSpacing: 8) {
                ForEach(rows) { row in
                    metadataCell(row)
                        .transition(.relayElement)
                }
            }
            .transition(.relayElement)
        }
    }

    private func metadataCell(_ row: ProgramDetailRow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.label)
                .font(AppTypography.font(.caption))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .lineLimit(1)
            RelaySwap(row.value, style: .text, alignment: .leading) { value in
                Text(value)
                    .font(AppTypography.font(.label))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// RR-549: one scope's chat thread with its text box pinned at the bottom.
/// RR-639: it looks and works like the Agents chat: its rows (`AgentChatRow`),
/// working row and text box (`AgentChatTextBox`), without the paperclip.
struct NoteChatPanel: View {
    let chat: NoteChatModel
    let scope: NoteChatScope
    let placeholder: String
    var hintIcon: LucideIcon? = nil
    let hintTitle: String
    let hintDetail: String
    /// What the working row says while an answer is coming.
    let workingText: String
    /// The Agents chat's model, whose mic dictates into this box too, so there
    /// is one dictation at a time. Nil leaves the mic off.
    var dictation: AgentChatModel? = nil
    @FocusState private var composerFocused: Bool
    @State private var rise = AgentChatRise()
    @State private var leavingRise = AgentChatRise()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let answererName = "Notetaker"
    private static var bottomID: String { "note-chat-bottom" }

    private var conversation: NoteChatConversation { chat.conversation(for: scope) }

    /// This box's id among the text boxes that dictate.
    var dictationBoxID: String {
        switch scope {
        case .library: return "notes"
        case .note(let noteID, let projectPath): return "note|\(projectPath)|\(noteID)"
        }
    }

    private var isDictating: Bool { dictation?.dictation.isListening(to: .box(dictationBoxID)) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if conversation.messages.isEmpty {
                    hint.transition(.relayReplacing(.text))
                } else {
                    thread.transition(.relayReplacing(.surface))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: conversation.messages.isEmpty)
            composer
        }
        .onDisappear {
            // The words heard so far stay in this box.
            if isDictating { dictation?.stopDictation() }
        }
    }

    private var hint: some View {
        VStack(spacing: 6) {
            if let hintIcon {
                LucideImage(hintIcon, size: 20)
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                    .padding(.bottom, 4)
            }
            Text(hintTitle)
                .font(AppTypography.font(.sectionHeading))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            Text(hintDetail)
                .font(AppTypography.font(.supporting))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 390)
        .accessibilityElement(children: .combine)
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            RelayFadingScrollView {
                VStack(alignment: .leading, spacing: NoteChatLayout.rowSpacing) {
                    Group {
                        ForEach(conversation.messages) { message in
                            AgentChatRow(message: message.chatRow, agentName: Self.answererName)
                                .equatable()
                                .transition(.relayElement)
                        }
                    }
                    .agentChatRise(rise, reduceMotion: reduceMotion)
                    Group {
                        if conversation.isPending {
                            AgentChatWorkingRow(agentName: Self.answererName, text: workingText, stop: nil)
                                .transition(.relayElement)
                        }
                    }
                    .agentChatRise(leavingRise, reduceMotion: reduceMotion)
                    if let message = conversation.errorMessage {
                        // Where the next answer would go.
                        HStack(alignment: .center, spacing: 8) {
                            ProgramDetailNotice(message: message)
                            ProgramDetailActionButton(
                                icon: .refreshCw, title: "Retry",
                                disabled: !conversation.canRetry,
                                help: "Ask again"
                            ) {
                                chat.retry(in: scope)
                            }
                        }
                        .transition(.relayElement)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    let feed = conversation.messages.first?.id.uuidString ?? ""
                    rise.resized(to: height, feed: feed, following: true)
                    leavingRise.resized(to: height, feed: feed, following: !conversation.isPending)
                }
            }
            // A short thread sits against the text box, as in any chat.
            .defaultScrollAnchor(.bottom)
            .onAppear { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            .onChange(of: conversation.messages.count) { _, _ in scrollToNewest(proxy) }
            .onChange(of: conversation.isPending) { _, _ in scrollToNewest(proxy) }
            .onChange(of: conversation.errorMessage) { _, _ in scrollToNewest(proxy) }
        }
    }

    private func scrollToNewest(_ proxy: ScrollViewProxy) {
        // Not animated: `AgentChatRise` glides the rows above into place.
        proxy.scrollTo(Self.bottomID, anchor: .bottom)
    }

    private var composer: some View {
        let draft = Binding(get: { conversation.draft }, set: { chat.setDraft($0, for: scope) })
        let micReason: String? = isDictating
            ? nil : (dictation?.dictationAvailability.reason ?? (dictation == nil ? "Speech-to-text is not running." : nil))
        return AgentChatTextBox(
            draft: draft,
            placeholder: placeholder,
            accessibilityLabel: placeholder,
            // As far from the edge as from the buttons after it.
            textLeadingInset: AgentChatComposerLayout.textSpacing - AgentChatComposerLayout.padding,
            canSend: conversation.canSend,
            isDictating: isDictating,
            micUnavailableReason: micReason,
            dictationModel: dictation,
            focused: $composerFocused,
            send: send,
            toggleMic: { selection in
                dictation?.toggleDictation(
                    box: dictationBoxID,
                    AgentChatDictationBox(read: { chat.conversation(for: scope).draft },
                                          write: { chat.setDraft($0, for: scope) }),
                    selection: selection
                )
            },
            stopDictation: { dictation?.stopDictation() },
            leading: { EmptyView() },
            above: { EmptyView() },
            accessory: { EmptyView() }
        )
    }

    private func send() {
        guard conversation.canSend else { return }
        // What was dictated is in the text; nothing heard later is added.
        if isDictating { dictation?.cancelDictation() }
        chat.send(in: scope)
    }
}

/// RR-639: the Notetaker chats' spacing (Figma 03 and 04).
enum NoteChatLayout {
    /// Between one message and the next.
    static let rowSpacing: CGFloat = 20
}

struct ProgramDetailSection: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
                .lineLimit(1)
            Text(text)
                .font(AppTypography.font(.label))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ProgramDetailNotice: View {
    let message: String

    var body: some View {
            RelaySwap(message, style: .text, alignment: .leading) { message in
                Text(message)
                    .font(AppTypography.font(.status))
                    .foregroundStyle(ProgramBoardStyle.red)
                    .lineLimit(3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ProgramCardBackground(cornerRadius: 12))
    }
}

struct ProgramDetailActionButton: View {
    let icon: LucideIcon
    let title: String
    let disabled: Bool
    let help: String
    var destructive = false
    let action: () -> Void

    var body: some View {
        ProgramWorkspaceActionButton(
            title: title,
            icon: icon,
            isEnabled: !disabled,
            accessibilityLabel: title,
            help: help,
            action: action,
            labelFont: .action,
            destructive: destructive
        )
    }
}

/// RR-622: a Copy button that says "Copied" for a moment once the text is on
/// the clipboard, as the notch's snippet card does. Both labels reserve the
/// width, so the buttons beside it never shift.
struct ProgramCopyActionButton: View {
    static let copiedTitle = "Copied"
    static let copiedDuration: TimeInterval = 1.6

    let icon: LucideIcon
    let title: String
    let disabled: Bool
    let help: String
    /// Whether the text reached the clipboard.
    let copy: () -> Bool

    @State private var copied = false
    @State private var copiedReset: DispatchWorkItem?

    static func label(title: String, copied: Bool) -> String {
        copied ? copiedTitle : title
    }

    var body: some View {
        SharedActionButtonChrome(
            prominence: .secondary,
            isEnabled: !disabled,
            accessibilityLabel: Self.label(title: title, copied: copied),
            helpText: help,
            palette: .settingsSecondary,
            action: press,
            label: {
                HStack(alignment: .center, spacing: 6) {
                    RelaySwap(copied) { copied in
                        LucideImage(copied ? .check : icon, size: AppTypography.definition(for: .action).size)
                    }
                    ZStack(alignment: .leading) {
                        Text(title).hidden()
                        Text(Self.copiedTitle).hidden()
                        RelaySwap(Self.label(title: title, copied: copied), style: .text, alignment: .leading) { label in
                            Text(label)
                        }
                    }
                    .font(AppTypography.font(.action))
                    .lineLimit(1)
                }
            }
        )
        .programButtonCursor(enabled: !disabled)
        .onDisappear {
            copiedReset?.cancel()
            copiedReset = nil
        }
    }

    private func press() {
        guard copy() else { return }
        copied = true
        copiedReset?.cancel()
        let reset = DispatchWorkItem { copied = false }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copiedDuration, execute: reset)
    }
}

private struct ProgramTicketEditModal: View {
    let draft: ProgramBoardEditDraft
    let makeRequest: (
        _ title: String,
        _ status: Ticket.Status,
        _ priority: Ticket.Priority,
        _ executionMode: Ticket.ExecutionMode,
        _ description: String,
        _ acceptanceCriteria: String,
        _ imageURLs: [URL]
    ) -> ProgramBoardEditRequest?
    let onCommit: (ProgramBoardEditRequest) -> Void
    let onCancel: () -> Void
    let onDelete: (ProgramBoardDeleteRequest) -> Void
    let errorMessage: String?
    /// RR-622: the save is waiting on the daemon.
    let isSaving: Bool
    let chooseImages: (@escaping ([URL]) -> Void) -> Void

    @State private var title: String
    @State private var status: Ticket.Status
    @State private var priority: Ticket.Priority
    @State private var executionMode: Ticket.ExecutionMode
    @State private var description: String
    @State private var acceptanceCriteria: String
    @State private var imageURLs: [URL] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(
        draft: ProgramBoardEditDraft,
        makeRequest: @escaping (
            _ title: String,
            _ status: Ticket.Status,
            _ priority: Ticket.Priority,
            _ executionMode: Ticket.ExecutionMode,
            _ description: String,
            _ acceptanceCriteria: String,
            _ imageURLs: [URL]
        ) -> ProgramBoardEditRequest?,
        onCommit: @escaping (ProgramBoardEditRequest) -> Void,
        onCancel: @escaping () -> Void,
        onDelete: @escaping (ProgramBoardDeleteRequest) -> Void,
        errorMessage: String?,
        isSaving: Bool,
        chooseImages: @escaping (@escaping ([URL]) -> Void) -> Void
    ) {
        self.draft = draft
        self.makeRequest = makeRequest
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onDelete = onDelete
        self.errorMessage = errorMessage
        self.isSaving = isSaving
        self.chooseImages = chooseImages
        self._title = State(initialValue: draft.title)
        self._status = State(initialValue: draft.status)
        self._priority = State(initialValue: draft.priority)
        self._executionMode = State(initialValue: draft.executionMode)
        self._description = State(initialValue: draft.description)
        self._acceptanceCriteria = State(initialValue: draft.acceptanceCriteria)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Text(draft.identity.ticketID)
                    .font(AppTypography.monospacedFont(size: 11, weight: .semibold))
                    .foregroundStyle(ProgramBoardStyle.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ConfirmDeleteButton(disabled: false, help: "Delete ticket") {
                    onDelete(deleteRequest)
                }
                ProgramIconButton(icon: .x, help: "Cancel edit", action: onCancel)
            }

            Text(draft.identity.projectPath)
                .font(AppTypography.monospacedFont(size: 10, weight: .regular))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .lineLimit(1)
                .truncationMode(.middle)

            BoardOverlayScrollView(
                contentInsets: EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 10)
            ) {
                VStack(alignment: .leading, spacing: 14) {
                    ProgramTicketTitleField(text: $title)

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Status")
                            .font(AppTypography.font(.body))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                        SettingsMenuPicker(
                            "Status",
                            selection: $status,
                            options: Ticket.Status.userSelectable.map { ($0.rawValue.displayLabel, $0) }
                        )
                        .frame(width: 180)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Priority")
                            .font(AppTypography.font(.body))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                        SettingsMenuPicker(
                            "Priority",
                            selection: $priority,
                            options: Ticket.Priority.allCases.map { ($0.rawValue.displayLabel, $0) }
                        )
                        .frame(width: 180)
                    }
                    Spacer(minLength: 0)
                }

                ProgramExecutionModePicker(selection: $executionMode)

                ProgramEditTextArea(
                    title: "Description",
                    text: $description,
                    minHeight: 130,
                    maxHeight: 220
                )

                ProgramEditTextArea(
                    title: "Acceptance criteria",
                    text: $acceptanceCriteria,
                    minHeight: 130,
                    maxHeight: 220
                )

                ProgramTicketImageSelector(
                    existingPaths: draft.imageAttachmentPaths,
                    selectedURLs: $imageURLs,
                    chooseImages: chooseImages
                )
                }
            }

            if let errorMessage {
                ProgramErrorStrip(message: errorMessage)
                    .accessibilityLabel("Ticket save failed. \(errorMessage)")
                    .transition(.relayElement)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ProgramWorkspaceActionButton(
                    title: "Cancel",
                    icon: .x,
                    accessibilityLabel: "Cancel ticket changes",
                    help: "Discard ticket changes",
                    action: onCancel,
                    labelFont: .action
                )
                .keyboardShortcut(.cancelAction)
                ProgramWorkspaceActionButton(
                    title: isSaving ? "Saving…" : "Save",
                    icon: .check,
                    isEnabled: currentRequest != nil && !isSaving,
                    accessibilityLabel: "Save ticket changes",
                    help: isSaving
                        ? "Saving ticket changes"
                        : currentRequest == nil ? "Complete required fields" : "Save ticket changes",
                    action: {
                        if let request = currentRequest {
                            onCommit(request)
                        }
                    }
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: errorMessage)
        .programTicketPanelChrome()
    }

    private var currentRequest: ProgramBoardEditRequest? {
        makeRequest(title, status, priority, executionMode, description, acceptanceCriteria, imageURLs)
    }

    private var deleteRequest: ProgramBoardDeleteRequest {
        ProgramBoardDeleteRequest(
            repoPath: draft.identity.projectPath,
            ticketID: draft.identity.ticketID
        )
    }
}

private struct ProgramEditTextArea: View {
    let title: String
    @Binding var text: String
    let minHeight: CGFloat
    let maxHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)

            TextEditor(text: $text)
                .font(AppTypography.font(.field))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
                .scrollContentBackground(.hidden)
                .modifier(ProgramWritingToolsDisabled())
                .frame(minHeight: minHeight, maxHeight: maxHeight)
                .relayAppKitScrollEdgeFade()
                .padding(GraphicalTheme.spaceS)
                .background(ProgramTicketFieldBackground())
        }
    }
}

/// The system's Writing Tools button would sit over the field's corner.
private struct ProgramWritingToolsDisabled: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.writingToolsBehavior(.disabled)
        } else {
            content
        }
    }
}

private struct ProgramTicketTitleField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Title")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)

            TextField("Enter ticket title", text: $text, prompt: Text(""))
                .appPlaceholder("Enter ticket title", when: text.isEmpty)
                .font(AppTypography.font(.field))
                .foregroundStyle(ProgramBoardStyle.primaryText)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .lineLimit(1)
                .padding(.horizontal, GraphicalTheme.spaceS)
                .frame(width: SettingsLayout.controlMaxWidth, height: ProgramTicketPanelStyle.compactFieldHeight)
                .background(ProgramTicketFieldBackground(isFocused: isFocused))
        }
        .onAppear {
            DispatchQueue.main.async {
                isFocused = true
            }
        }
    }
}

private struct ProgramTicketProjectPicker: View {
    let projects: [ProgramBoardProjectTarget]
    @Binding var selection: String?

    /// The Settings dropdown, so the panel matches every other menu in the app.
    var body: some View {
        SettingsMenuPicker(
            "Project",
            selection: $selection,
            options: [("Select project", nil)] + projects.map { ($0.name, Optional($0.path)) }
        )
        .frame(width: SettingsLayout.controlMaxWidth)
        .programButtonCursor()
        .notchHint("Choose owning project")
    }
}

struct ProgramTicketFieldBackground: View {
    var isFocused = false

    var body: some View {
        GraphicalInputSurface(isFocused: isFocused)
    }
}

private struct ProgramTicketCreateModal: View {
    let draft: ProgramBoardCreateDraft
    let projects: [ProgramBoardProjectTarget]
    let makeRequest: (
        _ selectedProjectPath: String?,
        _ title: String,
        _ description: String,
        _ executionMode: Ticket.ExecutionMode,
        _ imageURLs: [URL]
    ) -> ProgramBoardCreateRequest?
    let onCommit: (ProgramBoardCreateRequest) -> Void
    let onCancel: () -> Void
    /// RR-622: why the last save failed; the draft keeps its text.
    let errorMessage: String?
    /// RR-622: the save is waiting on the daemon.
    let isSaving: Bool
    let chooseImages: (@escaping ([URL]) -> Void) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedProjectPath: String?
    @State private var title: String
    @State private var description: String
    @State private var executionMode: Ticket.ExecutionMode = .implementation
    @State private var imageURLs: [URL] = []

    init(
        draft: ProgramBoardCreateDraft,
        projects: [ProgramBoardProjectTarget],
        makeRequest: @escaping (
            _ selectedProjectPath: String?,
            _ title: String,
            _ description: String,
            _ executionMode: Ticket.ExecutionMode,
            _ imageURLs: [URL]
        ) -> ProgramBoardCreateRequest?,
        onCommit: @escaping (ProgramBoardCreateRequest) -> Void,
        onCancel: @escaping () -> Void,
        errorMessage: String?,
        isSaving: Bool,
        chooseImages: @escaping (@escaping ([URL]) -> Void) -> Void
    ) {
        self.draft = draft
        self.projects = projects
        self.makeRequest = makeRequest
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.errorMessage = errorMessage
        self.isSaving = isSaving
        self.chooseImages = chooseImages
        self._selectedProjectPath = State(initialValue: draft.selectedProjectPath)
        self._title = State(initialValue: "")
        self._description = State(initialValue: "")
    }

    /// The form always fits the fixed panel: only the description flexes,
    /// shrinking as image chips appear, and it scrolls its own text.
    var body: some View {
        VStack(alignment: .leading, spacing: ProgramTicketPanelStyle.sectionSpacing) {
            VStack(alignment: .leading, spacing: ProgramTicketPanelStyle.sectionSpacing) {
                HStack(alignment: .center, spacing: 8) {
                    Text(draft.lane.title)
                        .font(AppTypography.font(.sectionHeading))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    ProgramIconButton(icon: .x, help: "Cancel new ticket", action: onCancel)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Project")
                        .font(AppTypography.font(.cardHeading))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                    ProgramTicketProjectPicker(
                        projects: projects,
                        selection: $selectedProjectPath
                    )

                    RelaySwap(selectedProjectPath, style: .text, alignment: .leading) { selectedProjectPath in
                        Text(project(at: selectedProjectPath)?.path ?? "Select project")
                            .font(AppTypography.font(.supporting))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                ProgramTicketTitleField(text: $title)

                ProgramExecutionModePicker(selection: $executionMode)

                VStack(alignment: .leading, spacing: 14) {
                    ProgramEditTextArea(
                        title: "Description",
                        text: $description,
                        minHeight: ProgramTicketPanelStyle.createDescriptionMinHeight,
                        maxHeight: .infinity
                    )

                    ProgramTicketImageSelector(
                        existingPaths: [],
                        selectedURLs: $imageURLs,
                        chooseImages: chooseImages
                    )
                }
            }

            if let errorMessage {
                ProgramErrorStrip(message: errorMessage)
                    .accessibilityLabel("Ticket save failed. \(errorMessage)")
                    .transition(.relayElement)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ProgramWorkspaceActionButton(
                    title: "Cancel",
                    icon: .x,
                    accessibilityLabel: "Cancel new ticket",
                    help: "Discard new ticket",
                    action: onCancel,
                    labelFont: .action
                )
                .keyboardShortcut(.cancelAction)
                ProgramWorkspaceActionButton(
                    title: isSaving ? "Saving…" : "Save",
                    icon: .check,
                    isEnabled: canSave && !isSaving,
                    accessibilityLabel: "Save new ticket",
                    help: isSaving
                        ? "Saving new ticket"
                        : canSave ? "Save new ticket" : "Complete required fields",
                    action: {
                        if let request = makeRequest(selectedProjectPath, title, description, executionMode, imageURLs) {
                            onCommit(request)
                        }
                    },
                    labelFont: .action
                )
                .keyboardShortcut(.defaultAction)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: errorMessage)
        .programTicketPanelChrome()
    }

    private func project(at path: String?) -> ProgramBoardProjectTarget? {
        projects.first { $0.path == path }
    }

    private var canSave: Bool {
        makeRequest(selectedProjectPath, title, description, executionMode, imageURLs) != nil
    }
}

private struct ProgramExecutionModePicker: View {
    @Binding var selection: Ticket.ExecutionMode

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Execution mode")
                .font(AppTypography.font(.cardHeading))
                .foregroundStyle(ProgramBoardStyle.primaryText)
            RelaySwap(selection, style: .text, alignment: .topLeading) { selection in
                Text(selection.explanation)
                    .font(AppTypography.font(.supporting))
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: ProgramTicketPanelStyle.executionModeDescriptionHeight, alignment: .topLeading)
            SettingsSegmentedPicker(
                "Execution mode",
                selection: $selection,
                options: [Ticket.ExecutionMode.spike, .implementation].map { (label: $0.displayName, value: $0) }
            )
            .frame(width: SettingsLayout.controlMaxWidth)
            .programButtonCursor()
        }
    }
}

private struct ProgramTicketImageSelector: View {
    let existingPaths: [String]
    @Binding var selectedURLs: [URL]
    let chooseImages: (@escaping ([URL]) -> Void) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgramWorkspaceActionButton(
                title: "Add images",
                icon: .imagePlus,
                accessibilityLabel: "Add ticket images",
                help: "Attach images",
                action: addImages,
                labelFont: .action
            )

            if !existingPaths.isEmpty || !selectedURLs.isEmpty {
                RelayFadingScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(existingPaths, id: \.self) { path in
                            ProgramTicketImageChip(
                                name: URL(fileURLWithPath: path).lastPathComponent
                            )
                        }
                        ForEach(selectedURLs, id: \.self) { url in
                            ProgramTicketImageChip(
                                name: url.lastPathComponent,
                                onRemove: {
                                    selectedURLs.removeAll { $0 == url }
                                }
                            )
                            .transition(.relayElement)
                        }
                    }
                }
                .transition(.relayElement)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: selectedURLs)
    }

    private func addImages() {
        chooseImages { urls in
            for url in urls where !selectedURLs.contains(url) {
                selectedURLs.append(url)
            }
        }
    }
}

enum ProgramTicketImagePicker {
    static func run() -> [URL] {
        WorkspaceDirectoryPicker.runAppKitImagePanel(
            message: "Choose design images to attach to this ticket."
        )
    }
}

private struct ProgramTicketImageChip: View {
    let name: String
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            LucideImage(.image, size: 14)
            Text(name)
                .font(AppTypography.font(.label))
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    LucideImage(.x, size: 12)
                }
                .buttonStyle(.graphicalPress)
                .notchHint("Remove image")
            }
        }
        .foregroundStyle(ProgramBoardStyle.secondaryText)
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(BoardDarkSurfaceStyle.contentFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(BoardDarkSurfaceStyle.border, lineWidth: 1)
        )
    }
}

private struct ProgramColumnEmpty: View {
    let text: String

    var body: some View {
        Text(text)
            .font(AppTypography.font(.programEmptyState))
            .foregroundStyle(ProgramBoardStyle.disabledText)
            .lineLimit(1)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .center
            )
    }
}

private struct ProgramStatePanel: View {
    let title: String
    let detail: String?
    let reloadState: ProgramBoardReloadState
    let theme: ParticleFieldRenderer.Theme?
    let onRefresh: (() -> Void)?
    let onDismiss: () -> Void
    var primaryActionTitle: String? = nil
    var primaryAction: (() -> Void)? = nil
    var primaryActionIcon: LucideIcon = .folderPlus
    var primaryActionHelp = "Add existing project"
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil
    var diagnosticsPreview: RelaySupportBundlePreview? = nil
    var isDiagnosticsExporting = false
    var onCreateDiagnostics: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceColumnHeight) private var columnHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 8) {
                Text("Status")
                    .font(AppTypography.font(.workspaceHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                Spacer(minLength: 0)
                ProgramIconButton(icon: .x, help: "Close Workspace", action: onDismiss)
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Text(title)
                    .font(AppTypography.font(.sectionHeading))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                if let detail, !detail.isEmpty {
                    RelaySwap(detail, style: .text, alignment: .center) { detail in
                        Text(detail)
                            .font(AppTypography.font(.supporting))
                            .foregroundStyle(ProgramBoardStyle.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: 560)
                    .transition(.relayText)
                }
                if let primaryActionTitle, let primaryAction {
                    HStack(spacing: 8) {
                        ProgramWorkspaceActionButton(
                            title: primaryActionTitle,
                            icon: primaryActionIcon,
                            accessibilityLabel: primaryActionTitle,
                            help: primaryActionHelp,
                            action: primaryAction
                        )
                        if let secondaryActionTitle, let secondaryAction {
                            ProgramWorkspaceActionButton(
                                title: secondaryActionTitle,
                                icon: .plus,
                                accessibilityLabel: secondaryActionTitle,
                                help: "Create new repository",
                                action: secondaryAction
                            )
                        }
                    }
                }
                if let onRefresh {
                    HStack(spacing: 8) {
                        Button(action: onRefresh) {
                            Text("Retry")
                                .font(AppTypography.font(.programAction))
                                .foregroundStyle(ProgramBoardStyle.secondaryText)
                                .padding(.horizontal, 12)
                                .frame(height: ProgramBoardLayout.compactControlHeight)
                        }
                        .buttonStyle(.graphicalPress)
                        .disabled(reloadState.isLoading)
                        .programControlChrome(disabled: reloadState.isLoading)
                        .programButtonCursor(enabled: !reloadState.isLoading)

                        if onCreateDiagnostics != nil {
                            Button(action: { onCreateDiagnostics?() }) {
                                RelaySwap(isDiagnosticsExporting, style: .text, alignment: .center) { isDiagnosticsExporting in
                                    Text(isDiagnosticsExporting ? "Exporting…" : "Export Diagnostics…")
                                        .font(AppTypography.font(.programAction))
                                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: ProgramBoardLayout.compactControlHeight)
                            }
                            .buttonStyle(.graphicalPress)
                            .disabled(isDiagnosticsExporting)
                            .programControlChrome(disabled: isDiagnosticsExporting)
                            .programButtonCursor(enabled: !isDiagnosticsExporting)
                            .notchHint("Export support bundle")
                        }
                    }
                }
                if let diagnosticsPreview {
                    RelaySwap(diagnosticsPreview.summary, style: .text, alignment: .center) { summary in
                        Text(summary)
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                    }
                    .frame(maxWidth: 620)
                    .transition(.relayText)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: detail)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isDiagnosticsExporting)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: diagnosticsPreview?.summary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(
            maxWidth: .infinity,
            minHeight: columnHeight,
            maxHeight: columnHeight,
            alignment: .topLeading
        )
        .background(ProgramBoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius))
        .shadow(
            color: ProgramBoardColumnChrome.shadowColor(for: theme),
            radius: BoardDarkSurfaceStyle.shadowRadius,
            x: 0,
            y: BoardDarkSurfaceStyle.shadowYOffset
        )
        .contentShape(Rectangle())
        .onTapGesture { }
    }
}

private struct ProgramErrorStrip: View {
    let message: String
    var isDiagnosticsExporting = false
    var onRetry: (() -> Void)? = nil
    var onCreateDiagnostics: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RelaySwap(message, style: .text, alignment: .leading) { message in
                Text(message)
                    .font(AppTypography.font(.supporting))
                    .foregroundStyle(ProgramBoardStyle.red)
                    .lineLimit(2)
            }
            if onRetry != nil || onCreateDiagnostics != nil {
                HStack(spacing: 10) {
                    if let onRetry {
                        Button("Retry", action: onRetry)
                            .buttonStyle(.graphicalPress)
                    }
                    if let onCreateDiagnostics {
                        RelaySwap(isDiagnosticsExporting, style: .text, alignment: .leading) { isDiagnosticsExporting in
                            Button(
                                isDiagnosticsExporting ? "Exporting…" : "Export diagnostics…",
                                action: onCreateDiagnostics
                            )
                                .buttonStyle(.graphicalPress)
                                .disabled(isDiagnosticsExporting)
                        }
                    }
                }
                .font(AppTypography.font(.caption))
                .foregroundStyle(ProgramBoardStyle.secondaryText)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ProgramCardBackground(cornerRadius: 12))
    }
}

struct ProgramSessionToolbarPresentation: Equatable {
    let title: String
    let icon: LucideIcon
    let help: String

    static func resolve(
        hasActiveSession: Bool,
        provider: GeneralConfig.AgentProvider
    ) -> ProgramSessionToolbarPresentation {
        let name = provider.displayName
        return hasActiveSession
            ? ProgramSessionToolbarPresentation(
                title: "End \(name)",
                icon: .squareTerminal,
                help: "End session"
            )
            : ProgramSessionToolbarPresentation(
                title: "Start \(name)",
                icon: .squareTerminal,
                help: "Start session"
            )
    }
}

/// What the Done column's Start/End button shows and does.
struct ProgramSessionControl {
    let presentation: ProgramSessionToolbarPresentation
    let isEnabled: Bool
    let action: ProgramSessionAction
}

enum ProgramSessionControlPolicy {
    static func canStart(
        hasActiveSession: Bool,
        selectedProjectPath: String?,
        requiresConfirmedProject: Bool
    ) -> Bool {
        true // General sessions have no repository prerequisite.
    }
}

enum ProgramNoteControlPolicy {
    static func canStart(selectedProjectPath: String?) -> Bool {
        true
    }
}

struct ProgramNoteToolbarPresentation: Equatable {
    let title: String
    let help: String

    static func resolve(phase: MeetingNoteCoordinatorPhase) -> ProgramNoteToolbarPresentation {
        if phase == .cancelling {
            return ProgramNoteToolbarPresentation(
                title: "Retry cancellation",
                help: "Discard note"
            )
        }
        return phase.ownsForeground
            ? ProgramNoteToolbarPresentation(
                title: "Stop",
                help: "Stop and save"
            )
            : ProgramNoteToolbarPresentation(
                title: "Start Notetaker",
                help: "Record new note"
            )
    }
}

/// The notes library's notice for a Notetaker that failed before it had a
/// note, so the daemon's reason is not reduced to the notch's short label.
enum ProgramNoteStartFailurePresentation {
    static func message(for snapshot: MeetingNoteCoordinatorSnapshot) -> String? {
        guard snapshot.phase == .error, snapshot.noteID == nil,
              let detail = snapshot.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !detail.isEmpty
        else { return nil }
        return "Notetaker could not start: " + (detail.hasSuffix(".") ? detail : detail + ".")
    }
}

/// The Start/End session action: a white glass primary button. Each agent's
/// work style is set on its card in Settings (RR-522). RR-523: with no
/// session running, a click always opens the agent menu, as the Add project
/// menu does; choosing an agent starts it. While it opens that menu it shows
/// the Add project control's divider and chevron.
struct ProgramSessionPrimaryButton: View {
    let presentation: ProgramSessionToolbarPresentation
    let isEnabled: Bool
    let action: ProgramSessionAction
    @State private var isHovered = false
    @State private var isChoosingAgent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func activate() {
        switch action {
        case .end(let end): end()
        case .chooseAgent: isChoosingAgent.toggle()
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SharedActionButtonMetrics.cornerRadius, style: .continuous)
        Button(action: activate) {
            HStack(alignment: .center, spacing: 0) {
                RelaySwap(presentation.title, style: .text, alignment: .center) { title in
                    HStack(spacing: 6) {
                        LucideImage(presentation.icon, size: 14)
                            .accessibilityHidden(true)
                        Text(title)
                            .font(AppTypography.font(.primaryButton))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, SharedActionButtonMetrics.horizontalPadding)
                .frame(height: SharedActionButtonMetrics.controlHeight)
                if !action.agentOptions.isEmpty {
                    Rectangle()
                        .fill(GraphicalTheme.onPrimaryAction.opacity(ProgramAddProjectMenuMetrics.dividerOpacity))
                        .frame(
                            width: ProgramAddProjectMenuMetrics.dividerWidth,
                            height: SharedActionButtonMetrics.controlHeight
                        )
                    LucideImage(.chevronDown, size: 12)
                        .frame(
                            width: ProgramAddProjectMenuMetrics.disclosureWidth,
                            height: SharedActionButtonMetrics.controlHeight
                        )
                        .accessibilityHidden(true)
                }
            }
            // The button lightens a little under the pointer.
            .background(Color.white.opacity(isHovered ? 0.2 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .focusEffectDisabled(SettingsLayout.systemFocusEffectDisabled)
        .onHover { isHovered = $0 }
        .programButtonCursor(enabled: isEnabled)
        .accessibilityLabel(presentation.title)
        .accessibilityHint(action.agentOptions.isEmpty ? "" : "Choose Puck, Isabella, George or Sky to start.")
        .notchHint(presentation.help)
        .foregroundStyle(GraphicalTheme.onPrimaryAction)
        .background(shape.fill(BoardDarkSurfaceStyle.primaryActionFill))
        .clipShape(shape)
        // RR-622: across the white button's edge, where the dark bar shows it.
        .keyboardFocusRing(shape, isInset: false)
        .fixedSize()
        .animation(reduceMotion ? nil : RelayMotion.hover, value: isHovered)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isEnabled)
        .background {
            if case .chooseAgent(let agents, let start) = action {
                SettingsDropdownPresenter(isPresented: $isChoosingAgent, minWidth: 160, alignsTrailing: true) {
                    SessionAgentMenuOptions(agents: agents, start: start) { isChoosingAgent = false }
                }
            }
        }
        .onChange(of: action.agentOptions.isEmpty) { _, ending in
            if ending { isChoosingAgent = false }
        }
    }
}

private struct ProgramEditCapsuleButton: View {
    let presentation: ProgramEditButtonPresentation
    let action: () -> Void

    var body: some View {
        ProgramWorkspaceActionButton(
            title: "Edit",
            icon: .pencil,
            isEnabled: presentation.isEnabled,
            accessibilityLabel: presentation.accessibilityLabel,
            help: presentation.help,
            action: action,
            labelFont: .action
        )
    }
}

struct ProgramWorkspaceActionButton: View {
    let title: String
    let icon: LucideIcon?
    var prominence: SharedActionButtonProminence = .secondary
    var isEnabled = true
    let accessibilityLabel: String
    let help: String
    let action: () -> Void
    var labelFont: AppTypography.Role = .programAction
    var destructive = false

    var body: some View {
        SharedActionButtonChrome(
            prominence: destructive ? .danger : prominence,
            isEnabled: isEnabled,
            accessibilityLabel: accessibilityLabel,
            helpText: help,
            palette: palette,
            action: action,
            label: {
            HStack(alignment: .center, spacing: 6) {
                // Icons sit at 1em of the label.
                if let icon {
                    LucideImage(icon, size: AppTypography.definition(for: labelRole).size)
                }
                Text(title)
                    .font(AppTypography.font(labelRole))
                    .lineLimit(1)
            }
            }
        )
        .programButtonCursor(enabled: isEnabled)
    }

    private var labelRole: AppTypography.Role { prominence == .primary ? .primaryButton : labelFont }

    /// Kit buttons: destructive actions use the danger button.
    private var palette: SharedActionButtonPalette {
        if destructive { return .settingsDanger }
        return prominence == .primary ? .settingsPrimary : .settingsSecondary
    }
}

struct ProgramIconButton: View {
    let icon: LucideIcon
    let help: String
    let iconColor: Color
    let size: CGFloat
    let isEnabled: Bool
    let action: () -> Void

    init(
        icon: LucideIcon,
        help: String,
        iconColor: Color = ProgramBoardStyle.primaryText,
        size: CGFloat = 22,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.help = help
        self.iconColor = iconColor
        self.size = size
        self.isEnabled = isEnabled
        self.action = action
    }

    var body: some View {
        SharedActionButtonChrome(
            prominence: .icon,
            isEnabled: isEnabled,
            accessibilityLabel: help,
            helpText: help,
            palette: SharedActionButtonPalette(
                foreground: iconColor,
                fill: BoardDarkSurfaceStyle.cardActiveFill,
                stroke: SettingsSurfaceColor.focusRing
            ),
            action: action,
            label: {
                LucideImage(icon, size: 16)
                    .frame(width: size, height: size)
                    .accessibilityHidden(true)
            }
        )
        .programButtonCursor(enabled: isEnabled)
    }
}

private struct ProgramCardBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        BoardDarkSurfaceBackground(
            cornerRadius: cornerRadius,
            fill: BoardDarkSurfaceStyle.contentFill
        )
    }
}

private struct ProgramBoardDarkSurfaceBackground: View {
    let cornerRadius: CGFloat

    var body: some View {
        BoardDarkSurfaceBackground(
            cornerRadius: cornerRadius,
            fill: BoardDarkSurfaceStyle.panelFill,
            panelGlass: true
        )
    }
}

private struct ProgramInlineBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(AppTypography.font(.caption))
            .foregroundStyle(ProgramBoardStyle.secondaryText)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(BoardDarkSurfaceStyle.contentFill)
                    .overlay(
                        Capsule()
                            .stroke(BoardDarkSurfaceStyle.border, lineWidth: 1)
                    )
            )
            .fixedSize()
    }
}

/// A ticket card's one-word danger pill naming what is wrong; the tooltip
/// carries the full reason.
private struct ProgramIssuePill: View {
    static let height: CGFloat = 20
    let issue: ProgramCardIssue

    var body: some View {
        Text(issue.title)
            .font(AppTypography.font(.caption))
            .foregroundStyle(GraphicalTheme.dangerForeground)
            .lineLimit(1)
            .padding(.horizontal, GraphicalTheme.spaceXS)
            .frame(height: Self.height)
            .background(Capsule().fill(GraphicalTheme.dangerFill))
            .fixedSize()
            .accessibilityLabel(issue.detail)
    }
}

private struct ProgramBoardColumnChrome: ViewModifier {
    let theme: ParticleFieldRenderer.Theme?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceColumnHeight) private var columnHeight

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ProgramBoardLayout.panelHorizontalPadding)
            .padding(.vertical, ProgramBoardLayout.panelVerticalPadding)
            .frame(maxWidth: .infinity, minHeight: columnHeight, maxHeight: columnHeight, alignment: .topLeading)
            .background(ProgramBoardDarkSurfaceBackground(cornerRadius: BoardDarkSurfaceStyle.columnCornerRadius))
            .shadow(
                color: Self.shadowColor(for: theme),
                radius: BoardDarkSurfaceStyle.shadowRadius,
                x: 0,
                y: BoardDarkSurfaceStyle.shadowYOffset
            )
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: theme)
            .contentShape(Rectangle())
            .onTapGesture { }
    }

    static func shadowColor(for theme: ParticleFieldRenderer.Theme?) -> Color {
        switch theme {
        case .idle, .stt, .tts, nil:
            return Color.black.opacity(BoardDarkSurfaceStyle.shadowOpacity)
        }
    }
}

private extension View {
    func programColumnChrome(theme: ParticleFieldRenderer.Theme?) -> some View {
        modifier(ProgramBoardColumnChrome(theme: theme))
    }
}

private extension ProgramBoardLane {
    var redundantStateKeys: Set<String> {
        switch self {
        case .backlog:
            return ["backlog"]
        case .ready:
            return ["ready"]
        case .inProgress:
            return ["in_progress"]
        case .done:
            return ["done"]
        }
    }
}

enum ProgramBoardStyle {
    static let disabledTextNSColor = GraphicalTheme.neutral6NSColor
    static let neutralTextNSColor = GraphicalTheme.neutral10NSColor

    static let primaryText = GraphicalTheme.neutral10
    static let secondaryText = GraphicalTheme.neutral8
    static let mutedText = GraphicalTheme.neutral7
    static let disabledText = Color(nsColor: disabledTextNSColor)
    static let neutralText = Color(nsColor: neutralTextNSColor)
    static let red = GraphicalTheme.error
    static let green = Color(.sRGB, red: 52 / 255, green: 211 / 255, blue: 153 / 255, opacity: 1.0)
    /// The solid fill of the TrayIconActive asset, #FF9502.
    static let activeTrayOrange = Color(.sRGB, red: 255 / 255, green: 149 / 255, blue: 2 / 255, opacity: 1.0)
}
