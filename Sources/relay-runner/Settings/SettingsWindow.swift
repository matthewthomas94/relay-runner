import SwiftUI

struct SettingsWindow: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(appState: AppState) {
        self.appState = appState
    }

    var body: some View {
        shellContent
            .animation(
                RelayMotion.change(reduceMotion: reduceMotion),
                value: appState.isFirstRunExperienceActive
            )
    }

    @ViewBuilder
    private var shellContent: some View {
        if AppState.allowsAppShellAccess(
            firstRunExperienceActive: appState.isFirstRunExperienceActive
        ) {
            SettingsContent(
                appState: appState,
                style: .window
            )
            // The Settings scene mounts this from AppKit, so it plays its own entrance.
            .relayAppearOnMount()
            .transition(.asymmetric(insertion: .identity, removal: .relaySurface))
        } else {
            EmptyView()
        }
    }
}

struct WorkspaceSettingsPanel: View {
    @Bindable var appState: AppState
    let onOpenExternalWindow: () -> Void
    @Environment(\.workspaceColumnHeight) private var columnHeight

    init(
        appState: AppState,
        onOpenExternalWindow: @escaping () -> Void = {}
    ) {
        self.appState = appState
        self.onOpenExternalWindow = onOpenExternalWindow
    }

    var body: some View {
        SettingsContent(
            appState: appState,
            style: .workspace,
            onOpenExternalWindow: onOpenExternalWindow
        )
            .frame(maxWidth: WorkspaceSurfaceSizing.settingsMaxWidth, minHeight: columnHeight, maxHeight: columnHeight)
            .environment(\.colorScheme, .dark)
    }
}

enum SettingsContentStyle {
    case window
    case workspace

    var sidebarWidth: CGFloat {
        switch self {
        case .window: return 172
        case .workspace: return 190
        }
    }

    var detailPadding: EdgeInsets {
        switch self {
        case .window: return EdgeInsets(top: 18, leading: 20, bottom: 20, trailing: 20)
        case .workspace: return EdgeInsets(top: 18, leading: 22, bottom: 22, trailing: 22)
        }
    }

    var footerPadding: EdgeInsets {
        switch self {
        case .window: return EdgeInsets(top: 12, leading: 20, bottom: 14, trailing: 20)
        case .workspace: return EdgeInsets(top: 12, leading: 22, bottom: 14, trailing: 22)
        }
    }

    var fixedFrame: (width: CGFloat, height: CGFloat)? {
        switch self {
        case .window: return (1148, 640)
        case .workspace: return nil
        }
    }

    var detailMaxWidth: CGFloat {
        SettingsLayout.detailMaxWidth
    }

    var usesStandaloneChrome: Bool {
        self == .window
    }

    var embeddedCornerRadius: CGFloat {
        usesStandaloneChrome ? 0 : BoardDarkSurfaceStyle.columnCornerRadius
    }

    var showsEmbeddedHairline: Bool {
        !usesStandaloneChrome
    }
}

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case permissions
    case speechToText
    case textToSpeech
    case awareness
    case relayRemote

    var id: String { rawValue }

    /// RR-528: the names the user sees; the cases and raw values keep the
    /// config and `navigate` identifiers.
    var title: String {
        switch self {
        case .general: return "General"
        case .permissions: return "Permissions"
        case .speechToText: return "Transcription"
        case .textToSpeech: return "Speech"
        case .awareness: return "Interface"
        case .relayRemote: return "Relay Remote"
        }
    }

    var navigationLabel: String { title }

    /// The notch hover descriptor for this category's sidebar row.
    var hoverAction: String {
        switch self {
        case .general: return "Open general settings"
        case .permissions: return "Open permission settings"
        case .speechToText: return "Open transcription settings"
        case .textToSpeech: return "Open speech settings"
        case .awareness: return "Open interface settings"
        case .relayRemote: return "Open remote settings"
        }
    }

    var icon: LucideIcon {
        switch self {
        case .general: return .settings
        case .permissions: return .shieldCheck
        case .speechToText: return .mic
        case .textToSpeech: return .volume2
        case .awareness: return .laptopMinimal
        case .relayRemote: return .smartphone
        }
    }

    /// The page Settings opens on when no category was requested.
    static var initial: SettingsCategory { allCases[0] }

    static func category(after category: SettingsCategory) -> SettingsCategory {
        let all = Self.allCases
        guard let index = all.firstIndex(of: category), index < all.index(before: all.endIndex) else {
            return category
        }
        return all[all.index(after: index)]
    }

    static func category(before category: SettingsCategory) -> SettingsCategory {
        let all = Self.allCases
        guard let index = all.firstIndex(of: category), index > all.startIndex else {
            return category
        }
        return all[all.index(before: index)]
    }

}

private struct SettingsContent: View {
    @Bindable var appState: AppState
    let style: SettingsContentStyle
    let onOpenExternalWindow: () -> Void

    @State private var autoSave: SettingsAutoSave
    @State private var selectedCategory: SettingsCategory = .initial
    /// RR-622: the page's identity. A click or a request to show a category
    /// bumps it, so the page leaves and the next one arrives; the arrow keys
    /// leave it alone, so the page changes in place, at once.
    @State private var pageTransitionID = 0
    @State private var scrollTarget: SettingsCategory = .initial
    /// RR-665: non-nil while the calibration takes the place of the page.
    @State private var lipCalibrationRecorder: LipCalibrationRecorder?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        appState: AppState,
        style: SettingsContentStyle,
        onOpenExternalWindow: @escaping () -> Void = {}
    ) {
        self.appState = appState
        self.style = style
        self.onOpenExternalWindow = onOpenExternalWindow
        self._autoSave = State(initialValue: SettingsAutoSave(
            current: { appState.config },
            save: { appState.saveConfig($0) }
        ))
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: rowSpacing) {
                if style == .window {
                    settingsPane
                        .frame(maxWidth: .infinity)
                } else {
                    // In the Workspace the categories get their own panel, as
                    // wide as the board's Projects panel, beside the settings.
                    settingsSidebar
                        .frame(width: BoardSurfaceLayout.boardColumnWidth(rowWidth: geometry.size.width))
                        .frame(maxHeight: .infinity)
                        .settingsPanelChrome(style: style)
                    settingsDetail
                        .frame(maxWidth: .infinity)
                        .settingsPanelChrome(style: style)
                }

                TimelineView(.periodic(from: .now, by: 1)) { context in
                    SettingsAgentGrid(
                        cards: SettingsAgentPresentation.cards(
                            statuses: appState.agentStatuses,
                            agents: appState.config.agents,
                            state: appState.stateMachine.state,
                            hasWorkingProgress: appState.stateMachine.currentWorkingProgress(now: context.date) != nil,
                            lastProjects: appState.agentLastProjects,
                            workDescriptions: appState.agentWorkDescriptions,
                            sessionStarts: appState.agentSessionStarts
                        ),
                        theme: appState.stateMachine.state.particleTheme ?? .idle,
                        spacing: rowSpacing,
                        panelGlass: style != .window
                    ) { agent, workStyle in
                        appState.setWorkStyle(workStyle, for: agent)
                    }
                }
                // Voice and /work-style change an agent's style while Settings is open.
                .task {
                    while !Task.isCancelled {
                        appState.reloadAgentSettings()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                .frame(width: SettingsAgentCardLayout.frameWidth(inWindow: style == .window, availableWidth: geometry.size.width))
            }
        }
        .foregroundStyle(SettingsSurfaceColor.primaryText)
        .tint(SettingsSurfaceColor.focusRing)
        .environment(\.colorScheme, .dark)
        .frame(width: style.fixedFrame?.width, height: style.fixedFrame?.height)
        .onAppear { selectRequestedCategory() }
        .onChange(of: appState.requestedSettingsCategory) { _, _ in selectRequestedCategory() }
        .onChange(of: selectedCategory) { _, newValue in
            scrollTarget = newValue
            closeLipCalibration()
        }
    }

    /// Between the Settings panels, and between the agent cards.
    private var rowSpacing: CGFloat {
        style == .window ? SettingsAgentCardLayout.spacing : BoardSurfaceLayout.columnSpacing
    }

    private func selectRequestedCategory() {
        guard let requested = appState.requestedSettingsCategory else { return }
        appState.requestedSettingsCategory = nil
        selectCategoryAnimated(requested)
    }

    private var settingsPane: some View {
        HStack(spacing: 0) {
            settingsSidebar
                .frame(width: style.sidebarWidth)

            Rectangle()
                .fill(SettingsSurfaceColor.divider)
                .frame(width: 1)

            settingsDetail
        }
        .settingsPanelChrome(style: style)
    }

    private var settingsSidebar: some View {
        SettingsCategorySidebar(selection: $selectedCategory, onClick: selectCategoryAnimated)
    }

    private func selectCategoryAnimated(_ category: SettingsCategory) {
        guard category != selectedCategory else { return }
        pageTransitionID += 1
        selectedCategory = category
    }

    private var settingsDetail: some View {
        ZStack {
            if let lipCalibrationRecorder {
                LipCalibrationSettingsPage(recorder: lipCalibrationRecorder, onClose: closeLipCalibration)
                    .transition(.relayReplacing(.surface))
            } else {
                settingsPage
                    .transition(.relayReplacing(.surface))
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: lipCalibrationRecorder == nil)
    }

    private func openLipCalibration() {
        lipCalibrationRecorder = LipCalibrationRecorder(
            calibration: appState.lipCalibration, onFinish: closeLipCalibration)
    }

    /// What is recorded stays. A finished round trains in the background.
    private func closeLipCalibration() {
        lipCalibrationRecorder?.stop()
        lipCalibrationRecorder = nil
        appState.lipCalibration.trainIfNeeded()
    }

    private var settingsPage: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                // Each category is its own page: the outgoing page sinks away
                // at its own scroll position, then the next one rises in.
                ZStack(alignment: .topLeading) {
                    RelayFadingScrollView {
                        VStack(spacing: 0) {
                            Color.clear
                                .frame(height: 0)
                                .id(selectedCategory)
                            selectedDetail
                                .padding(style.detailPadding)
                                .frame(maxWidth: style.detailMaxWidth, alignment: .topLeading)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .padding(.bottom, 4)
                        }
                    }
                    .id(pageTransitionID)
                    .transition(.relayReplacing(.surface))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: pageTransitionID)
                .onChange(of: scrollTarget) { _, target in
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            SettingsDivider()
            footer
        }
    }

    @ViewBuilder
    private var selectedDetail: some View {
        switch selectedCategory {
        case .permissions:
            PermissionsSettingsTab(appState: appState)
        case .speechToText:
            STTSettingsTab(
                config: autoSave.binding(\.stt),
                migrationState: appState.phononMigration?.state,
                onRetryMigration: { appState.phononMigration?.retry() },
                cameraPermission: appState.permissions,
                voiceInput: appState.voiceInput,
                lipCalibration: appState.lipCalibration,
                onCalibrate: openLipCalibration
            )
        case .textToSpeech:
            TTSSettingsTab(config: autoSave.binding(\.tts))
        case .general:
            GeneralSettingsTab(
                config: autoSave.binding(\.general),
                onOpenExternalWindow: onOpenExternalWindow,
                projectRegistryAppState: appState,
                keepAwake: appState.keepAwake
            )
        case .awareness:
            AwarenessSettingsTab(
                config: autoSave.binding(\.awareness),
                stt: autoSave.binding(\.stt),
                tts: autoSave.binding(\.tts)
            )
        case .relayRemote:
            RelayRemoteSettingsTab(controller: RelayRemoteController.shared)
        }
    }

    private var footer: some View {
        return AnyView(settingsFooter)
    }

    /// Changes save as they are made, so the footer only reports the last save.
    private var settingsFooter: some View {
        let presentation = SettingsFooterPresentation(status: autoSave.status)
        return HStack(spacing: 12) {
            RelaySwap(presentation) { presentation in
                LucideImage(presentation.icon, size: 12)
                    .foregroundStyle(presentation.iconColor)
                    .accessibilityHidden(true)
            }

            RelaySwap(presentation, style: .text, alignment: .leading) { presentation in
                Text(presentation.statusText)
                    .font(AppTypography.font(.settingsDescription))
                    .foregroundStyle(presentation.textColor)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(style.footerPadding)
        .frame(maxWidth: style.detailMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

enum SettingsSemanticColor: Equatable {
    case neutralAccent
    case success
    case error
    case idle

    var color: Color {
        switch self {
        case .neutralAccent: return SettingsSurfaceColor.neutralAccent
        case .success: return SettingsSurfaceColor.success
        case .error: return SettingsSurfaceColor.error
        case .idle: return SettingsSurfaceColor.mutedText
        }
    }
}

struct SettingsFooterPresentation: Hashable {
    let status: SettingsAutoSave.Status

    var icon: LucideIcon {
        switch status {
        case .idle, .saved: return .circleCheck
        case .failed: return .octagonX
        }
    }

    var statusText: String {
        switch status {
        case .idle: return "Changes save automatically"
        case .saved: return "Saved"
        case .failed(let message): return "Couldn\u{2019}t save settings: \(message)"
        }
    }

    var iconSemanticColor: SettingsSemanticColor {
        if case .failed = status { return .error }
        return .idle
    }

    var iconColor: Color { iconSemanticColor.color }

    var textColor: Color {
        if case .failed = status { return SettingsSurfaceColor.error }
        return SettingsSurfaceColor.secondaryText
    }
}

private struct SettingsCategorySidebar: View {
    @Binding var selection: SettingsCategory
    /// A click animates the page; the arrow keys set `selection` directly.
    let onClick: (SettingsCategory) -> Void
    @Namespace private var selectionHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The title sits as the Notes and History titles do: 16pt, 22pt in,
        // centred in a 60pt header. Rows are spaced and sized like the
        // Workspace's project rows, starting at the same height.
        VStack(alignment: .leading, spacing: ProgramBoardLayout.projectListTopOffset - 60) {
            Text("Settings")
                .font(AppTypography.font(.sectionHeading))
                .foregroundStyle(SettingsSurfaceColor.primaryText)
                .padding(.horizontal, 22)
                .frame(height: 60)

            VStack(spacing: ProgramBoardLayout.projectCardSpacing) {
                ForEach(SettingsCategory.allCases) { category in
                    SettingsCategoryButton(
                        category: category,
                        selected: selection == category,
                        action: { onClick(category) }
                    )
                    .background {
                        if selection == category {
                            let shape = RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous)
                            // One highlight glides between rows; Reduce Motion
                            // gives each row its own id so it only crossfades.
                            shape
                                .fill(BoardDarkSurfaceStyle.cardActiveFill)
                                .overlay(shape.strokeBorder(BoardDarkSurfaceStyle.border, lineWidth: 1))
                                .matchedGeometryEffect(
                                    id: reduceMotion ? category.id : "selection",
                                    in: selectionHighlight
                                )
                        }
                    }
                }
            }
            .padding(.horizontal, ProgramBoardLayout.panelHorizontalPadding)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: selection)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 12)
        .onMoveCommand { direction in
            switch direction {
            case .up:
                selection = SettingsCategory.category(before: selection)
            case .down:
                selection = SettingsCategory.category(after: selection)
            default:
                break
            }
        }
    }
}

private struct SettingsCategoryButton: View {
    let category: SettingsCategory
    let selected: Bool
    let action: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The selected fill is drawn by the sidebar so it can glide between rows.
        let presentation = SettingsNavigationPresentation.resolve(
            selected: selected,
            isHovered: isHovered,
            isFocused: isFocused,
            reduceMotion: reduceMotion
        )

        Button(action: action) {
            // The icon and label sit where a project row's do.
            HStack(alignment: .center, spacing: 8) {
                LucideImage(category.icon, size: 16)
                    .frame(width: 24)
                    .foregroundStyle(SettingsSurfaceColor.primaryText.opacity(presentation.foregroundOpacity))

                Text(category.navigationLabel)
                    .font(AppTypography.font(.button))
                    .foregroundStyle(SettingsSurfaceColor.primaryText.opacity(presentation.foregroundOpacity))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.leading, ProgramBoardLayout.projectRowHorizontalInset - 4)
            .padding(.trailing, ProgramBoardLayout.projectRowHorizontalInset)
            .frame(maxWidth: .infinity, minHeight: ProgramBoardLayout.projectRowHeight, alignment: .leading)
            .background {
                ZStack {
                    // Hover lifts the row to the active action fill, as a
                    // project row and a Workspace tab do; a selected row keeps
                    // the fill the sidebar glides under it.
                    RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous)
                        .fill(BoardDarkSurfaceStyle.cardActiveFill)
                        .opacity(isHovered && !selected ? 1 : 0)
                    RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous)
                        .fill(Color.white.opacity(presentation.fillOverlayOpacity))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(selected || isHovered ? 0 : presentation.strokeOpacity), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: BoardDarkSurfaceStyle.nestedCardCornerRadius, style: .continuous))
        }
        .buttonStyle(.graphicalPress)
        .focusable()
        .focusEffectDisabled(SettingsLayout.systemFocusEffectDisabled)
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .animation(presentation.animationDuration > 0 ? RelayMotion.hover : nil, value: presentation)
        .accessibilityLabel(category.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .notchHint(selected ? "" : category.hoverAction)
    }
}

private extension View {
    /// A Settings panel's surface: the board's panel fill, rounded in the
    /// Workspace and square in the standalone window.
    func settingsPanelChrome(style: SettingsContentStyle) -> some View {
        background(BoardDarkSurfaceStyle.panelFill)
            .background {
                if !style.usesStandaloneChrome { PanelGlassUnderlay() }
            }
            .clipShape(RoundedRectangle(cornerRadius: style.embeddedCornerRadius, style: .continuous))
            .overlay {
                if style.showsEmbeddedHairline {
                    RoundedRectangle(cornerRadius: style.embeddedCornerRadius, style: .continuous)
                        .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                }
            }
    }
}
