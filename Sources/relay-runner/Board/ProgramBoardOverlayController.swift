import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceLatencyMetric: Equatable {
    let name: String
    let milliseconds: Int

    static func measure(
        _ name: String,
        from start: CFTimeInterval,
        to end: CFTimeInterval
    ) -> WorkspaceLatencyMetric {
        WorkspaceLatencyMetric(
            name: name,
            milliseconds: Int(((end - start) * 1000).rounded())
        )
    }

    static func duration(_ name: String, _ duration: CFTimeInterval) -> WorkspaceLatencyMetric {
        WorkspaceLatencyMetric(
            name: name,
            milliseconds: Int((duration * 1000).rounded())
        )
    }
}

private struct WorkspaceLatencyProbe {
    let recognizedAt: CFTimeInterval

    init(recognizedAt: CFTimeInterval?) {
        self.recognizedAt = recognizedAt ?? CACurrentMediaTime()
    }

    func log(_ name: String, at time: CFTimeInterval = CACurrentMediaTime()) {
        let metric = WorkspaceLatencyMetric.measure(name, from: recognizedAt, to: time)
        NSLog("[relay-runner] Workspace latency \(metric.name)=\(metric.milliseconds)ms")
    }

    func logDuration(_ name: String, duration: CFTimeInterval) {
        let metric = WorkspaceLatencyMetric.duration(name, duration)
        NSLog("[relay-runner] Workspace animation \(metric.name)=\(metric.milliseconds)ms")
    }
}

enum ProgramBoardLoadingState: Equatable {
    case idle
    /// A background update check while the board already shows its content.
    case refreshing
    /// The first load, while the skeleton stands in for the board.
    case loadingContent
}

final class BoardOverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// RR-622: the blocking ticket writes the Workspace runs off the main thread.
struct ProgramBoardTicketWrites {
    var create: (
        ProgramBoardCreateRequest, TicketWriter.WorkerSizingDefaults?, String?
    ) throws -> ProgramBoardCreateResult = {
        try ProgramBoardTicketCreator.create($0, workerSizingDefaults: $1, projectScopeToken: $2)
    }
    var edit: (
        ProgramBoardEditRequest, TicketWriter.WorkerSizingDefaults?, String?
    ) throws -> ProgramBoardEditResult = {
        try ProgramBoardTicketEditor.save($0, workerSizingDefaults: $1, projectScopeToken: $2)
    }
    var delete: (ProgramBoardDeleteRequest, String?) throws -> ProgramBoardDeleteResult = {
        try ProgramBoardTicketDeleter.delete($0, projectScopeToken: $1)
    }
    var move: (
        ProgramBoardDropRequest, TicketWriter.WorkerSizingDefaults?, String?
    ) throws -> ProgramBoardDropResult = {
        try ProgramBoardTicketMover.move($0, workerSizingDefaults: $1, projectScopeToken: $2)
    }
}

/// Unified Workspace overlay for single-repo and multi-repo work surfaces.
/// Ticket mutations resolve through the repo advertised by Program Manager
/// status, while project scope decides whether the Work tab shows one repo or
/// all discovered workspace repos.
final class ProgramBoardOverlayController {
    enum SessionControlAction: Equatable {
        case start(String?)
        case end
    }

    enum UtilityRouteUpgrade: Equatable {
        case none
        case workspace
    }

    struct WorkspaceOpening: Equatable {
        let showsWorkTab: Bool
        let showsTerminalTab: Bool
        let showsSettingsTab: Bool
        let initialTab: WorkspaceTab
        let projectScope: [String]
        let selectedProjectPath: String?
        let startsLoading: Bool
        let contentLoadBlocked: Bool
        let reloadsWork: Bool
    }

    private var panel: BoardOverlayPanel?
    /// Bumped by every open and close, so a reveal's pending detach never
    /// outlives the open that scheduled it.
    private var revealGeneration = 0
    private(set) var isVisible = false
    private(set) var isSuspendedForExternalWindow = false
    private var dismissInFlight = false
    private var lastSelectedTab: WorkspaceTab = .work
    private weak var revealContainer: BoardRevealContainerView?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var updateCheckTask: Task<Void, Never>?
    private var contentLoadBlocked = false
    private let diagnostics: RelayDiagnostics
    private let model: ProgramBoardViewModel
    private let workspace = WorkspaceViewModel()
    /// The board's project filter when the Workspace last closed, kept so the
    /// next open shows the same selection.
    private var rememberedSelection: RememberedProjectSelection?
    private var themeResolver: (() -> ParticleFieldRenderer.Theme?)?
    private var projectScopeProvider: () -> [String] = { [] }
    private var generalContextProvider: () -> Bool = { true }
    private var contextPathProvider: () -> String? = { nil }
    private var noSessionHandler: (() -> Void)?
    private var loadingStateHandler: ((ProgramBoardLoadingState) -> Void)?
    private var addExistingProjectHandler: (() -> Void)?
    private var createProjectHandler: (() -> Void)?
    private var startSessionHandler: ((SessionAgent) -> Void)?
    private var endSessionHandler: (() -> Void)?
    private var startNoteTakerHandler: ((String) -> Bool)?
    private var stopNoteTakerHandler: (() -> Void)?
    private var interruptedNoteProvider: () async -> [MeetingNoteRecoveryOffer] = { [] }
    private var resolveInterruptedNoteHandler: (
        (String, MeetingNoteRecoveryResolution, STTModel?) async throws -> MeetingNoteCoordinatorSnapshot
    )?
    private var resumeRecoveredNoteHandler: (() async throws -> MeetingNoteCoordinatorSnapshot)?
    private var sessionActiveProvider: () -> Bool = { false }
    private var runningSessionPathsProvider: () -> [String] = { [] }
    private var sessionProvider: () -> GeneralConfig.AgentProvider = { .codex }
    private var noteCaptureSnapshotProvider: () -> MeetingNoteCoordinatorSnapshot = {
        MeetingNoteCoordinatorSnapshot(
            phase: .idle,
            noteID: nil,
            project: nil,
            liveHypothesisCount: 0,
            durableSegmentCount: 0,
            syncState: nil,
            errorMessage: nil
        )
    }
    private var requiresConfirmedProjectProvider: () -> Bool = {
        ProjectRegistryV2Rollout.isEnabled()
    }
    private var projectScopeTokenProvider: (String) -> String? = { _ in nil }
    /// RR-622: the daemon-backed ticket writes; tests replace them.
    var ticketWrites = ProgramBoardTicketWrites()
    private let ticketWriteQueue = DispatchQueue(
        label: "relay-runner.board.ticket-writes",
        qos: .userInitiated
    )
    private var workerSizingDefaultsProvider: () -> TicketWriter.WorkerSizingDefaults? = { nil }
    private var settingsContentProvider: (() -> AnyView?)?
    private var terminalContentProvider: ((String?) -> AnyView?)?
    private var terminalHasFocusProvider: () -> Bool = { false }
    private var terminalFocusHandler: (() -> Void)?
    private var finishSetupHandler: (() -> Void)?
    /// RR-566: how long the Workspace waits for a board that has never
    /// loaded before it shows the failure, so it never loads for ever.
    var firstLoadTimeout: TimeInterval = 15
    private var firstLoadDeadline: Task<Void, Never>?
    private var themePollTimer: Timer?
    private var statusPollTimer: Timer?
    /// The scoped ticket files last seen by the activity poll (RR-471).
    private var boardFileRevisions: [String: WorkspaceActivitySnapshotStore.FileRevision]?
    private var boardChangeRefreshTask: Task<Void, Never>?
    private var boardRouteResolver: () -> ProjectResolver.BoardRoute
    private var spaceChangeObserver: NSObjectProtocol?
    /// A three-finger swipe up into Mission Control (or App Exposé / Show
    /// Desktop) dismisses the docked Workspace too. A detached window takes
    /// part in Mission Control like any other.
    private lazy var missionControlObserver = MissionControlObserver(onShow: { [weak self] in
        self?.hideIfDocked()
    })

    init(
        boardRouteResolver: @escaping () -> ProjectResolver.BoardRoute = ProjectResolver.resolveBoardRoute,
        diagnostics: RelayDiagnostics = .shared,
        model: ProgramBoardViewModel? = nil
    ) {
        self.boardRouteResolver = boardRouteResolver
        self.diagnostics = diagnostics
        self.model = model ?? ProgramBoardViewModel(diagnostics: diagnostics)
        // A three-finger swipe to another Space dismisses the docked
        // Workspace, which otherwise follows the user onto every Space.
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hideIfDocked()
        }
        self.model.workCardCenter = { [weak self] itemID in
            self?.mountedWorkCardCenter(itemID: itemID)
        }
    }

    /// RR-622: where a ticket's card sits on the board now, so a released
    /// card can travel to it.
    private func mountedWorkCardCenter(itemID: String) -> CGPoint? {
        func card(in view: NSView) -> ProgramWorkCardDragEventView? {
            if let card = view as? ProgramWorkCardDragEventView {
                return card.workItemID == itemID && !card.isLeaving ? card : nil
            }
            for subview in view.subviews {
                if let found = card(in: subview) { return found }
            }
            return nil
        }
        guard let content = panel?.contentView, let card = card(in: content) else { return nil }
        let center = card.convert(CGPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil)
        return model.boardLocation(fromWindowLocation: center)
    }

    func setThemeResolver(_ resolver: @escaping () -> ParticleFieldRenderer.Theme?) {
        self.themeResolver = resolver
    }

    @MainActor
    func setUpdater(_ updater: RelayUpdaterController?) {
        workspace.updater = updater
        updater?.dismissWorkspaceForUpdate = { [weak self] in
            self?.suspendForExternalWindow()
        }
    }

    func setProjectScopeProvider(_ provider: @escaping () -> [String]) {
        projectScopeProvider = provider
    }

    func setGeneralContextProvider(_ provider: @escaping () -> Bool) { generalContextProvider = provider }
    func setContextPathProvider(_ provider: @escaping () -> String?) { contextPathProvider = provider }

    func setBoardRouteResolver(_ resolver: @escaping () -> ProjectResolver.BoardRoute) {
        boardRouteResolver = resolver
    }

    func setNoSessionHandler(_ handler: @escaping () -> Void) {
        self.noSessionHandler = handler
    }

    /// RR-566: RR-565's readiness, so a board that can't load names the
    /// setup it is waiting on, and the step that fixes it.
    func setSetupHandlers(
        blocker: @escaping () -> WorkspaceSetupBlocker?,
        finishSetup: @escaping () -> Void
    ) {
        model.setupBlocker = blocker
        finishSetupHandler = finishSetup
    }

    func setLoadingStateHandler(_ handler: @escaping (ProgramBoardLoadingState) -> Void) {
        self.loadingStateHandler = handler
    }

    func setProjectManagementHandlers(
        addExisting: @escaping () -> Void,
        create: @escaping () -> Void
    ) {
        addExistingProjectHandler = addExisting
        createProjectHandler = create
    }

    func setStartSessionHandler(_ handler: @escaping (SessionAgent) -> Void) {
        self.startSessionHandler = handler
    }

    func setEndSessionHandler(_ handler: @escaping () -> Void) {
        self.endSessionHandler = handler
    }

    func setNoteTakerHandlers(
        start: @escaping (String) -> Bool,
        stop: @escaping () -> Void
    ) {
        startNoteTakerHandler = start
        stopNoteTakerHandler = stop
    }

    func setNoteRecoveryHandlers(
        offers: @escaping () async -> [MeetingNoteRecoveryOffer],
        resolve: @escaping (
            String,
            MeetingNoteRecoveryResolution,
            STTModel?
        ) async throws -> MeetingNoteCoordinatorSnapshot,
        resume: @escaping () async throws -> MeetingNoteCoordinatorSnapshot
    ) {
        interruptedNoteProvider = offers
        resolveInterruptedNoteHandler = resolve
        resumeRecoveredNoteHandler = resume
    }

    func setSessionActiveProvider(_ provider: @escaping () -> Bool) {
        self.sessionActiveProvider = provider
    }

    func setRunningSessionPathsProvider(_ provider: @escaping () -> [String]) {
        self.runningSessionPathsProvider = provider
    }

    func setSessionProvider(_ provider: @escaping () -> GeneralConfig.AgentProvider) {
        self.sessionProvider = provider
    }

    func setNoteCaptureSnapshotProvider(
        _ provider: @escaping () -> MeetingNoteCoordinatorSnapshot
    ) {
        noteCaptureSnapshotProvider = provider
    }

    func setRequiresConfirmedProjectProvider(_ provider: @escaping () -> Bool) {
        requiresConfirmedProjectProvider = provider
    }

    func setProjectScopeTokenProvider(_ provider: @escaping (String) -> String?) {
        projectScopeTokenProvider = provider
        model.setNoteFetcher { _ in
            await Self.fetchProjectNotes(repoPaths: [GlobalNoteStore.repositoryPath], scopeTokenProvider: { _ in nil })
        }
        model.noteChat.setAnswer { scope, messages in
            let note: String?
            let repoPath: String
            switch scope {
            case .library:
                note = nil
                repoPath = GlobalNoteStore.repositoryPath
            case .note(let noteID, let projectPath):
                note = noteID
                repoPath = projectPath
            }
            let token = GlobalNoteStore.requestPath(repoPath).isEmpty ? nil : provider(repoPath)
            return try await OrchestratorClient.chatAboutNotes(
                note: note, messages: messages, repoPath: repoPath, projectScopeToken: token
            ).reply
        }
    }

    func setWorkerSizingDefaultsProvider(_ provider: @escaping () -> TicketWriter.WorkerSizingDefaults?) {
        self.workerSizingDefaultsProvider = provider
    }

    func setSettingsContentProvider(_ provider: @escaping () -> AnyView?) {
        self.settingsContentProvider = provider
    }

    func setTerminalContentProvider(_ provider: @escaping (String?) -> AnyView?) {
        terminalContentProvider = provider
    }

    func setTerminalFocusProvider(
        hasFocus: @escaping () -> Bool,
        focus: @escaping () -> Void
    ) {
        terminalHasFocusProvider = hasFocus
        terminalFocusHandler = focus
    }

    static func fetchProjectNotes(
        repoPaths: [String],
        scopeTokenProvider: (String) -> String?,
        fetchPage: (
            _ repoPath: String,
            _ projectScopeToken: String?,
            _ limit: Int,
            _ after: String?
        ) async throws -> RelayProjectNoteListResponse = { repoPath, token, limit, after in
            try await OrchestratorClient.fetchProjectNotes(
                repoPath: repoPath,
                projectScopeToken: token,
                limit: limit,
                after: after
            )
        }
    ) async -> ProgramBoardNoteLoadResult {
        let pageSize = 100
        var notes: [ProgramBoardNoteItem] = []
        var failedProjectPaths: [String] = []
        var failureMessages: [String] = []
        for repoPath in repoPaths {
            let projectName = URL(fileURLWithPath: repoPath).lastPathComponent
            do {
                let scopeToken = scopeTokenProvider(repoPath)
                var projectNotes: [ProgramBoardNoteItem] = []
                var after: String?
                var cursors = Set<String>()
                while true {
                    let response = try await fetchPage(repoPath, scopeToken, pageSize, after)
                    projectNotes.append(contentsOf: response.notes.map { card in
                        ProgramBoardNoteItem(
                            card: card,
                            projectName: projectName,
                            projectPath: card.repositoryPath ?? repoPath,
                            sync: response.sync
                        )
                    })
                    guard response.hasMore else { break }
                    guard let nextCursor = response.nextCursor,
                          !nextCursor.isEmpty,
                          cursors.insert(nextCursor).inserted else {
                        throw OrchestratorClientError.decodeFailed(
                            "Project note catalog returned an invalid pagination cursor."
                        )
                    }
                    after = nextCursor
                }
                notes.append(contentsOf: projectNotes)
            } catch {
                failedProjectPaths.append(repoPath)
                failureMessages.append(Self.noteLoadFailureMessage(
                    repoPath: repoPath, projectName: projectName, error: error
                ))
            }
        }
        let errorMessage = failureMessages.isEmpty ? nil : failureMessages.joined(separator: " ")
        return ProgramBoardNoteLoadResult(notes: notes, errorMessage: errorMessage, failedProjectPaths: failedProjectPaths)
    }

    /// Names the library that failed and the daemon's own reason when it sent
    /// one, so a store conflict reads as itself rather than as a missing list.
    static func noteLoadFailureMessage(repoPath: String, projectName: String, error: Error) -> String {
        let reason = (error as? OrchestratorClientError)?.daemonErrorMessage ?? error.localizedDescription
        let sentence = reason.hasSuffix(".") ? reason : reason + "."
        return repoPath == GlobalNoteStore.repositoryPath
            ? "Could not load your notes: \(sentence)"
            : "Could not load notes for \(projectName): \(sentence)"
    }

    static func sessionControlAction(
        hasActiveSession: Bool,
        selectedProjectPath: String?
    ) -> SessionControlAction {
        hasActiveSession ? .end : .start(selectedProjectPath)
    }

    struct RememberedProjectSelection: Equatable {
        let paths: [String]
        let contextPath: String?
        let isGeneralContext: Bool
    }

    /// The selection to restore on reopening: the one the Workspace closed
    /// with, "all projects" included, unless the session moved to another
    /// context meanwhile, which picks its own project as before.
    static func reopenedProjectSelection(
        remembered: RememberedProjectSelection?,
        contextPath: String?,
        isGeneralContext: Bool
    ) -> [String]? {
        guard let remembered,
              remembered.isGeneralContext == isGeneralContext,
              remembered.contextPath == contextPath
        else { return nil }
        return remembered.paths
    }

    static func workspaceOpening(
        route: ProjectResolver.BoardRoute,
        initialTab: WorkspaceTab,
        hasTerminalTab: Bool,
        hasSettingsTab: Bool,
        hasCachedSnapshot: Bool,
        activityProjectPaths: [String],
        showsRegisteredProjectCatalog: Bool = false,
        generalContext: Bool = false
    ) -> WorkspaceOpening? {
        let showsWorkTab: Bool
        let projectScope: [String]
        let selectedProjectPath: String?
        let requestedTab: WorkspaceTab

        switch route {
        case .project(let project):
            let path = project.repoPath.path
            showsWorkTab = true
            projectScope = Self.projectScope(
                for: route,
                activityProjectPaths: activityProjectPaths,
                showsRegisteredProjectCatalog: showsRegisteredProjectCatalog
            )
            // The built-in general-tasks project opens on every project's
            // tickets; the user narrows it with the Projects filter.
            selectedProjectPath = ProgramBoardProjectPath.isGeneralTasks(path) ? nil : path
            requestedTab = initialTab
        case .programBoard:
            showsWorkTab = true
            projectScope = activityProjectPaths
            selectedProjectPath = nil
            requestedTab = initialTab
        case .unavailable:
            showsWorkTab = true
            projectScope = activityProjectPaths
            selectedProjectPath = nil
            requestedTab = initialTab
        }

        let normalizedTab = WorkspaceViewModel.normalized(
            requestedTab,
            showsWorkTab: showsWorkTab,
            showsTerminalTab: hasTerminalTab,
            showsSettingsTab: hasSettingsTab
        )
        let hasProjectRoute: Bool
        if case .unavailable = route { hasProjectRoute = false } else { hasProjectRoute = true }
        let reloadsWork = hasProjectRoute && !generalContext
        let blocksContent = normalizedTab == .work && reloadsWork && !hasCachedSnapshot
        return WorkspaceOpening(
            showsWorkTab: showsWorkTab,
            showsTerminalTab: hasTerminalTab,
            showsSettingsTab: hasSettingsTab,
            initialTab: normalizedTab,
            projectScope: projectScope,
            selectedProjectPath: selectedProjectPath,
            startsLoading: blocksContent,
            contentLoadBlocked: blocksContent,
            reloadsWork: reloadsWork
        )
    }

    static func utilityRouteUpgrade(
        isVisible: Bool,
        showsWorkTab: Bool,
        route: ProjectResolver.BoardRoute
    ) -> UtilityRouteUpgrade {
        guard isVisible, !showsWorkTab else { return .none }
        switch route {
        case .project, .programBoard:
            return .workspace
        case .unavailable:
            return .none
        }
    }

    /// Installs the Workspace's key handling for a key-monitoring status
    /// (`PermissionKind.keyMonitoringStatus`). The in-app monitor needs no
    /// permission; Esc from other apps waits for a global key grant (RR-517).
    func installKeyMonitors(keyMonitoring: PermissionStatus) {
        installLocalKeyMonitor()
        if keyMonitoring == .granted { installGlobalDismissHotkey() }
    }

    var hasLocalKeyMonitor: Bool { localMonitor != nil }
    var hasGlobalKeyMonitor: Bool { globalMonitor != nil }

    func installGlobalDismissHotkey() {
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                self?.handle(event)
            }
        }
        installLocalKeyMonitor()
    }

    /// Esc and Command-T/W while Relay Runner is in front. Local monitors
    /// need no privacy permission, so this is installed unconditionally.
    func installLocalKeyMonitor() {
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if self?.handlePMTabShortcut(event) == true { return nil }
                if self?.handleCloseWindowShortcut(event) == true { return nil }
                self?.handle(event)
                return event
            }
        }
    }

    /// RR-564: Command-W hides the detached Workspace straight away, unless
    /// the Terminal tab already used it to close an agent tab (RR-472).
    private func handleCloseWindowShortcut(_ event: NSEvent) -> Bool {
        guard isVisible, let panel, event.window === panel,
              panel.presentation == .detached,
              PMTabShortcut(event: event) == .close else { return false }
        close(.closeShortcut)
        return true
    }

    /// RR-472: set by the app; performs a routed Command-T / Command-W.
    var pmTabShortcutHandler: ((PMTabShortcut, Bool) -> Bool)?

    private func handlePMTabShortcut(_ event: NSEvent) -> Bool {
        guard isVisible, let panel, event.window === panel,
              let shortcut = PMTabShortcut(event: event),
              let handler = pmTabShortcutHandler else { return false }
        return handler(shortcut, workspace.selectedTab == .terminal)
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if event.keyCode == 53,
               isVisible,
               workspace.selectedTab.allowsEscapeDismissal(
                   terminalHasFocus: terminalHasFocusProvider()
               ) {
                let action: () -> Void
                if model.noteBodyModal != nil {
                    action = { [weak self] in self?.model.closeViewedDetail() }
                } else if model.editing != nil {
                    action = { [weak self] in self?.cancelEdit() }
                } else if model.creating != nil {
                    action = { [weak self] in self?.cancelCreate() }
                } else if model.spikeFollowupBatch != nil {
                    action = { [weak self] in self?.model.spikeFollowupBatch = nil }
                } else if model.selectedNoteDetail != nil {
                    action = { [weak self] in self?.closeNote() }
                } else if model.selectedTicketDetail != nil {
                    action = { [weak self] in self?.model.clearSelectedTicket() }
                } else {
                    return
                }
                DispatchQueue.main.async(execute: action)
            }
        default:
            break
        }
    }

    deinit {
        if let o = spaceChangeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        updateCheckTask?.cancel()
        boardChangeRefreshTask?.cancel()
        model.cancelReload()
        themePollTimer?.invalidate()
        statusPollTimer?.invalidate()
    }

    @discardableResult
    func toggle(recognizedAt: CFTimeInterval? = nil) -> Bool {
        if isVisible {
            // RR-586: a detached Workspace that is covered, minimised or on
            // another Space comes forward; only an exposed one docks away.
            if toggleExposureAction() == .raise {
                bringDetachedWindowForward(activating: true)
                return true
            }
            hide(recognizedAt: recognizedAt)
            return true
        }
        return show(recognizedAt: recognizedAt)
    }

    private func toggleExposureAction() -> WorkspaceToggleExposure.Action {
        guard let panel else { return .dock }
        return WorkspaceToggleExposure.action(
            isDetached: panel.presentation == .detached,
            isMiniaturized: panel.isMiniaturized,
            isOnActiveSpace: panel.isOnActiveSpace,
            isFullScreen: panel.isFullScreen,
            appIsActive: NSApp.isActive,
            panelIsKeyOrMain: panel.isKeyWindow || panel.isMainWindow,
            panelNumber: panel.windowNumber,
            panelBounds: WorkspaceToggleExposure.listBounds(forFrame: panel.frame),
            ownPID: ProcessInfo.processInfo.processIdentifier,
            windows: WorkspaceToggleExposure.onScreenWindows()
        )
    }

    @discardableResult
    func show(recognizedAt: CFTimeInterval? = nil) -> Bool {
        show(initialTab: lastSelectedTab, recognizedAt: recognizedAt)
    }

    /// `activating` also makes Relay Runner the active app, so a window
    /// raised from behind another app stays in front (the session wheel).
    @discardableResult
    func showWork(activating: Bool = false) -> Bool {
        if isVisible {
            selectWorkspaceTab(.work)
            bringDetachedWindowForward(activating: activating)
            return true
        }
        return show(initialTab: .work)
    }

    /// RR-614: the rule that shows the lane header's "Create new ticket" button.
    var canCreateTicket: Bool { !model.projectTargets.isEmpty }

    /// RR-614: the session wheel's New ticket: opens Work, then the lane
    /// header plus button's create-ticket modal for the project it shows.
    @discardableResult
    func showCreateTicket(activating: Bool = false) -> Bool {
        guard canCreateTicket, showWork(activating: activating) else { return false }
        beginCreate(in: .backlog)
        return model.creating != nil
    }

    @discardableResult
    private func show(
        initialTab: WorkspaceTab,
        recognizedAt: CFTimeInterval? = nil
    ) -> Bool {
        if resumeAfterExternalWindow(initialTab: initialTab) { return true }
        guard !isVisible else { return true }
        let probe = WorkspaceLatencyProbe(recognizedAt: recognizedAt)
        let settingsContent = settingsContentProvider?()
        let route = boardRouteResolver()
        let activityProjectPaths = projectScopeProvider()
        let showsRegisteredProjectCatalog = requiresConfirmedProjectProvider()
        let terminalAvailable = terminalContentProvider != nil
        let hasCachedSnapshot = model.snapshot != nil && model.projectPaths == Self.projectScope(
            for: route,
            activityProjectPaths: activityProjectPaths,
            showsRegisteredProjectCatalog: showsRegisteredProjectCatalog
        )
        guard let opening = Self.workspaceOpening(
            route: route,
            initialTab: initialTab,
            hasTerminalTab: terminalAvailable,
            hasSettingsTab: settingsContent != nil,
            hasCachedSnapshot: hasCachedSnapshot,
            activityProjectPaths: activityProjectPaths,
            showsRegisteredProjectCatalog: showsRegisteredProjectCatalog,
            generalContext: generalContextProvider()
        ) else {
            noSessionHandler?()
            return false
        }
        present(opening: opening, settingsContent: settingsContent, probe: probe)
        return true
    }

    /// RR-471: loads the board while the Workspace is hidden, at launch and at
    /// session start, so the first open shows content instead of the loading
    /// sketch. It never reports to the notch or the reveal loader. Returns
    /// false while there is no project route to load yet, so the caller can
    /// retry once the activity poll resolves one.
    @discardableResult
    func warmUp() -> Bool {
        // An open or suspended Workspace loads through its own update check.
        guard !isVisible, !isSuspendedForExternalWindow else { return true }
        let route = boardRouteResolver()
        if case .unavailable = route { return false }
        // The general context has no Work board to load.
        guard !generalContextProvider() else { return true }
        model.setProjectScope(
            Self.projectScope(
                for: route,
                activityProjectPaths: projectScopeProvider(),
                showsRegisteredProjectCatalog: requiresConfirmedProjectProvider()
            ),
            selectedProjectPaths: model.selectedProjectPaths
        )
        model.reloadIfIdle(inBackground: true)
        return true
    }

    /// RR-471: the activity poll's view of every scoped ticket file. A change
    /// means a board write landed, so an open Work tab refreshes now rather
    /// than on its next 10 s poll. The first observation is not a change.
    func boardFilesDidChange(_ revisions: [String: WorkspaceActivitySnapshotStore.FileRevision]) {
        let previous = boardFileRevisions
        boardFileRevisions = revisions
        guard Self.boardChangeRefreshesDashboard(
            previous: previous,
            current: revisions,
            isVisible: isVisible,
            selectedTab: workspace.selectedTab,
            isEditing: model.editing != nil
        ) else { return }
        refreshAfterBoardChange()
    }

    static func boardChangeRefreshesDashboard(
        previous: [String: WorkspaceActivitySnapshotStore.FileRevision]?,
        current: [String: WorkspaceActivitySnapshotStore.FileRevision],
        isVisible: Bool,
        selectedTab: WorkspaceTab,
        isEditing: Bool
    ) -> Bool {
        guard let previous, previous != current, isVisible else { return false }
        return statusPollRefreshesDashboard(selectedTab: selectedTab, isEditing: isEditing)
    }

    private func refreshAfterBoardChange() {
        guard let inFlight = model.inFlightReloadTask else {
            boardChangeRefreshTask = nil
            checkForUpdates(inBackground: model.snapshot != nil, sweepsReadyTickets: false)
            return
        }
        // That fetch may have read the board before this write landed, so
        // refresh once more when it finishes.
        boardChangeRefreshTask?.cancel()
        boardChangeRefreshTask = Task { @MainActor [weak self] in
            await inFlight.value
            guard !Task.isCancelled, let self, self.isVisible else { return }
            self.refreshAfterBoardChange()
        }
    }

    private static func projectScope(
        for route: ProjectResolver.BoardRoute,
        activityProjectPaths: [String],
        showsRegisteredProjectCatalog: Bool
    ) -> [String] {
        let paths: [String]
        switch route {
        case .project(let project):
            let activePath = project.repoPath.path
            if showsRegisteredProjectCatalog,
               activityProjectPaths.contains(activePath) {
                paths = activityProjectPaths
            } else {
                paths = [activePath]
            }
        case .programBoard:
            paths = activityProjectPaths
        case .unavailable:
            paths = []
        }
        return ProgramBoardProjectPath.deduplicated(paths)
    }

    static func refreshedProjectSelection(
        route: ProjectResolver.BoardRoute,
        currentSelection: String?,
        projectScope: [String],
        committedContextPath: String? = nil,
        preserveProjectSelection: Bool = true
    ) -> String? {
        let projectScope = ProgramBoardProjectPath.deduplicated(projectScope)
        // Nil is an explicit All Projects inspection, independent of execution context.
        guard let currentSelection else { return nil }
        if preserveProjectSelection,
           let scopedPath = projectScope.first(where: {
               ProgramBoardProjectPath.matches($0, currentSelection)
           }) {
            return scopedPath
        }
        if let committedContextPath,
           let scopedPath = projectScope.first(where: {
               ProgramBoardProjectPath.matches($0, committedContextPath)
           }) {
            return scopedPath
        }
        if case .project(let project) = route {
            let activePath = project.repoPath.path
            return projectScope.first {
                ProgramBoardProjectPath.matches($0, activePath)
            }
        }
        return nil
    }

    /// Several selected projects are explicit board filters, so a refresh keeps
    /// the ones still in scope. A single selection follows the context rules.
    static func refreshedProjectSelections(
        route: ProjectResolver.BoardRoute,
        currentSelections: [String],
        projectScope: [String],
        committedContextPath: String? = nil,
        preserveProjectSelection: Bool = true
    ) -> [String] {
        let projectScope = ProgramBoardProjectPath.deduplicated(projectScope)
        if currentSelections.count > 1 {
            return projectScope.filter { ProgramBoardProjectPath.contains(currentSelections, $0) }
        }
        return refreshedProjectSelection(
            route: route,
            currentSelection: currentSelections.first,
            projectScope: projectScope,
            committedContextPath: committedContextPath,
            preserveProjectSelection: preserveProjectSelection
        ).map { [$0] } ?? []
    }

    func refreshProjectScopeAfterRegistryChange() {
        guard isVisible else { return }
        guard workspace.showsWorkTab else {
            refreshRouteIfNeeded()
            return
        }
        updateCheckTask?.cancel()
        updateCheckTask = nil
        model.cancelReload()
        // A registry change keeps the projects the user picked to filter the
        // board. The context poll moves the selection when the session's
        // project changes.
        checkForUpdates(inBackground: model.snapshot != nil)
    }

    func refreshRouteIfNeeded() {
        guard isVisible, !workspace.showsWorkTab else { return }
        let route = boardRouteResolver()
        guard Self.utilityRouteUpgrade(
            isVisible: isVisible,
            showsWorkTab: workspace.showsWorkTab,
            route: route
        ) == .workspace else {
            return
        }
        let initialTab = workspace.selectedTab
        close(.closeButton)
        show(initialTab: initialTab)
    }

    private func present(
        opening: WorkspaceOpening,
        settingsContent: AnyView?,
        probe: WorkspaceLatencyProbe
    ) {
        workspace.configure(
            showsWorkTab: opening.showsWorkTab,
            showsTerminalTab: opening.showsTerminalTab,
            showsSettingsTab: opening.showsSettingsTab,
            initialTab: opening.initialTab
        )
        lastSelectedTab = workspace.selectedTab

        let p = panel ?? makePanel()
        // RR-622: a reopen while a detached window is still closing (its
        // tabs leaving, or the window flying back to the notch) keeps the
        // window and returns it to the frame it left.
        let returningContainer: BoardRevealContainerView? = dismissInFlight && p.presentation == .detached
            ? (p.contentView as? BoardRevealContainerView).flatMap { $0 === revealContainer ? $0 : nil }
            : nil
        let screen = currentMouseScreen()
        if returningContainer == nil {
            p.returnToDocked()
            if let screen {
                p.reframeDocked(to: Self.dockedFrame(on: screen))
            }
        }
        // The content first shows as the window detaches, so it is laid out
        // as a window from the start.
        workspace.isDetached = true

        refreshContextPresentation()
        if let remembered = Self.reopenedProjectSelection(
            remembered: rememberedSelection,
            contextPath: workspace.contextPath,
            isGeneralContext: workspace.isGeneralContext
        ) {
            model.setProjectScope(opening.projectScope, selectedProjectPaths: remembered)
        } else {
            model.setProjectScope(opening.projectScope, selectedProjectPath: opening.selectedProjectPath)
            if !workspace.isGeneralContext, let path = workspace.contextPath,
               !ProgramBoardProjectPath.isGeneralTasks(path) {
                model.selectProject(path: path)
            }
        }
        contentLoadBlocked = opening.contentLoadBlocked
        model.prepareForOpening()
        model.theme = themeResolver?()
        model.hasActiveSession = sessionActiveProvider()
        model.runningSessionPaths = runningSessionPathsProvider()
        model.sessionProvider = sessionProvider()
        model.noteCaptureSnapshot = noteCaptureSnapshotProvider()

        let contentFrame = NSRect(origin: .zero, size: p.frame.size)
        let displayGeometry = screen.map(NotchStatusDisplayGeometry.init(screen:))
            ?? NotchStatusDisplayGeometry(screenFrame: p.frame)
        let container: BoardRevealContainerView
        if let returningContainer {
            container = returningContainer
        } else if let cachedContainer = p.contentView as? BoardRevealContainerView,
                  cachedContainer.canReuse(displayGeometry: displayGeometry) {
            if dismissInFlight {
                // RR-622: caught closing under the notch, the surface opens
                // again from the frame it has reached.
                cachedContainer.prepareForReopening(startsLoading: opening.startsLoading)
            } else {
                cachedContainer.prepareForOpening(startsLoading: opening.startsLoading)
            }
            container = cachedContainer
        } else {
            let hosting = BoardOverlayHostingView(rootView: ProgramBoardOverlayView(
                model: model,
                workspace: workspace,
                settingsContent: settingsContent,
                terminalContent: { [weak self] projectPath in
                    self?.terminalContentProvider?(projectPath)
                },
                onDismiss: { [weak self] in self?.hide() },
                onWorkspaceTabChange: { [weak self] tab in self?.workspaceTabDidChange(tab) },
                onRefresh: { [weak self] in self?.retryLoad() },
                onCreateDiagnostics: { [weak self] in self?.exportSupportBundle() },
                onFinishSetup: { [weak self] in self?.finishSetupHandler?() },
                onAddExistingProject: { [weak self] in self?.addExistingProjectHandler?() },
                onCreateProject: { [weak self] in self?.createProjectHandler?() },
                onStartSession: { [weak self] agent in self?.startSession(agent) },
                onEndSession: { [weak self] in self?.endSession() },
                onStartNoteTaker: { [weak self] in self?.startNoteTaker() },
                onStopNoteTaker: { [weak self] in self?.stopNoteTaker() },
                onNotesRefresh: { [weak self] in await self?.refreshNotes() },
                onNoteOpen: { [weak self] note in self?.openNote(note) },
                onNoteClose: { [weak self] in self?.closeNote() },
                onNoteDelete: { [weak self] note in self?.deleteNote(note) },
                onNoteMetadataRetry: { [weak self] note in self?.retryNoteMetadata(note) },
                onNoteRecovery: { [weak self] resolution, transcriptionModel in
                    self?.resolveSelectedNoteRecovery(resolution, transcriptionModel: transcriptionModel)
                },
                onResumeRecoveredNote: { [weak self] in self?.resumeSelectedRecoveredNote() },
                onCreateStart: { [weak self] lane in self?.beginCreate(in: lane) },
                onCreateCommit: { [weak self] request in self?.commitCreate(request) },
                onCreateCancel: { [weak self] in self?.cancelCreate() },
                onEditStart: { [weak self] detail in self?.beginEdit(detail: detail) },
                onEditCommit: { [weak self] request in self?.commitEdit(request) },
                onEditCancel: { [weak self] in self?.cancelEdit() },
                onDelete: { [weak self] request in self?.handleDelete(request) },
                onChooseTicketImages: { [weak self] completion in
                    self?.chooseTicketImages(completion: completion)
                },
                onSpikeFollowupStart: { [weak self] detail in self?.beginSpikeFollowups(detail) },
                onSpikeFollowupReview: { [weak self] batch, proposal, decision, updates in
                    self?.reviewSpikeFollowup(
                        batch: batch,
                        proposal: proposal,
                        decision: decision,
                        updates: updates
                    )
                },
                onSpikeFollowupClose: { [weak self] in self?.model.spikeFollowupBatch = nil },
                onDrop: { [weak self] item, sourceLane, targetLane in
                    self?.handleDrop(item: item, from: sourceLane, to: targetLane)
                }
            ))
            hosting.frame = contentFrame
            hosting.autoresizingMask = [.width, .height]
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            // The window is the Workspace surface: neither the notch nor a
            // detached window's title bar insets it.
            hosting.safeAreaRegions = []

            container = BoardRevealContainerView(
                frame: contentFrame,
                contentView: hosting,
                displayGeometry: displayGeometry,
                startsLoading: opening.startsLoading
            )
            container.autoresizingMask = [.width, .height]
            p.contentView = container
        }
        if returningContainer == nil {
            container.setDetached(false, animated: false)
            // Laid out once, now, at the size it detaches to, so the drop that
            // follows the reveal never stops for a layout.
            container.holdContentSize(detachTarget(for: p).size)
        } else {
            // Called off before this turn ends, so the flight's own finish
            // can no longer dock the window and start the dismiss.
            p.cancelDocking { [weak container] in
                container?.releaseContentSize()
            }
        }
        p.orderFrontRegardless()
        probe.log("command_to_first_visible_shell")
        probe.logDuration(
            "reveal_duration",
            duration: BoardRevealTransitionTiming.revealAnimationDuration
        )
        panel = p
        revealContainer = container
        dismissInFlight = false
        isVisible = true
        workspace.isClosing = false
        revealGeneration += 1
        let generation = revealGeneration
        missionControlObserver.start()
        updatePanelKeyEligibility()
        let reveals = returningContainer == nil
        DispatchQueue.main.async { [weak self, weak container] in
            // RR-566: a close before this turn already started the dismiss;
            // a late reveal would cancel it and leave the surface open.
            guard reveals, let current = self?.revealGeneration, generation == current else { return }
            container?.animateReveal(
                firstMotion: {
                    probe.log("command_to_first_motion")
                },
                surfaceExpanded: {
                    self?.detachAfterReveal(generation: generation)
                },
                completion: {
                    probe.log("command_to_interactive_content")
                }
            )
        }

        startThemePoll()
        startStatusPoll()
        checkForReleaseUpdate()
        if opening.reloadsWork {
            checkForUpdates(inBackground: true)
        } else {
            loadingStateHandler?(.idle)
            explainUnloadableBoard()
        }
    }

    /// Retry: loads the board again, or, with no board to load, says why again.
    private func retryLoad() {
        refreshContextPresentation()
        guard workspace.isGeneralContext else {
            checkForUpdates(inBackground: false)
            return
        }
        explainUnloadableBoard(again: true)
    }

    /// RR-566: a Work tab with no board it can load, as when the general-tasks
    /// project could not be created, says why instead of loading for ever.
    /// Once per opening or Retry, not on every status poll.
    private func explainUnloadableBoard(again: Bool = false) {
        guard workspace.showsWorkTab, model.snapshot == nil, !model.hasReloadInFlight else { return }
        if case .failed = model.reloadState, !again { return }
        MainActor.assumeIsolated {
            model.failLoad(WorkspaceSetupBlocker.boardUnavailableMessage)
        }
    }

    /// RR-566: a board that has never loaded gets `firstLoadTimeout`. Past
    /// it the load is dropped and the Workspace shows its failure, with the
    /// incident, Retry and Export Diagnostics, whatever the load still waits
    /// on (an unreachable daemon, a service being reinstalled).
    private func armFirstLoadDeadline() {
        firstLoadDeadline?.cancel()
        firstLoadDeadline = nil
        guard model.snapshot == nil else { return }
        let timeout = firstLoadTimeout
        firstLoadDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.firstLoadDeadline = nil
            guard self.isVisible, self.model.snapshot == nil, self.model.hasReloadInFlight else { return }
            self.updateCheckTask?.cancel()
            self.updateCheckTask = nil
            self.model.failLoad(WorkspaceSetupBlocker.serviceNotRespondingMessage)
            self.contentLoadBlocked = false
            self.revealContainer?.setLoading(false)
            self.revealContainer?.setUpdateCheckActive(false)
            self.loadingStateHandler?(.idle)
        }
    }

    private func cancelFirstLoadDeadline() {
        firstLoadDeadline?.cancel()
        firstLoadDeadline = nil
    }

    private func exportSupportBundle() {
        guard !model.isDiagnosticsExporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Relay-Support-\(model.workspaceIncidentID?.prefix(8) ?? "local").zip"
        panel.message = model.supportBundlePreview?.summary
            ?? "Creates an allowlisted local event timeline without transcripts, repositories, or credentials."
        model.isDiagnosticsExporting = true
        let incidentID = model.workspaceIncidentID
        let retryAttempt = model.workspaceRetryAttempt > 0 ? model.workspaceRetryAttempt : nil
        guard panel.runModal() == .OK, let destination = panel.url else {
            model.isDiagnosticsExporting = false
            DispatchQueue.global(qos: .utility).async { [diagnostics] in
                guard let attempt = try? diagnostics.beginSupportBundleExport(
                    incidentID: incidentID,
                    retryAttempt: retryAttempt
                ) else { return }
                diagnostics.cancelSupportBundleExport(attempt)
            }
            return
        }
        writeSupportBundle(to: destination, incidentID: incidentID, retryAttempt: retryAttempt) { _ in }
    }

    /// RR-609: the same export without the save panel, for Relay App's
    /// `export_diagnostics`: a file named as the panel suggests, in `directory`.
    func exportSupportBundle(into directory: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        guard !model.isDiagnosticsExporting else {
            completion(.failure(RelayDiagnosticsExportError.exportInProgress))
            return
        }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withYear, .withMonth, .withDay, .withTime])
        let name = "Relay-Support-\(model.workspaceIncidentID?.prefix(8) ?? "local")-\(stamp).zip"
        let destination = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            completion(.failure(error))
            return
        }
        model.isDiagnosticsExporting = true
        writeSupportBundle(
            to: destination,
            incidentID: model.workspaceIncidentID,
            retryAttempt: model.workspaceRetryAttempt > 0 ? model.workspaceRetryAttempt : nil
        ) { completion($0.map { destination }) }
    }

    private func writeSupportBundle(
        to destination: URL,
        incidentID: String?,
        retryAttempt: Int?,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        model.errorMessage = "Exporting diagnostics…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self, diagnostics] in
            let result: Result<Void, Error>
            do {
                let attempt = try diagnostics.beginSupportBundleExport(
                    incidentID: incidentID,
                    retryAttempt: retryAttempt
                )
                try diagnostics.createSupportBundle(at: destination, attempt: attempt)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { [weak self] in
                completion(result)
                guard let self else { return }
                self.model.isDiagnosticsExporting = false
                switch result {
                case .success:
                    self.model.errorMessage = "Diagnostics exported. Incident \(incidentID ?? "local")."
                case .failure:
                    self.model.errorMessage = "Diagnostics export failed. The incident journal remains stored locally."
                }
            }
        }
    }

    func showNotes(activating: Bool = false) {
        if isVisible {
            selectWorkspaceTab(.notes)
            bringDetachedWindowForward(activating: activating)
        } else {
            show(initialTab: .notes)
        }
    }

    func showSettings(activating: Bool = false) {
        guard settingsContentProvider != nil else { return }
        if isVisible {
            selectWorkspaceTab(.systemSettings)
            bringDetachedWindowForward(activating: activating)
        } else {
            show(initialTab: .systemSettings)
        }
    }

    func showTerminal(activating: Bool = false) {
        if isVisible {
            selectWorkspaceTab(.terminal)
            bringDetachedWindowForward(activating: activating)
        } else {
            show(initialTab: .terminal)
        }
    }

    func suspendForExternalWindow() {
        suspendForExternalWindow(animated: false, completion: {})
    }

    func suspendForExternalWindowAnimated(completion: @escaping () -> Void) {
        suspendForExternalWindow(animated: true, completion: completion)
    }

    private func suspendForExternalWindow(
        animated: Bool,
        completion: @escaping () -> Void
    ) {
        guard isVisible else {
            completion()
            return
        }
        updateCheckTask?.cancel()
        updateCheckTask = nil
        cancelFirstLoadDeadline()
        boardChangeRefreshTask?.cancel()
        boardChangeRefreshTask = nil
        model.cancelReload()
        loadingStateHandler?(.idle)
        revealContainer?.setUpdateCheckActive(false)
        revealContainer?.setLoading(false)
        lastSelectedTab = workspace.selectedTab
        setPanelKeyEligible(false)
        stopThemePoll()
        stopStatusPoll()
        isVisible = false
        missionControlObserver.stop()
        isSuspendedForExternalWindow = true

        revealGeneration += 1

        let panelToDismiss = panel
        let container = revealContainer ?? panelToDismiss?.contentView as? BoardRevealContainerView
        guard animated, let container else {
            hideWindowImmediately(completion: completion)
            return
        }

        dismissInFlight = true
        dockIfDetached(container: container) {
            container.animateDismiss(
                firstMotion: {},
                completion: { [weak self, weak panelToDismiss] in
                    panelToDismiss?.orderOut(nil)
                    self?.dismissInFlight = false
                    completion()
                }
            )
        }
    }

    private func resumeAfterExternalWindow(initialTab: WorkspaceTab) -> Bool {
        guard isSuspendedForExternalWindow,
              let panel,
              panel.contentView != nil else { return false }

        isSuspendedForExternalWindow = false
        workspace.select(initialTab)
        lastSelectedTab = workspace.selectedTab
        model.theme = themeResolver?()
        model.hasActiveSession = sessionActiveProvider()
        model.runningSessionPaths = runningSessionPathsProvider()
        refreshContextPresentation()
        contentLoadBlocked = workspace.selectedTab == .work && !workspace.isGeneralContext && model.snapshot == nil
        // Even after an instant suspend, the Workspace returns with its
        // reveal rather than popping back in.
        let container = revealContainer ?? panel.contentView as? BoardRevealContainerView
        panel.returnToDocked()
        workspace.isDetached = true
        if let screen = currentMouseScreen() {
            container?.updatePlan(for: NotchStatusDisplayGeometry(screen: screen))
            panel.reframeDocked(to: Self.dockedFrame(on: screen))
        }
        if let container {
            container.setDetached(false, animated: false)
            container.holdContentSize(detachTarget(for: panel).size)
            container.prepareForOpening(startsLoading: contentLoadBlocked)
        }
        isVisible = true
        workspace.isClosing = false
        revealGeneration += 1
        let generation = revealGeneration
        missionControlObserver.start()
        panel.orderFrontRegardless()
        updatePanelKeyEligibility()
        startThemePoll()
        startStatusPoll()
        checkForReleaseUpdate()
        if workspace.showsWorkTab {
            checkForUpdates(inBackground: model.snapshot != nil)
        } else {
            loadingStateHandler?(.idle)
        }
        if let container {
            DispatchQueue.main.async { [weak self] in
                guard let current = self?.revealGeneration, generation == current else { return }
                container.animateReveal(
                    firstMotion: {},
                    surfaceExpanded: { self?.detachAfterReveal(generation: generation) },
                    completion: {}
                )
            }
        }
        return true
    }

    private func selectWorkspaceTab(_ tab: WorkspaceTab) {
        workspace.select(tab)
        workspaceTabDidChange(workspace.selectedTab)
    }

    private func workspaceTabDidChange(_ tab: WorkspaceTab) {
        let previousTab = lastSelectedTab
        lastSelectedTab = tab
        updatePanelKeyEligibility()
        // The status poll pauses away from the Work tab; catch up on return.
        if isVisible, tab == .work, previousTab != .work {
            checkForUpdates(inBackground: model.snapshot != nil)
        }
    }

    func hide(recognizedAt: CFTimeInterval? = nil) {
        close(.toggle, recognizedAt: recognizedAt)
    }

    /// RR-609: where the window is and which tab it shows, for Relay App.
    var relayAppWindow: RelayAppWorkspaceWindow {
        guard isVisible, let panel else { return .init() }
        let tab = lastSelectedTab == .systemSettings ? "settings" : (lastSelectedTab == .terminal ? "agents" : lastSelectedTab.rawValue)
        return .init(state: panel.presentation == .detached ? .detached : .docked, tab: tab)
    }

    private func hideIfDocked() {
        guard panel?.presentation != .detached else { return }
        hide()
    }

    /// RR-564: double tap Shift and every other toggle dock the window back
    /// under the notch and close into it; the red button and Command-W hide
    /// it straight away. Neither quits the app or ends a session.
    private func close(_ trigger: WorkspaceCloseTrigger, recognizedAt: CFTimeInterval? = nil) {
        guard isVisible else { return }
        let probe = WorkspaceLatencyProbe(recognizedAt: recognizedAt)
        probe.logDuration(
            "dismiss_duration",
            duration: BoardRevealTransitionTiming.dismissAnimationDuration
        )
        updateCheckTask?.cancel()
        updateCheckTask = nil
        cancelFirstLoadDeadline()
        boardChangeRefreshTask?.cancel()
        boardChangeRefreshTask = nil
        model.cancelReload()
        contentLoadBlocked = false
        revealContainer?.setLoading(false)
        revealContainer?.setUpdateCheckActive(false)
        loadingStateHandler?(.idle)
        model.endDrag()
        model.cancelCreate()
        model.cancelEdit()
        rememberedSelection = RememberedProjectSelection(
            paths: model.selectedProjectPaths,
            contextPath: workspace.contextPath,
            isGeneralContext: workspace.isGeneralContext
        )
        setPanelKeyEligible(false)
        stopThemePoll()
        stopStatusPoll()
        isVisible = false
        missionControlObserver.stop()
        revealGeneration += 1
        if WorkspaceCloseRoute.resolve(trigger) == .hideImmediately {
            hideWindowImmediately()
            probe.log("command_to_hidden")
            return
        }
        dismissInFlight = true
        let panelToDismiss = panel
        let container = revealContainer ?? panelToDismiss?.contentView as? BoardRevealContainerView
        if let container {
            // The tabs leave first; the window moves into the notch after.
            workspace.isClosing = true
            let generation = revealGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + WorkspaceTabMotion.exitBeforeDock) { [weak self] in
                guard let self, self.revealGeneration == generation, !self.isVisible else { return }
                self.dockAndDismiss(container: container, panelToDismiss: panelToDismiss, probe: probe)
            }
        } else {
            panelToDismiss?.orderOut(nil)
            probe.log("command_to_hidden")
            revealContainer = nil
            dismissInFlight = false
        }
    }

    private func dockAndDismiss(
        container: BoardRevealContainerView,
        panelToDismiss: BoardOverlayPanel?,
        probe: WorkspaceLatencyProbe
    ) {
        dockIfDetached(container: container) {
            container.animateDismiss(
                firstMotion: {
                    probe.log("command_to_first_motion")
                },
                completion: { [weak self, weak panelToDismiss] in
                    guard let panelToDismiss else { return }
                    if let self, self.revealContainer !== container { return }
                    panelToDismiss.orderOut(nil)
                    probe.log("command_to_hidden")
                    if let self, self.panel === panelToDismiss {
                        self.dismissInFlight = false
                    }
                }
            )
        }
    }

    private func startThemePoll() {
        stopThemePoll()
        themePollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, self.isVisible else { return }
            let previousContext = self.workspace.contextPath
            let wasGeneral = self.workspace.isGeneralContext
            self.refreshContextPresentation()
            if wasGeneral != self.workspace.isGeneralContext || previousContext != self.workspace.contextPath {
                if let path = self.workspace.contextPath, !ProgramBoardProjectPath.isGeneralTasks(path) {
                    self.model.selectProject(path: path)
                }
                self.checkForUpdates(inBackground: self.model.snapshot != nil)
            }
            let next = self.themeResolver?()
            if next != self.model.theme {
                self.model.theme = next
            }
            let hasActiveSession = self.sessionActiveProvider()
            if hasActiveSession != self.model.hasActiveSession {
                self.model.hasActiveSession = hasActiveSession
            }
            let runningPaths = self.runningSessionPathsProvider()
            if runningPaths != self.model.runningSessionPaths {
                self.model.runningSessionPaths = runningPaths
            }
            let sessionProvider = self.sessionProvider()
            if sessionProvider != self.model.sessionProvider {
                self.model.sessionProvider = sessionProvider
            }
            let noteSnapshot = self.noteCaptureSnapshotProvider()
            if noteSnapshot != self.model.noteCaptureSnapshot {
                let previous = self.model.noteCaptureSnapshot
                self.model.noteCaptureSnapshot = noteSnapshot
                if previous.noteID != noteSnapshot.noteID
                    || (previous.phase != noteSnapshot.phase
                        && (noteSnapshot.phase == .saved || noteSnapshot.phase == .error)) {
                    self.checkForUpdates(inBackground: true)
                }
            }
        }
    }

    private func stopThemePoll() {
        themePollTimer?.invalidate()
        themePollTimer = nil
    }

    private func startStatusPoll() {
        stopStatusPoll()
        statusPollTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self, self.isVisible else { return }
            guard Self.statusPollRefreshesDashboard(
                selectedTab: self.workspace.selectedTab,
                isEditing: self.model.editing != nil
            ) else { return }
            self.checkForUpdates(inBackground: true)
        }
    }

    /// Only the Work tab shows the dashboard. A session usually keeps the
    /// Workspace open on its Terminal tab, where each 10 s refresh made the
    /// daemon re-sweep every project and rebuild the program graph, and
    /// animated the notch while it ran (RR-440).
    static func statusPollRefreshesDashboard(selectedTab: WorkspaceTab, isEditing: Bool) -> Bool {
        selectedTab == .work && !isEditing
    }

    private func stopStatusPoll() {
        statusPollTimer?.invalidate()
        statusPollTimer = nil
    }

    private func checkForUpdates(
        inBackground: Bool,
        sweepsReadyTickets: Bool = true
    ) {
        refreshContextPresentation()
        guard workspace.showsWorkTab, !workspace.isGeneralContext else {
            contentLoadBlocked = false
            revealContainer?.setLoading(false)
            revealContainer?.setUpdateCheckActive(false)
            loadingStateHandler?(.idle)
            explainUnloadableBoard()
            return
        }
        if model.hasReloadInFlight {
            // Another caller owns this reload; a blocked surface must still
            // learn when it lands instead of staying on the sketch.
            if updateCheckTask == nil, contentLoadBlocked, let reloadTask = model.inFlightReloadTask {
                revealContainer?.setLoading(true)
                loadingStateHandler?(.loadingContent)
                observeReload(reloadTask, blocksContent: true)
            }
            return
        }
        let route = boardRouteResolver()
        let nextScope = Self.projectScope(
            for: route,
            activityProjectPaths: projectScopeProvider(),
            showsRegisteredProjectCatalog: requiresConfirmedProjectProvider()
        )
        let selectedProjectPaths = Self.refreshedProjectSelections(
            route: route,
            currentSelections: model.selectedProjectPaths,
            projectScope: nextScope,
            committedContextPath: workspace.contextPath
        )
        model.setProjectScope(nextScope, selectedProjectPaths: selectedProjectPaths)
        if contentLoadBlocked {
            revealContainer?.setLoading(true)
        } else {
            revealContainer?.setUpdateCheckActive(true)
        }
        loadingStateHandler?(contentLoadBlocked ? .loadingContent : .refreshing)

        guard let reloadTask = model.reloadIfIdle(
            inBackground: inBackground,
            sweepsReadyTickets: sweepsReadyTickets
        ) else {
            return
        }
        observeReload(reloadTask, blocksContent: contentLoadBlocked)
    }

    private func observeReload(_ reloadTask: Task<Void, Never>, blocksContent: Bool) {
        armFirstLoadDeadline()
        updateCheckTask = Task { @MainActor [weak self] in
            await reloadTask.value
            guard !Task.isCancelled, let self else { return }
            self.cancelFirstLoadDeadline()
            self.updateCheckTask = nil
            guard self.isVisible else { return }

            if blocksContent {
                self.contentLoadBlocked = false
                self.revealContainer?.setLoading(false)
            } else {
                self.revealContainer?.setUpdateCheckActive(false)
            }
            self.loadingStateHandler?(.idle)
        }
    }

    /// Quietly asks Sparkle whether a newer release exists each time the
    /// Workspace opens; a hit surfaces the strip's "Update available" button.
    private func checkForReleaseUpdate() {
        Task { @MainActor [weak self] in
            self?.workspace.updater?.checkForUpdateInformation()
        }
    }

    private func refreshContextPresentation() {
        workspace.setContext(isGeneral: generalContextProvider(), path: contextPathProvider())
    }

    /// RR-445: the Workspace's one Start/End control, for the general session.
    /// RR-523: it starts the agent chosen from its menu.
    private func startSession(_ agent: SessionAgent) {
        guard !model.hasActiveSession else { return }
        startSessionHandler?(agent)
        model.hasActiveSession = sessionActiveProvider()
        model.runningSessionPaths = runningSessionPathsProvider()
    }

    private func endSession() {
        guard model.hasActiveSession else { return }
        endSessionHandler?()
        model.hasActiveSession = sessionActiveProvider()
        model.runningSessionPaths = runningSessionPathsProvider()
    }

    private func startNoteTaker() {
        _ = startNoteTakerHandler?(GlobalNoteStore.repositoryPath)
        model.hasActiveSession = sessionActiveProvider()
        model.runningSessionPaths = runningSessionPathsProvider()
        model.noteCaptureSnapshot = noteCaptureSnapshotProvider()
    }

    private func stopNoteTaker() {
        guard model.noteCaptureSnapshot.phase.ownsForeground else { return }
        stopNoteTakerHandler?()
        model.noteCaptureSnapshot = noteCaptureSnapshotProvider()
    }

    private func retryNoteMetadata(_ item: ProgramBoardNoteItem) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await OrchestratorClient.retryProjectNoteMetadata(
                    item.card.noteID, repoPath: item.projectPath,
                    projectScopeToken: GlobalNoteStore.requestPath(item.projectPath).isEmpty ? nil : self.projectScopeTokenProvider(item.projectPath)
                )
                self.model.finishNoteDetail(response, for: item)
                await self.model.refreshNotes()
            } catch {
                if self.model.selectedNoteDetail?.item.id == item.id {
                    self.model.selectedNoteDetail?.errorMessage = "Summary retry unavailable. Your transcript is saved."
                }
            }
        }
    }

    private func deleteNote(_ item: ProgramBoardNoteItem) {
        guard item.card.recordingState == .completed else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await OrchestratorClient.deleteProjectNote(
                    item.card.noteID, artifactID: item.card.artifactID,
                    repoPath: item.projectPath,
                    projectScopeToken: GlobalNoteStore.requestPath(item.projectPath).isEmpty ? nil : self.projectScopeTokenProvider(item.projectPath)
                )
                if self.model.selectedNoteDetail?.item.id == item.id { self.closeNote() }
                self.model.removeNote(id: item.id)
                await self.model.refreshNotes()
            } catch {
                if self.model.selectedNoteDetail?.item.id == item.id {
                    self.model.selectedNoteDetail?.errorMessage = "Could not delete this note. Please try again."
                }
            }
        }
    }

    private func refreshNotes() async {
        model.noteCaptureSnapshot = noteCaptureSnapshotProvider()
        await model.refreshNotes()
        guard let item = model.selectedNoteDetail?.item else { return }
        if let response = try? await OrchestratorClient.fetchProjectNote(
            item.card.noteID, repoPath: item.projectPath,
            projectScopeToken: GlobalNoteStore.requestPath(item.projectPath).isEmpty ? nil : projectScopeTokenProvider(item.projectPath)
        ) {
            model.finishNoteDetail(response, for: item)
        }
    }

    private func openNote(_ item: ProgramBoardNoteItem) {
        model.beginNoteDetail(item)
        updatePanelKeyEligibility()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let offers = await self.interruptedNoteProvider()
            self.model.bindRecoveryOffers(offers, to: item)
            do {
                let response = try await OrchestratorClient.fetchProjectNote(
                    item.card.noteID,
                    repoPath: item.projectPath,
                    projectScopeToken: GlobalNoteStore.requestPath(item.projectPath).isEmpty ? nil : self.projectScopeTokenProvider(item.projectPath)
                )
                self.model.finishNoteDetail(response, for: item)
            } catch {
                self.model.failNoteDetail(item.openFailureMessage, for: item)
            }
        }
    }

    private func resolveSelectedNoteRecovery(
        _ resolution: MeetingNoteRecoveryResolution,
        transcriptionModel: STTModel?
    ) {
        guard let offer = model.selectedNoteRecoveryOffer,
              let handler = resolveInterruptedNoteHandler,
              model.beginNoteRecovery() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await handler(offer.sessionID, resolution, transcriptionModel)
                self.model.finishNoteRecovery(snapshot: snapshot)
                if offer.phase == .cancelling, snapshot.phase == .idle {
                    self.closeNote()
                    await self.refreshNotes()
                } else if let item = self.model.selectedNoteDetail?.item {
                    self.openNote(item)
                }
            } catch {
                self.model.failNoteRecovery(
                    offer.phase == .cancelling
                        ? "The note could not be cancelled. Retry cancellation to discard it without transcription."
                        : "Recovery could not continue. The original note and local recovery data were left unchanged."
                )
            }
        }
    }

    private func resumeSelectedRecoveredNote() {
        guard let handler = resumeRecoveredNoteHandler,
              model.beginNoteRecovery() else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.model.finishNoteRecovery(snapshot: try await handler())
            } catch {
                self.model.failNoteRecovery(
                    "Recording could not resume. The recovered note remains paused."
                )
            }
        }
    }

    private func closeNote() {
        model.clearSelectedNote()
        updatePanelKeyEligibility()
    }

    private func beginCreate(in lane: ProgramBoardLane) {
        model.beginCreate(in: lane)
        if model.creating != nil {
            updatePanelKeyEligibility()
        }
    }

    private func cancelCreate() {
        model.cancelCreate()
        updatePanelKeyEligibility()
    }

    private func chooseTicketImages(completion: @escaping ([URL]) -> Void) {
        suspendForExternalWindowAnimated { [weak self] in
            let urls = ProgramTicketImagePicker.run()
            guard let self else {
                completion(urls)
                return
            }
            completion(urls)
            _ = self.resumeAfterExternalWindow(initialTab: self.lastSelectedTab)
        }
    }

    /// RR-556: the Workspace chat's attach button. The Workspace steps aside
    /// for the file panel and comes back on the tab it was showing.
    func chooseChatAttachments(completion: @escaping ([URL]) -> Void) {
        suspendForExternalWindowAnimated { [weak self] in
            let urls = WorkspaceDirectoryPicker.runAppKitFilePanel(
                message: "Choose files to send with your message."
            )
            completion(urls)
            if let self { _ = self.resumeAfterExternalWindow(initialTab: self.lastSelectedTab) }
        }
    }

    /// RR-622: ticket writes wait on the daemon for up to 15 s a call, so
    /// they run here, one at a time, and answer on the main thread.
    private func runTicketWrite<Value>(
        _ work: @escaping () throws -> Value,
        completion: @escaping (Result<Value, Error>) -> Void
    ) {
        ticketWriteQueue.async {
            let result = Result { try work() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func ticketFailureMessage(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    func commitCreate(_ request: ProgramBoardCreateRequest) {
        guard let token = model.beginTicketSave() else { return }
        let create = ticketWrites.create
        let workerSizingDefaults = workerSizingDefaultsProvider()
        let projectScopeToken = projectScopeTokenProvider(request.repoPath)
        runTicketWrite({
            try create(request, workerSizingDefaults, projectScopeToken)
        }) { [weak self] outcome in
            guard let self else { return }
            // The draft this save belongs to may have been closed meanwhile.
            let draftIsOpen = self.model.ticketSaveToken == token
            switch outcome {
            case .success(let result):
                self.model.applyTicket(result.ticket, projectPath: request.repoPath)
                if result.shouldDispatch {
                    OrchestratorClient.sweepReadyTickets(
                        repoPath: request.repoPath,
                        trigger: "program-board-save",
                        projectScopeToken: projectScopeToken
                    )
                }
                if draftIsOpen {
                    self.model.cancelCreate()
                    self.updatePanelKeyEligibility()
                }
                self.checkForUpdates(inBackground: true)
            case .failure(let error):
                let message = Self.ticketFailureMessage(error)
                NSLog("[relay-runner] failed to create program ticket in \(request.repoPath): \(message)")
                if draftIsOpen {
                    // RR-622: the draft keeps its text and says what went wrong.
                    self.model.reportCreateFailure("The ticket was not saved. \(message)")
                } else {
                    self.model.reportTicketFailure("The new ticket was not saved. \(message)")
                }
            }
        }
    }

    private func beginEdit(detail: ProgramTicketDetail) {
        model.beginEdit(detail: detail)
        if model.editing != nil {
            updatePanelKeyEligibility()
        }
    }

    private func beginSpikeFollowups(_ detail: ProgramTicketDetail) {
        guard let identity = detail.identity,
              let runID = detail.ticket?.runId else { return }
        Task { @MainActor [weak self] in
            do {
                self?.model.spikeFollowupBatch = try await OrchestratorClient.proposeSpikeFollowups(
                    originRepoPath: identity.projectPath,
                    originTicketID: identity.ticketID,
                    originRunID: runID
                )
            } catch {
                self?.model.errorMessage = "Could not propose spike follow-ups: \(error.localizedDescription)"
            }
        }
    }

    private func reviewSpikeFollowup(
        batch: SpikeFollowupBatch,
        proposal: SpikeFollowupProposal,
        decision: String,
        updates: [String: Any]?
    ) {
        Task { @MainActor [weak self] in
            do {
                self?.model.spikeFollowupBatch = try await OrchestratorClient.reviewSpikeFollowup(
                    batchID: batch.id,
                    proposalID: proposal.id,
                    decision: decision,
                    updates: updates
                )
                if decision == "accept" {
                    self?.checkForUpdates(inBackground: true)
                }
            } catch {
                self?.model.errorMessage = "Could not review spike follow-up: \(error.localizedDescription)"
            }
        }
    }

    private func cancelEdit() {
        model.cancelEdit()
        updatePanelKeyEligibility()
    }

    func commitEdit(_ request: ProgramBoardEditRequest) {
        guard let token = model.beginTicketSave() else { return }
        let save = ticketWrites.edit
        let workerSizingDefaults = workerSizingDefaultsProvider()
        let projectScopeToken = projectScopeTokenProvider(request.repoPath)
        runTicketWrite({
            try save(request, workerSizingDefaults, projectScopeToken)
        }) { [weak self] outcome in
            guard let self else { return }
            let draftIsOpen = self.model.ticketSaveToken == token
            switch outcome {
            case .success(let result):
                self.model.applyTicket(result.ticket, projectPath: request.repoPath)
                if result.shouldDispatch {
                    OrchestratorClient.sweepReadyTickets(
                        repoPath: request.repoPath,
                        trigger: "program-board-save",
                        projectScopeToken: projectScopeToken
                    )
                }
            case .failure(let error):
                let message = Self.ticketFailureMessage(error)
                NSLog("[relay-runner] failed to save program ticket \(request.ticketID): \(message)")
                if draftIsOpen {
                    self.model.reportEditFailure(message)
                } else {
                    self.model.reportTicketFailure("\(request.ticketID) was not saved. \(message)")
                }
                return
            }
            guard draftIsOpen else { return }
            self.model.cancelEdit()
            self.updatePanelKeyEligibility()
        }
    }

    func handleDelete(_ request: ProgramBoardDeleteRequest) {
        // RR-622: the card and its panel go at once; a failure puts the card
        // back and says so.
        let pending = model.beginPendingTicketChange(
            ticketID: request.ticketID,
            projectPath: request.repoPath,
            lane: nil
        )
        model.cancelEdit()
        model.clearSelectedTicket()
        updatePanelKeyEligibility()
        let delete = ticketWrites.delete
        let projectScopeToken = projectScopeTokenProvider(request.repoPath)
        runTicketWrite({
            try delete(request, projectScopeToken)
        }) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success:
                self.model.settlePendingTicketChange(pending)
                self.model.removeTicket(ticketID: request.ticketID, projectPath: request.repoPath)
                self.checkForUpdates(inBackground: true)
            case .failure(let error):
                let message = Self.ticketFailureMessage(error)
                NSLog("[relay-runner] failed to delete program ticket \(request.ticketID) in \(request.repoPath): \(message)")
                self.model.revertPendingTicketChange(pending)
                self.checkForUpdates(inBackground: false)
                self.model.reportTicketFailure("\(request.ticketID) was not deleted. \(message)")
            }
        }
    }

    func handleDrop(
        item: ProgramStatusItem,
        from sourceLane: ProgramBoardLane,
        to targetLane: ProgramBoardLane
    ) {
        guard let unresolved = model.dropRequest(
            for: item,
            sourceLane: sourceLane,
            targetLane: targetLane
        ) else {
            return
        }

        // RR-622: the card sits in its new lane while the daemon saves the
        // move, and goes back with an error when the save fails.
        let pending = model.beginPendingTicketChange(
            ticketID: unresolved.ticketID,
            projectPath: unresolved.repoPath,
            lane: targetLane
        )
        let move = ticketWrites.move
        let workerSizingDefaults = workerSizingDefaultsProvider()
        let projectScopeToken = projectScopeTokenProvider(unresolved.repoPath)
        runTicketWrite({
            try move(unresolved, workerSizingDefaults, projectScopeToken)
        }) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success(let result):
                self.model.settlePendingTicketChange(pending)
                self.model.applyTicket(result.ticket, projectPath: unresolved.repoPath)
                if let dispatch = result.dispatchRequest {
                    OrchestratorClient.sweepReadyTickets(
                        repoPath: dispatch.repoPath,
                        trigger: dispatch.source,
                        projectScopeToken: self.projectScopeTokenProvider(dispatch.repoPath)
                    )
                }
                self.checkForUpdates(inBackground: true)
            case .failure(let error):
                let message = Self.ticketFailureMessage(error)
                NSLog("[relay-runner] failed to move program ticket \(unresolved.ticketID): \(message)")
                self.model.revertPendingTicketChange(pending)
                self.checkForUpdates(inBackground: false)
                self.model.reportDropFailure(message)
            }
        }
    }

    private func setPanelKeyEligible(_ enabled: Bool) {
        guard let panel else { return }
        panel.keyEligible = enabled
        if enabled {
            // The Workspace is an ordinary window now, so taking the
            // keyboard means bringing Relay Runner forward.
            if isVisible, !NSApp.isActive {
                NSApp.activate(ignoringOtherApps: true)
            }
            panel.makeKeyAndOrderFront(nil)
        } else if panel.presentation == .docked {
            panel.resignKey()
        }
    }

    private func updatePanelKeyEligibility() {
        setPanelKeyEligible(
            model.creating != nil
                || model.editing != nil
                || model.selectedNoteDetail != nil
                || workspace.selectedTab.requiresKeyWindow
        )
        if workspace.selectedTab == .terminal {
            DispatchQueue.main.async { [weak self] in
                self?.terminalFocusHandler?()
            }
        }
    }

    // MARK: RR-564 detached window

    private func makePanel() -> BoardOverlayPanel {
        let panel = BoardOverlayPanel()
        panel.closeRequestHandler = { [weak self] in
            self?.close(.closeButton)
        }
        return panel
    }

    /// The docked surface on `screen`: its full width, as tall as the reveal
    /// opens, hanging from the top edge.
    static func dockedFrame(on screen: NSScreen) -> NSRect {
        BoardOverlayPanel.dockedFrame(on: screen)
    }

    /// `dockedFrame(on:)` for a display's geometry; a display without a
    /// notch docks at its top centre through the same plan.
    static func dockedFrame(for geometry: NotchStatusDisplayGeometry) -> NSRect {
        BoardOverlayPanel.dockedFrame(for: geometry)
    }

    private func detachAfterReveal(generation: Int) {
        guard generation == revealGeneration, isVisible,
              let panel, panel.presentation == .docked,
              let container = revealContainer, panel.contentView === container else { return }
        workspace.isDetached = true
        panel.detachRevealedSurface(container, to: detachTarget(for: panel))
        updatePanelKeyEligibility()
    }

    private func detachTarget(for panel: BoardOverlayPanel) -> NSRect {
        panel.detachTarget(fallbackScreen: currentMouseScreen())
    }

    /// Flies a detached window back under the notch of the display the
    /// pointer is on when the close starts (else the window's display, else
    /// the built-in or main one), then runs `completion` with the window
    /// docked there. The display is chosen once, so a deminiaturize or
    /// full-screen exit before the flight cannot move the target.
    private func dockIfDetached(container: BoardRevealContainerView, completion: @escaping () -> Void) {
        guard let panel, panel.presentation == .detached else {
            completion()
            return
        }
        panel.dockRevealedSurface(
            container,
            isCurrent: { [weak self, weak container] in
                guard let self, let container else { return false }
                return self.revealContainer === container
            }
        ) { [weak self] in
            self?.workspace.isDetached = false
            completion()
        }
    }

    private func hideWindowImmediately(completion: @escaping () -> Void = {}) {
        let container = revealContainer
        dismissInFlight = false
        workspace.isDetached = false
        guard let panel else {
            completion()
            return
        }
        panel.closeImmediately {
            container?.setDetached(false, animated: false)
            container?.releaseContentSize()
            completion()
        }
    }

    /// A voice, remote or wheel request for a tab brings a detached window
    /// back in front, restoring it from the Dock.
    private func bringDetachedWindowForward(activating: Bool = false) {
        guard isVisible, let panel, panel.presentation == .detached else { return }
        if panel.isMiniaturized {
            panel.deminiaturize(nil)
        }
        panel.orderFrontRegardless()
        // RR-586: a toggle also takes the keyboard, so the next one reads
        // the window as on top and docks it.
        if activating {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func currentMouseScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            NSMouseInRect(NSEvent.mouseLocation, screen.frame, false)
        } ?? NSScreen.main
    }
}
