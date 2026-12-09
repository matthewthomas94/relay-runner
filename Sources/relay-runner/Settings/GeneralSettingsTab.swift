import SwiftUI

struct GeneralSettingsTab: View {
    static let workspaceFolderLabel = "Workspace folder"
    static let workspaceFolderHelpText = "General sessions start immediately. Select a project in Workspace when you want to work in a repository."
    static let workspaceFolderPanelMessage = "Choose a project workspace folder"
    static let orchestratorModelLabel = "Orchestrator Model"
    static let orchestratorEffortLabel = "Orchestrator Effort"
    static let subagentSizingLabel = "Sub-agent sizing"

    @Binding var config: GeneralConfig
    var onOpenExternalWindow: () -> Void = {}
    var projectRegistryAppState: AppState? = nil
    /// Runtime-only, shared with the session wheel; never written to the config.
    var keepAwake: KeepAwakeController? = nil
    @State private var skillInstalled = ProcessManager().isSkillInstalled
    @State private var skillStatusText: String?
    @State private var skillStatusColor: SettingsSemanticColor = .idle
    @State private var showOverwriteAlert = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var claudeReadiness: ProcessManager.ClaudeSubscriptionCheck?
    @State private var resetConfirmation = RelayRunnerResetConfirmation()

    var body: some View {
        SettingsStack {
            SettingsSection("Agent") {
                SettingsControlRow(
                    "LLM Provider",
                    description: Self.providerReadinessDescription(
                        provider: config.provider,
                        claudeReadiness: claudeReadiness
                    )
                ) {
                    SettingsMenuPicker(
                        "LLM Provider",
                        selection: providerSelection,
                        options: GeneralConfig.AgentProvider.allCases.map { (label: $0.displayName, value: $0) }
                    )
                }

                SettingsDivider()

                SettingsControlRow(
                    Self.orchestratorModelLabel,
                    description: GeneralConfig.accessNote(
                        for: config.model,
                        effort: config.orchestrator_effort,
                        provider: config.provider
                    )
                ) {
                    SettingsMenuPicker(
                        Self.orchestratorModelLabel,
                        selection: modelSelection,
                        options: GeneralConfig.modelOptions(for: config.provider).map { (label: $0.label, value: $0.value) }
                    )
                }

                SettingsDivider()

                SettingsControlRow(Self.orchestratorEffortLabel) {
                    SettingsMenuPicker(
                        Self.orchestratorEffortLabel,
                        selection: orchestratorEffortSelection,
                        options: GeneralConfig.reasoningEffortOptions(for: config.provider, model: config.model)
                            .map { (label: $0.label, value: $0.value) }
                    )
                }
            }

            SettingsSection("Sub-agents") {
                SettingsControlRow(Self.subagentSizingLabel) {
                    SettingsMenuPicker(
                        Self.subagentSizingLabel,
                        selection: $config.subagent_sizing_policy,
                        options: GeneralConfig.SubagentSizingPolicy.allCases.map { (label: $0.displayName, value: $0) }
                    )
                }

            }

            SettingsSection("Workspace") {
                if let projectRegistryAppState,
                   projectRegistryAppState.usesProjectRegistryV2 {
                    RegisteredProjectsSettingsView(appState: projectRegistryAppState)
                } else {
                    SettingsStackedControlRow(
                        Self.workspaceFolderLabel,
                        description: Self.workspaceFolderHelpText
                    ) {
                        HStack(spacing: 8) {
                            SettingsTextField(Self.workspaceFolderLabel, text: $config.working_directory, placeholder: "~ (home)")
                            SettingsActionButton(
                                title: "Browse\u{2026}",
                                icon: .folder
                            ) {
                                pickDirectory()
                            }
                        }
                    }
                }
            }

            PersonalFileStorageSettingsView()

            SettingsSection("Session wheel") {
                SettingsControlRow(
                    "Wheel haptics",
                    description: "Feel feedback when navigating and selecting wheel controls on a Force Touch trackpad."
                ) {
                    Toggle("Wheel haptics", isOn: $config.wheel_haptics)
                }
            }

            SettingsSection("Startup") {
                SettingsControlRow("Auto-start services on app launch") {
                    Toggle("Auto-start services on app launch", isOn: $config.auto_start)
                }

                if let keepAwake {
                    SettingsDivider()

                    SettingsControlRow(
                        KeepAwakeState.label,
                        description: Self.keepAwakeDescription(keepAwake.state)
                    ) {
                        keepAwakeControl(keepAwake)
                    }
                }

                SettingsDivider()

                SettingsControlRow(
                    "Bypass agent permission prompts",
                    description: "When on, sessions launched from Relay Runner skip per-tool approval. Voice flow is much smoother, but anything the agent proposes runs without confirmation."
                ) {
                    Toggle("Bypass agent permission prompts", isOn: $config.bypass_permissions)
                }
            }

            SettingsSection("Relay Skills") {
                SettingsRow {
                    SettingsRowLabel(
                        "Relay Skills",
                        description: "Adds relay-bridge, relay-stop, relay-workflow, and relay-dispatch to Codex and Claude Code"
                    )
                    Spacer()
                    SettingsInlineStatus(
                        text: skillStatusText,
                        semanticColor: skillStatusColor,
                        reservedWidth: 150
                    )
                    SettingsActionButton(
                        title: skillInstalled ? "Reinstall" : "Install",
                        icon: skillInstalled ? .refreshCw : .download
                    ) {
                        if skillInstalled {
                            showOverwriteAlert = true
                        } else {
                            doInstallSkill()
                        }
                    }
                }
                .graphicalAlert(
                    "Overwrite existing skills?",
                    isPresented: $showOverwriteAlert,
                    message: "This will replace the installed Relay Runner command/skill files, including any you edited, with the default versions.",
                    actions: [GraphicalDialogAction("Overwrite", role: .destructive) { doInstallSkill() }]
                )
            }

            SettingsSection("Reset") {
                SettingsRow {
                    SettingsRowLabel(RelayRunnerReset.title, description: RelayRunnerReset.rowDescription)
                    Spacer()
                    SettingsActionButton(
                        title: RelayRunnerReset.buttonTitle,
                        icon: .rotateCcw,
                        prominence: .danger
                    ) {
                        resetConfirmation.request()
                    }
                }
                .graphicalAlert(
                    "\(RelayRunnerReset.title)?",
                    isPresented: $resetConfirmation.isPresented,
                    message: RelayRunnerReset.sheetMessage,
                    accessory: AnyView(RelayRunnerResetSheetContent(
                        removeApp: $resetConfirmation.removeApp,
                        needsAdministrator: RelayRunnerReset.needsAdministrator()
                    )),
                    actions: Self.resetActions(confirmation: $resetConfirmation) { removeApp in
                        RelayRunnerReset.perform(appState: projectRegistryAppState, removeApp: removeApp)
                    }
                )
            }
        }
        .animation(
            RelayMotion.change(reduceMotion: reduceMotion),
            value: GeneralConfig.accessNote(
                for: config.model,
                effort: config.orchestrator_effort,
                provider: config.provider
            )
        )
        .task(id: config.provider) { await refreshProviderReadiness() }
    }

    /// RR-618: the confirmation's buttons. Cancel only closes it; the
    /// destructive one resets with the remove-app choice.
    static func resetActions(
        confirmation: Binding<RelayRunnerResetConfirmation>,
        perform: @escaping (_ removeApp: Bool) -> Void
    ) -> [GraphicalDialogAction] {
        [
            GraphicalDialogAction("Cancel", role: .cancel) { confirmation.wrappedValue.cancel() },
            GraphicalDialogAction(RelayRunnerReset.confirmTitle, role: .destructive) {
                confirmation.wrappedValue.isPresented = false
                perform(confirmation.wrappedValue.removeApp)
            },
        ]
    }

    static func keepAwakeDescription(_ state: KeepAwakeState,
                                     isAdministrator: Bool = MacAccount.isAdministrator) -> String {
        var description = KeepAwakeState.description
        if !isAdministrator && !state.isOn { description += " \(KeepAwakeState.administratorNote)" }
        return state == .off ? description : "\(description) \(state.status)"
    }

    @ViewBuilder
    private func keepAwakeControl(_ keepAwake: KeepAwakeController) -> some View {
        let state = keepAwake.state
        if case .restoreNeeded = state {
            SettingsActionButton(title: state.actionTitle, icon: .moon) {
                keepAwake.toggle()
            }
        } else if state == .awaitingApproval {
            SettingsActionButton(title: state.actionTitle, icon: .x) {
                keepAwake.toggle()
            }
        } else {
            // Reflects only confirmed state; pending changes disable the switch.
            Toggle(KeepAwakeState.label, isOn: Binding(get: { state.isOn }, set: { _ in keepAwake.toggle() }))
                .disabled(state.isPending)
                .notchHint(state.hoverAction)
        }
    }

    /// Claude must be installed and verified on the user's subscription before
    /// a session can start, so choosing it shows that readiness here rather
    /// than as a failed session later. Codex shows nothing.
    static func providerReadinessDescription(
        provider: GeneralConfig.AgentProvider,
        claudeReadiness: ProcessManager.ClaudeSubscriptionCheck?
    ) -> String? {
        guard provider == .claude else { return nil }
        switch claudeReadiness {
        case nil:
            return "Checking your Claude subscription\u{2026}"
        case .verified:
            return "Using your Claude subscription."
        case .unavailable(let message):
            return message
        }
    }

    private func refreshProviderReadiness() async {
        claudeReadiness = nil
        guard config.provider == .claude else { return }
        let workingDirectory = WorkspaceFolder.url(from: config.working_directory).path
        claudeReadiness = await withCheckedContinuation { continuation in
            ClaudeSubscriptionMonitor.shared.refresh(workingDirectory: workingDirectory) {
                continuation.resume(returning: $0)
            }
        }
    }

    private var providerSelection: Binding<GeneralConfig.AgentProvider> {
        Binding(
            get: { config.provider },
            set: { config.selectProvider($0) }
        )
    }

    // Each picker writes the config once, so one choice is one save.
    private var orchestratorEffortSelection: Binding<String> {
        Binding(
            get: { config.orchestrator_effort },
            set: {
                var next = config
                next.orchestrator_effort = GeneralConfig.normalizedOrchestratorEffort(
                    $0,
                    for: next.provider,
                    model: next.model
                )
                next.codex_reasoning_effort = GeneralConfig.normalizedCodexReasoningEffort(
                    next.orchestrator_effort,
                    model: next.model
                )
                config = next
            }
        )
    }

    private var modelSelection: Binding<String> {
        Binding(
            get: { config.model },
            set: {
                var next = config
                next.model = GeneralConfig.normalizeModel($0, for: next.provider)
                next.orchestrator_effort = GeneralConfig.normalizedOrchestratorEffort(
                    next.orchestrator_effort,
                    for: next.provider,
                    model: next.model
                )
                next.codex_reasoning_effort = GeneralConfig.normalizedCodexReasoningEffort(
                    next.orchestrator_effort,
                    model: next.model
                )
                config = next
            }
        )
    }

    private func doInstallSkill() {
        let pm = ProcessManager()
        if pm.installSkill() {
            skillInstalled = true
            skillStatusText = "Installed"
            skillStatusColor = .success
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                skillStatusText = nil
            }
        } else {
            skillStatusText = "Install failed"
            skillStatusColor = .error
        }
    }

    private func pickDirectory() {
        Self.pickWorkspaceDirectory(
            onOpenExternalWindow: onOpenExternalWindow,
            chooseDirectory: {
                WorkspaceDirectoryPicker.runAppKitDirectoryPanel(
                    message: Self.workspaceFolderPanelMessage
                )
            },
            completion: { path in
                if let path {
                    config.working_directory = path
                }
            }
        )
    }

    static func pickWorkspaceDirectory(
        onOpenExternalWindow: () -> Void,
        chooseDirectory: @escaping () -> URL?,
        completion: @escaping (String?) -> Void
    ) {
        WorkspaceDirectoryPicker.pick(
            message: Self.workspaceFolderPanelMessage,
            onPrepareExternalWindow: { ready in
                onOpenExternalWindow()
                ready()
            },
            chooseDirectory: chooseDirectory,
            completion: completion
        )
    }
}

private struct ButtonColumnWidthsKey: PreferenceKey {
    static let defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

/// Reports a button's width under its column so the column can share the
/// widest one.
private struct ButtonColumnWidth: ViewModifier {
    let column: Int

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                Color.clear.preference(key: ButtonColumnWidthsKey.self, value: [column: proxy.size.width])
            }
        )
    }
}

private struct RegisteredProjectsSettingsView: View {
    @Bindable var appState: AppState
    @State private var projects: [RegisteredProjectV2] = []
    @State private var statusText: String?
    @State private var projectPendingRemoval: RegisteredProjectV2?
    /// The widest button in each column, so the header's buttons line up
    /// with every project row's.
    @State private var buttonColumnWidths: [Int: CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow {
                SettingsRowLabel("Registered projects")
                Spacer(minLength: 16)
                HStack(spacing: 8) {
                    SettingsActionButton(
                        title: "Add project",
                        icon: .folderPlus,
                        labelMinWidth: labelMinWidth(column: 0)
                    ) {
                        appState.addExistingProject(resumeInSettings: true) { result in
                            handle(result)
                        }
                    }
                    .modifier(ButtonColumnWidth(column: 0))
                    SettingsActionButton(
                        title: "Create",
                        icon: .plus,
                        labelMinWidth: labelMinWidth(column: 1)
                    ) {
                        appState.createProject(resumeInSettings: true) { result in
                            handle(result)
                        }
                    }
                    .modifier(ButtonColumnWidth(column: 1))
                }
            }

            if projects.isEmpty {
                VStack(spacing: 0) {
                    SettingsDivider()
                    SettingsRow {
                        Text("No projects registered. Workspace can remain empty until you add or create one.")
                            .font(AppTypography.font(.settingsDescription))
                            .foregroundStyle(SettingsSurfaceColor.secondaryText)
                    }
                }
                .transition(.relayReplacing(.element))
            } else {
                ForEach(Array(projects.enumerated()), id: \.element.projectID) { index, project in
                    VStack(spacing: 0) {
                        SettingsDivider()
                        projectRow(project)
                    }
                    .transition(.relayElement)
                }
            }

            if let statusText {
                VStack(spacing: 0) {
                    SettingsDivider()
                    SettingsRow {
                        RelaySwap(statusText, style: .text, alignment: .leading) { statusText in
                            Text(statusText)
                                .font(AppTypography.font(.settingsDescription))
                                .foregroundStyle(SettingsSurfaceColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .transition(.relayElement)
            }
        }
        .onPreferenceChange(ButtonColumnWidthsKey.self) { buttonColumnWidths = $0 }
        .onAppear(perform: reload)
        // Availability refreshes on its own once the rows are up; there is no
        // per-row Refresh button.
        .task {
            await Task.yield()
            // RR-622: the checks run Git, off the main thread; a section that
            // has gone meanwhile is left alone.
            await appState.refreshRegisteredProjects(projects.map(\.projectID))
            guard !Task.isCancelled else { return }
            animated { reload() }
        }
        .graphicalAlert(
            "Remove registered project?",
            isPresented: Binding(
                get: { projectPendingRemoval != nil },
                set: { if !$0 { projectPendingRemoval = nil } }
            ),
            message: projectPendingRemoval.map {
                "Relay Runner will remove its registry entry, access grant, and derived cache for \($0.displayName). The repository is left untouched."
            },
            actions: projectPendingRemoval.map { project in [
            GraphicalDialogAction("Remove", role: .destructive) {
                animated {
                    do {
                        try appState.removeRegisteredProject(project.projectID)
                        statusText = "Removed \(project.displayName). Its repository and artifact history were not changed."
                        reload()
                    } catch {
                        statusText = String(describing: error)
                    }
                }
                projectPendingRemoval = nil
            },
            GraphicalDialogAction("Cancel", role: .cancel) { projectPendingRemoval = nil },
            ] } ?? []
        )
    }

    private func projectRow(_ project: RegisteredProjectV2) -> some View {
        SettingsRow {
            VStack(alignment: .leading, spacing: 3) {
                Text(project.displayName)
                    .font(AppTypography.font(.body))
                    .foregroundStyle(SettingsSurfaceColor.primaryText)
                // Only a project that needs attention says so.
                if project.availability != .available {
                    Text(project.availability.settingsLabel)
                        .font(AppTypography.font(.settingsDescription))
                        .foregroundStyle(SettingsSurfaceColor.error)
                        .lineLimit(1)
                        .transition(.relayElement)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                SettingsActionButton(
                    title: project.availability == .accessRequiresRegrant ? "Regrant" : "Locate folder",
                    icon: .locate,
                    labelMinWidth: labelMinWidth(column: 0)
                ) {
                    appState.locateRegisteredProject(project.projectID) { result in
                        handle(result)
                    }
                }
                .modifier(ButtonColumnWidth(column: 0))
                SettingsActionButton(
                    title: "Remove",
                    icon: .circleMinus,
                    labelMinWidth: labelMinWidth(column: 1)
                ) {
                    projectPendingRemoval = project
                }
                .modifier(ButtonColumnWidth(column: 1))
            }
        }
    }

    private func labelMinWidth(column: Int) -> CGFloat? {
        buttonColumnWidths[column].map { $0 - 2 * SharedActionButtonMetrics.horizontalPadding }
    }

    private func handle(_ result: Result<RegisteredProjectV2, Error>) {
        animated {
            switch result {
            case .success(let project):
                statusText = "\(project.displayName) is registered and available."
            case .failure(let error):
                statusText = String(describing: error)
            }
            reload()
        }
    }

    /// Row and status changes from user actions ease in; the first load on
    /// appear stays instant so the empty placeholder never flashes.
    private func animated(_ changes: () -> Void) {
        withAnimation(RelayMotion.change(reduceMotion: reduceMotion), changes)
    }

    private func reload() {
        projects = appState.registeredProjectsV2()
    }
}

private extension RegisteredProjectAvailability {
    var settingsLabel: String {
        switch self {
        case .available: return "Available"
        case .missing: return "Missing"
        case .offline: return "Offline"
        case .accessRequiresRegrant: return "Access needs regrant"
        case .identityMismatch: return "Identity mismatch"
        }
    }
}
