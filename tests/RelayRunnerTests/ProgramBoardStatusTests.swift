import AppKit
import XCTest
@testable import relay_runner

final class ProgramBoardStatusTests: XCTestCase {
    func testWorkspaceSetupLoadingMatchesUpdateCheckPresentation() {
        XCTAssertEqual(ProgramBoardContentPresentation.settingUpFontRole, .sectionHeading)
        XCTAssertEqual(ProgramBoardContentPresentation.settingUpForegroundOpacity, 0.92, accuracy: 0.001)
        XCTAssertEqual(ProgramBoardContentPresentation.settingUpTitle, "Setting up your project...")
        let updateCheckDefinition = AppTypography.definition(for: .sectionHeading)
        XCTAssertEqual(updateCheckDefinition.face, .baiJamjureeSemibold)
        XCTAssertEqual(updateCheckDefinition.size, GraphicalTheme.textS)
        XCTAssertEqual(updateCheckDefinition.fallbackWeight, .semibold)
    }

    func testWorkspaceSetupLoaderIsNotShiftedByWorkContentOffset() {
        XCTAssertTrue(ProgramBoardContentPresentation.settingUp.fillsWorkspace)
        XCTAssertFalse(ProgramBoardContentPresentation.settingUp.usesTrailingSpacer)
        XCTAssertEqual(ProgramBoardContentPresentation.settingUp.workspaceTopPadding, 0)
        XCTAssertEqual(
            ProgramBoardLayout.workspaceContentHeight,
            ProgramBoardBackdropStyle.backdropHeight
        )
        XCTAssertEqual(
            ProgramBoardLayout.workspaceContentCenterY,
            ProgramBoardBackdropStyle.backdropHeight / 2
        )
        XCTAssertFalse(ProgramBoardContentPresentation.board.fillsWorkspace)
        XCTAssertTrue(ProgramBoardContentPresentation.board.usesTrailingSpacer)
        XCTAssertEqual(
            ProgramBoardContentPresentation.board.workspaceTopPadding,
            BoardSurfaceLayout.columnTopPadding
        )
        XCTAssertEqual(BoardSurfaceLayout.columnTopPadding, 59)
    }

    func testProgramBoardUsesSolidDarkFigmaSurfaces() {
        let panelFill = BoardDarkSurfaceStyle.panelFillNSColor.usingColorSpace(.sRGB)
        let border = BoardDarkSurfaceStyle.borderNSColor.usingColorSpace(.sRGB)

        XCTAssertEqual(ProgramBoardBackdropStyle.backdropOpacity, 1, accuracy: 0.001)
        // Graphical "RR" theme: panels neutral-2 (#0c0f13), no border, radii l/m/s/m.
        XCTAssertEqual(panelFill?.redComponent ?? 0, 0x0c / 255, accuracy: 0.001)
        XCTAssertEqual(panelFill?.greenComponent ?? 0, 0x0f / 255, accuracy: 0.001)
        XCTAssertEqual(panelFill?.blueComponent ?? 0, 0x13 / 255, accuracy: 0.001)
        XCTAssertEqual(border?.alphaComponent ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(BoardDarkSurfaceStyle.workspaceCornerRadius, GraphicalTheme.radiusL)
        XCTAssertEqual(BoardDarkSurfaceStyle.columnCornerRadius, GraphicalTheme.radiusM)
        XCTAssertEqual(BoardDarkSurfaceStyle.nestedCardCornerRadius, GraphicalTheme.radiusS)
        XCTAssertEqual(BoardDarkSurfaceStyle.floatingPanelCornerRadius, GraphicalTheme.radiusM)
        XCTAssertEqual(BoardSurfaceLayout.horizontalPadding, 18)
        XCTAssertEqual(BoardSurfaceLayout.columnSpacing, 8)
        XCTAssertEqual(BoardSurfaceLayout.navigationTopPadding, 7)
        XCTAssertEqual(BoardSurfaceLayout.navigationHeight, 36)
        XCTAssertEqual(BoardSurfaceLayout.navigationToPanelSpacing, 16)
        XCTAssertEqual(BoardSurfaceLayout.columnTopPadding, 59)
        XCTAssertEqual(BoardSurfaceLayout.columnHeight, 667)
        XCTAssertEqual(ProgramBoardBackdropStyle.bottomPadding, 22)
        XCTAssertEqual(ProgramBoardBackdropStyle.bottomCornerRadius, GraphicalTheme.radiusL)
        XCTAssertEqual(
            ProgramBoardBackdropStyle.bottomCornerRadius,
            BoardDarkSurfaceStyle.workspaceCornerRadius
        )
        XCTAssertLessThanOrEqual(
            BoardDarkSurfaceStyle.columnCornerRadius,
            BoardDarkSurfaceStyle.workspaceCornerRadius
        )
        XCTAssertLessThanOrEqual(
            BoardDarkSurfaceStyle.nestedCardCornerRadius,
            BoardDarkSurfaceStyle.columnCornerRadius
        )
        XCTAssertLessThanOrEqual(
            BoardDarkSurfaceStyle.floatingPanelCornerRadius,
            BoardDarkSurfaceStyle.workspaceCornerRadius
        )
        XCTAssertEqual(BoardDarkSurfaceStyle.shadowOpacity, 0, accuracy: 0.001)
        XCTAssertEqual(
            ProgramBoardBackdropStyle.backdropHeight,
            BoardSurfaceLayout.columnTopPadding
                + BoardSurfaceLayout.columnHeight
                + ProgramBoardBackdropStyle.bottomPadding
        )
    }

    func testWorkspaceDismissesOnlyOutsideItsRoundedBackdrop() {
        let viewport = CGSize(width: 1200, height: 900)
        let bottom = ProgramBoardBackdropStyle.backdropHeight

        XCTAssertTrue(ProgramBoardBackdropStyle.contains(CGPoint(x: 600, y: 500), viewportSize: viewport))
        XCTAssertTrue(ProgramBoardBackdropStyle.contains(CGPoint(x: 600, y: bottom - 1), viewportSize: viewport))
        XCTAssertFalse(ProgramBoardBackdropStyle.contains(CGPoint(x: 600, y: bottom + 1), viewportSize: viewport))
        XCTAssertFalse(ProgramBoardBackdropStyle.contains(CGPoint(x: 1, y: bottom - 1), viewportSize: viewport))
    }

    func testProgramBoardLayoutUsesCompactHeaderControls() {
        XCTAssertEqual(ProgramBoardLayout.panelHorizontalPadding, 8)
        XCTAssertEqual(ProgramBoardLayout.panelVerticalPadding, 16)
        XCTAssertEqual(ProgramBoardLayout.headerHorizontalInset, 16)
        XCTAssertEqual(ProgramBoardLayout.headerLeadingInset, 24)
        XCTAssertEqual(ProgramBoardLayout.projectsHeaderHeight, ProgramBoardLayout.workHeaderHeight)
        XCTAssertEqual(ProgramBoardLayout.projectActionButtonHeight, SharedActionButtonMetrics.controlHeight)
        XCTAssertEqual(ProgramBoardLayout.projectActionButtonHeight, GraphicalTheme.controlHeight)
        XCTAssertEqual(ProgramBoardLayout.compactControlHeight, 24)
        XCTAssertEqual(
            ProgramBoardLayout.newTicketButtonSize,
            ProgramBoardLayout.compactControlHeight
        )
        XCTAssertEqual(ProgramBoardLayout.workHeaderHeight, 36)
        XCTAssertEqual(ProgramBoardLayout.workCardTopOffset, 100)
        XCTAssertEqual(ProgramBoardLayout.projectHeaderToListSpacing, 48)
        XCTAssertEqual(
            ProgramBoardLayout.projectListTopOffset,
            ProgramBoardLayout.workCardTopOffset,
            "the first project and the first ticket share a top edge"
        )
        XCTAssertEqual(ProgramBoardLayout.projectCardHeight, 136)
        XCTAssertEqual(ProgramBoardLayout.cardSpacing, 8)
        XCTAssertEqual(ProgramBoardLayout.projectCardSpacing, ProgramBoardLayout.cardSpacing)
        XCTAssertEqual(ProgramBoardLayout.projectRowHorizontalInset, 16, "rows inset their text like ticket cards")
        XCTAssertEqual(ProgramBoardLayout.statePanelHeight, BoardSurfaceLayout.columnHeight)
        XCTAssertEqual(ProgramBoardLayout.statePanelHorizontalPadding, BoardSurfaceLayout.horizontalPadding)
    }

    func testProgramBoardProjectListInsetsPreserveLaneAlignedCardEdges() {
        XCTAssertEqual(ProgramBoardLayout.projectScrollContentInsets.top, 0)
        XCTAssertEqual(ProgramBoardLayout.projectScrollContentInsets.leading, 0)
        XCTAssertEqual(ProgramBoardLayout.projectScrollContentInsets.trailing, 0)
        XCTAssertEqual(ProgramBoardLayout.projectScrollContentInsets.bottom, 28)
    }

    func testProgramBoardEmptyLanePresentationMatchesFigmaBody() {
        let disabled = ProgramBoardStyle.disabledTextNSColor.usingColorSpace(.sRGB)

        // Kit disabled label: neutral-6 (#596069).
        XCTAssertEqual(disabled?.redComponent ?? 0, 0x59 / 255, accuracy: 0.001)
        XCTAssertEqual(disabled?.greenComponent ?? 0, 0x60 / 255, accuracy: 0.001)
        XCTAssertEqual(disabled?.blueComponent ?? 0, 0x69 / 255, accuracy: 0.001)
    }

    func testProgramBoardSessionToolbarMatchesWorkspaceNavigation() {
        // Kit tabs: triggers sit inside the list's padding.
        XCTAssertEqual(
            WorkspaceNavigationStyle.controlHeight + 2 * WorkspaceNavigationStyle.listPadding,
            BoardSurfaceLayout.navigationHeight
        )
        XCTAssertEqual(WorkspaceNavigationStyle.horizontalPadding, 12)
        XCTAssertEqual(WorkspaceNavigationStyle.verticalPadding, 4)
        XCTAssertEqual(WorkspaceNavigationStyle.cornerRadius, GraphicalTheme.radiusS)
        XCTAssertEqual(WorkspaceNavigationStyle.iconTextSpacing, 6)
        XCTAssertTrue(WorkspaceNavigationStyle.systemFocusEffectDisabled)
        // Page tabs: white text, and the Settings sidebar's selected fill.
        XCTAssertEqual(WorkspaceNavigationStyle.selectedFill, BoardDarkSurfaceStyle.cardActiveFill)
        XCTAssertEqual(WorkspaceNavigationStyle.textColor, GraphicalTheme.neutral10.opacity(0.98))
        // Kit icons are 1em of their label.
        XCTAssertEqual(
            WorkspaceNavigationStyle.iconSize,
            AppTypography.definition(for: .menuTab).size
        )
    }

    func testProgramProjectsHeaderPresentationUsesAddProjectForRegistryV2() {
        let registryV2 = ProgramProjectsHeaderPresentation(
            isAllSelected: true,
            usesProjectRegistryV2: true
        )
        let legacySelectedProject = ProgramProjectsHeaderPresentation(
            isAllSelected: false,
            usesProjectRegistryV2: false
        )
        let legacyAllProjects = ProgramProjectsHeaderPresentation(
            isAllSelected: true,
            usesProjectRegistryV2: false
        )

        XCTAssertEqual(registryV2.actionTitle, "Add project")
        XCTAssertEqual(registryV2.actionProminence, .secondary)
        XCTAssertEqual(legacySelectedProject.actionTitle, "Select all")
        XCTAssertEqual(legacySelectedProject.actionProminence, .secondary)
        XCTAssertEqual(legacyAllProjects.actionProminence, .secondary)

        let activeText = ProgramBoardStyle.neutralTextNSColor.usingColorSpace(.sRGB)
        XCTAssertEqual(activeText?.redComponent ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(activeText?.greenComponent ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(activeText?.blueComponent ?? 0, 1, accuracy: 0.001)
    }

    func testProgramEditButtonPresentationKeepsEnablementHelpAndAccessibilityLabel() {
        let enabled = ProgramEditButtonPresentation.resolve(
            isEnabled: true,
            help: "Edit ticket"
        )
        let disabled = ProgramEditButtonPresentation.resolve(
            isEnabled: false,
            help: "Ticket identity is unavailable"
        )

        XCTAssertTrue(enabled.isEnabled)
        XCTAssertEqual(enabled.help, "Edit ticket")
        XCTAssertEqual(enabled.accessibilityLabel, "Edit ticket")
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertEqual(disabled.help, "Ticket identity is unavailable")
        XCTAssertEqual(disabled.accessibilityLabel, "Edit ticket")
    }

    func testWorkspaceBoardUsesNativeAddProjectDropdownAndSharedTicketActions() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(contents.contains("ProgramAddProjectMenu("))
        XCTAssertTrue(contents.contains("title: presentation.actionTitle"))
        XCTAssertTrue(contents.contains("SettingsDropdownPresenter(isPresented: $isPresented, alignsTrailing: true)"))
        XCTAssertTrue(contents.contains("(\"Add existing project\", .existing), (\"Create new project\", .create)"))
        XCTAssertTrue(contents.contains("LucideImage(.chevronDown"))
        XCTAssertTrue(contents.contains("spacing: 0"))
        XCTAssertTrue(contents.contains("ProgramAddProjectMenuMetrics.disclosureWidth"))
        XCTAssertTrue(contents.contains("ProgramAddProjectMenuMetrics.dividerWidth"))
        XCTAssertTrue(contents.contains(".frame(height: SharedActionButtonMetrics.controlHeight)"))
        // Every board dropdown, the ticket panel's project picker included,
        // is the Settings dropdown; none is a native menu.
        XCTAssertFalse(contents.contains(".menuStyle(.button)"))
        XCTAssertTrue(contents.contains(".buttonStyle(.graphicalPress)"))
        XCTAssertFalse(contents.contains(".menuIndicator(.hidden)"))
        XCTAssertTrue(contents.contains("SettingsMenuPicker(\n            \"Project\","))
        XCTAssertFalse(contents.contains("ProgramAddProjectMenuPresenter"))
        XCTAssertTrue(contents.contains("ProgramWorkspaceActionButton("))
        XCTAssertTrue(contents.contains("ProgramEditCapsuleButton("))
        XCTAssertTrue(contents.contains("presentation: ProgramEditButtonPresentation.resolve("))
        XCTAssertFalse(contents.contains("showsEditButton"))
        XCTAssertTrue(contents.contains("destructive: destructive"))
        XCTAssertTrue(contents.contains("SharedActionButtonChrome("))

        let menuStart = try XCTUnwrap(contents.range(of: "private struct ProgramAddProjectMenu: View"))
        let menuEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramProjectCard: View", range: menuStart.upperBound..<contents.endIndex)
        )
        let menu = String(contents[menuStart.lowerBound..<menuEnd.lowerBound])
        XCTAssertTrue(menu.contains("SettingsActionPresentation.resolve("))
        XCTAssertTrue(menu.contains("SharedActionButtonSurface("))
        XCTAssertTrue(menu.contains("private var palette: SharedActionButtonPalette { .settingsSecondary }"))
        XCTAssertFalse(menu.contains("BoardDarkSurfaceStyle.border"))
        XCTAssertFalse(menu.contains(".programControlChrome("))
    }

    func testOnlyStartNotetakerAndTheSessionButtonArePrimaryInTheWorkspace() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertFalse(contents.contains("prominence: .primary"))
        XCTAssertTrue(contents.contains("prominence: ownsNote ? .secondary : .primary"))
        XCTAssertTrue(contents.contains(".background(shape.fill(BoardDarkSurfaceStyle.primaryActionFill))"))
    }

    func testDoneColumnHoldsTheOneSessionControlAndCardsHaveNone() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let terminal = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Terminal/EmbeddedTerminal.swift"),
            encoding: .utf8
        )
        let cardStart = try XCTUnwrap(contents.range(of: "private struct ProgramProjectCard: View"))
        let cardEnd = try XCTUnwrap(
            contents.range(of: "struct ProgramWorkColumnPanel: View", range: cardStart.upperBound..<contents.endIndex)
        )
        let card = String(contents[cardStart.lowerBound..<cardEnd.lowerBound])

        // Exactly one Start/End control, in the Done column header; the top
        // row keeps only the update button, and neither project rows nor the terminal
        // have one.
        XCTAssertEqual(contents.components(separatedBy: "ProgramSessionPrimaryButton(").count - 1, 1)
        // The terminal's empty state repeats the same control under its copy.
        XCTAssertEqual(terminal.components(separatedBy: "ProgramSessionPrimaryButton(").count - 1, 1)
        XCTAssertFalse(contents.contains("workspaceTerminalSessionAction"))
        let clock = try XCTUnwrap(contents.range(of: "WorkspaceMenuBarUpdateButton("))
        let row = String(contents[clock.lowerBound...]).components(separatedBy: ".zIndex(2)")[0]
        XCTAssertFalse(row.contains("ProgramSessionPrimaryButton("))
        let control = try XCTUnwrap(contents.range(of: "ProgramSessionPrimaryButton("))
        XCTAssertLessThan(cardEnd.lowerBound, control.lowerBound)
        let header = String(contents[cardEnd.lowerBound..<control.lowerBound])
        XCTAssertTrue(header.contains("if lane == .done, let sessionControl {"))
        XCTAssertTrue(contents.contains("sessionControl: lane == .done ? sessionControl : nil"))
        XCTAssertTrue(contents.contains("action: .resolve(hasActiveSession: model.hasActiveSession,"))
        XCTAssertFalse(card.contains("ProgramSessionToolbarPresentation"))
        XCTAssertFalse(card.contains("onStartSession"))
        XCTAssertFalse(contents.contains("onStartProjectSession"))
        XCTAssertFalse(contents.contains("ProgramStartSessionMenu"))
        // Rows keep only Finder. RR-522: work style belongs to each agent's
        // card in Settings, so the Start button has no work-style menu.
        XCTAssertNotNil(card.range(of: "icon: .folder"))
        XCTAssertFalse(contents.contains("ProgramWorkStyleMenu"))
        let button = try XCTUnwrap(contents.range(of: "struct ProgramSessionPrimaryButton: View"))
        let buttonEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramEditCapsuleButton", range: button.upperBound..<contents.endIndex)
        )
        let startButton = String(contents[button.lowerBound..<buttonEnd.lowerBound])
        for removed in ["SessionWorkStyleStore", "ProjectWorkStyle", "Work style"] {
            XCTAssertFalse(startButton.contains(removed), removed)
            XCTAssertFalse(terminal.contains(removed), removed)
        }
        // While it opens the agent menu the button shows the Add project
        // control's divider and chevron; while it ends the session it does not.
        XCTAssertTrue(startButton.contains("if !action.agentOptions.isEmpty {"))
        XCTAssertTrue(startButton.contains("LucideImage(.chevronDown, size: 12)"))
        XCTAssertTrue(startButton.contains("ProgramAddProjectMenuMetrics.disclosureWidth"))
        // RR-523: the only menu behind the Start button is the agent menu.
        XCTAssertTrue(startButton.contains("SessionAgentMenuOptions(agents: agents, start: start)"))
        XCTAssertTrue(startButton.contains("case .chooseAgent: isChoosingAgent.toggle()"))
        XCTAssertTrue(startButton.contains("Button(action: activate)"))
        XCTAssertTrue(contents.contains("if lane != .done, canCreate {"))
        // Rows are compact: no per-project board counts, no session dot, a selected trait.
        XCTAssertFalse(contents.contains("ProjectBoardOverview"))
        XCTAssertFalse(card.contains("Circle()"))
        XCTAssertTrue(card.contains(".accessibilityAddTraits(isSelected ? .isSelected : [])"))
        XCTAssertTrue(card.contains(".notchHint("))
        XCTAssertFalse(card.contains(".help("))
        // A selected project shows as a filled row; there are no filter pills.
        XCTAssertFalse(contents.contains("Search projects"))
        XCTAssertFalse(contents.contains("ProgramProjectPill"))
        // RR-587: hover takes the selected row's fill instead of a dot field.
        XCTAssertTrue(card.contains("shape.fill(isSelected || isHovered ? BoardDarkSurfaceStyle.cardActiveFill : .clear)"))
        XCTAssertTrue(card.contains("AppTypography.font(.button)"))
        XCTAssertTrue(contents.contains("onToggleProject: model.toggleProject(path:)"))
    }

    func testAddProjectMenuOwnsFullLabelHitTargetWithoutStickyFocus() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let menuStart = try XCTUnwrap(contents.range(of: "private struct ProgramAddProjectMenu: View"))
        let menuEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramProjectCard: View", range: menuStart.upperBound..<contents.endIndex)
        )
        let menu = String(contents[menuStart.lowerBound..<menuEnd.lowerBound])
        let styleStart = try XCTUnwrap(menu.range(of: "\n        .buttonStyle(.graphicalPress)"))
        let label = String(menu[..<styleStart.lowerBound])
        let outerModifiers = String(menu[styleStart.lowerBound...])

        XCTAssertTrue(label.contains("SharedActionButtonSurface("))
        XCTAssertTrue(label.contains(".contentShape("))
        XCTAssertFalse(outerModifiers.contains("SharedActionButtonSurface("))
        XCTAssertTrue(menu.contains("isFocused: false"))
        XCTAssertTrue(menu.contains(".focusEffectDisabled(SettingsLayout.systemFocusEffectDisabled)"))
        XCTAssertFalse(menu.contains("@FocusState"))
        XCTAssertFalse(menu.contains(".focusable(true)"))
        XCTAssertFalse(menu.contains(".focused($isFocused)"))
    }

    func testCreateTicketUsesStandardTicketPanelAndWorkspaceModalTreatment() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(contents.contains("private struct ProgramBoardModalLayer<Content: View>: View"))
        XCTAssertTrue(contents.contains("ProgramBoardBackdropStyle.backdropHeight"))
        XCTAssertTrue(contents.contains("ProgramBoardBackdropShape("))
        let modalLayerReferences = contents.components(separatedBy: "ProgramBoardModalLayer").count - 1
        // Exclude the generic type declaration. RR-595 adds the Note taker's View note.
        XCTAssertEqual(modalLayerReferences - 1, 5)
        XCTAssertTrue(contents.contains("ProgramTicketPanelStyle.width"))
        XCTAssertTrue(contents.contains("ProgramTicketPanelStyle.height"))

        let createStart = try XCTUnwrap(contents.range(of: "private struct ProgramTicketCreateModal: View"))
        let createEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramExecutionModePicker: View", range: createStart.upperBound..<contents.endIndex)
        )
        let createModal = String(contents[createStart.lowerBound..<createEnd.lowerBound])

        XCTAssertFalse(createModal.contains("BoardOverlayScrollView"))
        XCTAssertTrue(createModal.contains("ProgramTicketProjectPicker("))
        XCTAssertTrue(createModal.contains("ProgramTicketTitleField("))
        XCTAssertTrue(createModal.contains(".programTicketPanelChrome()"))
        XCTAssertTrue(createModal.contains("ProgramWorkspaceActionButton("))
        XCTAssertFalse(createModal.contains("Color.black.opacity"))
        XCTAssertFalse(createModal.contains(".programControlChrome"))
    }

    func testCreateTicketUsesCompactSentenceCaseControlsAndDescriptionOnlyScrolling() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)

        XCTAssertFalse(contents.contains(".textCase(.uppercase)"))

        let titleStart = try XCTUnwrap(contents.range(of: "private struct ProgramTicketTitleField: View"))
        let titleEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramTicketProjectPicker: View", range: titleStart.upperBound..<contents.endIndex)
        )
        let titleField = String(contents[titleStart.lowerBound..<titleEnd.lowerBound])
        XCTAssertTrue(titleField.contains("TextField(\"Enter ticket title\", text: $text,"))
        XCTAssertTrue(titleField.contains(".font(AppTypography.font(.field))"))
        XCTAssertTrue(titleField.contains(".frame(width: SettingsLayout.controlMaxWidth, height: ProgramTicketPanelStyle.compactFieldHeight)"))
        XCTAssertFalse(titleField.contains(".screenTitle"))
        XCTAssertFalse(titleField.contains("axis: .vertical"))

        let createStart = try XCTUnwrap(contents.range(of: "private struct ProgramTicketCreateModal: View"))
        let createEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramExecutionModePicker: View", range: createStart.upperBound..<contents.endIndex)
        )
        let createModal = String(contents[createStart.lowerBound..<createEnd.lowerBound])
        XCTAssertFalse(createModal.contains("BoardOverlayScrollView"))
        // The description takes the panel's spare height, so the form never spills past the footer.
        XCTAssertTrue(createModal.contains("minHeight: ProgramTicketPanelStyle.createDescriptionMinHeight"))
        XCTAssertTrue(createModal.contains("maxHeight: .infinity"))
        XCTAssertFalse(createModal.contains("SettingsLayout.sectionSpacing"))
        XCTAssertFalse(createModal.contains("Spacer(minLength: 0)\n\n            HStack"))
        XCTAssertTrue(createModal.contains("ProgramTicketImageSelector("))

        let executionStart = createEnd
        let executionEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramTicketImageSelector: View", range: executionStart.upperBound..<contents.endIndex)
        )
        let executionPicker = String(contents[executionStart.lowerBound..<executionEnd.lowerBound])
        // The mode toggle is the shared segmented picker, so it matches every other toggle.
        XCTAssertTrue(executionPicker.contains("SettingsSegmentedPicker("))
        XCTAssertTrue(executionPicker.contains(".frame(width: SettingsLayout.controlMaxWidth)"))
        let executionTitle = try XCTUnwrap(executionPicker.range(of: "Text(\"Execution mode\")"))
        let executionDescription = try XCTUnwrap(executionPicker.range(of: "Text(selection.explanation)"))
        let executionButtons = try XCTUnwrap(executionPicker.range(of: "SettingsSegmentedPicker("))
        XCTAssertLessThan(executionTitle.lowerBound, executionDescription.lowerBound)
        XCTAssertLessThan(executionDescription.lowerBound, executionButtons.lowerBound)
        XCTAssertTrue(executionPicker.contains(
            ".frame(height: ProgramTicketPanelStyle.executionModeDescriptionHeight"
        ))
        XCTAssertFalse(executionPicker.contains("Rectangle()"))
        let createExecutionMode = try XCTUnwrap(createModal.range(of: "ProgramExecutionModePicker(selection: $executionMode)"))
        let createDescription = try XCTUnwrap(
            createModal.range(of: "ProgramEditTextArea(", range: createExecutionMode.upperBound..<createModal.endIndex)
        )
        XCTAssertFalse(createModal[createExecutionMode.upperBound..<createDescription.lowerBound].contains("Divider()"))

        let editStart = try XCTUnwrap(contents.range(of: "private struct ProgramTicketEditModal: View"))
        let editModal = String(contents[editStart.lowerBound..<createStart.lowerBound])
        let editExecutionMode = try XCTUnwrap(editModal.range(of: "ProgramExecutionModePicker(selection: $executionMode)"))
        let editDescription = try XCTUnwrap(
            editModal.range(of: "ProgramEditTextArea(", range: editExecutionMode.upperBound..<editModal.endIndex)
        )
        XCTAssertFalse(editModal[editExecutionMode.upperBound..<editDescription.lowerBound].contains("Divider()"))

        let imageSelectorStart = executionEnd
        let imageSelectorEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramTicketImageChip: View", range: imageSelectorStart.upperBound..<contents.endIndex)
        )
        let imageSelector = String(contents[imageSelectorStart.lowerBound..<imageSelectorEnd.lowerBound])
        XCTAssertFalse(imageSelector.contains("Text(\"Images\")"))
        XCTAssertFalse(imageSelector.contains("Attach designs for the implementation worker."))
        XCTAssertFalse(imageSelector.contains("Spacer(minLength: 0)"))
        XCTAssertTrue(imageSelector.contains("chooseImages { urls in"))
        let picker = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Config/WorkspaceDirectoryPicker.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(picker.contains("allowsMultipleSelection = true"))
        XCTAssertTrue(picker.contains("allowedContentTypes = [.image]"))
        XCTAssertTrue(picker.contains("NSApplication.shared.activate(ignoringOtherApps: true)"))

        let iconStart = try XCTUnwrap(contents.range(of: "struct ProgramIconButton: View"))
        let iconEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramCardBackground: View", range: iconStart.upperBound..<contents.endIndex)
        )
        let iconButton = String(contents[iconStart.lowerBound..<iconEnd.lowerBound])
        XCTAssertTrue(iconButton.contains("SharedActionButtonChrome("))
        XCTAssertTrue(iconButton.contains("prominence: .icon"))
        XCTAssertFalse(iconButton.contains(".programControlChrome"))
    }

    func testNoRegisteredProjectsStateOmitsSubtitleAndRefresh() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let stateStart = try XCTUnwrap(contents.range(of: "case .noRegisteredProjects:"))
        let stateEnd = try XCTUnwrap(
            contents.range(of: "case .loadFailure:", range: stateStart.upperBound..<contents.endIndex)
        )
        let state = String(contents[stateStart.lowerBound..<stateEnd.lowerBound])

        XCTAssertTrue(state.contains("title: \"No registered projects\""))
        XCTAssertTrue(state.contains("detail: nil"))
        XCTAssertTrue(state.contains("onRefresh: nil"))
        XCTAssertTrue(state.contains("primaryActionTitle: \"Add existing project\""))
        XCTAssertTrue(state.contains("secondaryActionTitle: \"Create Project\""))
    }

    func testProgramBoardProjectHoverPresentationKeepsSelectedAndDisabledPrecedence() {
        let hoverFill = BoardDarkSurfaceStyle.hoverFillNSColor.usingColorSpace(.sRGB)
        let hover = ProgramBoardInteractionPresentation.resolve(
            surface: .projectCard,
            isHovered: true
        )
        let selected = ProgramBoardInteractionPresentation.resolve(
            surface: .projectCard,
            isSelected: true
        )
        let selectedHover = ProgramBoardInteractionPresentation.resolve(
            surface: .projectCard,
            isSelected: true,
            isHovered: true
        )
        let disabledHover = ProgramBoardInteractionPresentation.resolve(
            surface: .projectCard,
            isEnabled: false,
            isHovered: true
        )

        XCTAssertEqual(hover.accent, .neutral)
        XCTAssertTrue(hover.usesHoverFill)
        XCTAssertEqual(hover.fillOverlayOpacity, 0)
        // Kit hover fill: neutral-3 (#171a1e).
        XCTAssertEqual(hoverFill?.redComponent ?? 0, 0x17 / 255, accuracy: 0.001)
        XCTAssertEqual(hoverFill?.greenComponent ?? 0, 0x1a / 255, accuracy: 0.001)
        XCTAssertEqual(hoverFill?.blueComponent ?? 0, 0x1e / 255, accuracy: 0.001)
        XCTAssertEqual(selected.accent, .selected)
        XCTAssertTrue(selected.usesHoverFill)
        XCTAssertEqual(selected.fillOverlayOpacity, 0)
        XCTAssertEqual(selectedHover.accent, .selected)
        XCTAssertTrue(selectedHover.usesHoverFill)
        XCTAssertGreaterThan(selectedHover.strokeOpacity, hover.strokeOpacity)
        XCTAssertEqual(selectedHover.fillOverlayOpacity, 0)
        XCTAssertFalse(disabledHover.usesHoverFill)
        XCTAssertEqual(disabledHover.fillOverlayOpacity, 0)
        XCTAssertEqual(disabledHover.strokeOpacity, 0)
    }

    func testProgramBoardTicketHoverPresentationSuppressesDraggingAndReducedMotion() {
        let hover = ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isHovered: true
        )
        let draggingHover = ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isHovered: true,
            isDraggingSource: true
        )
        let selectedHover = ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isSelected: true,
            isHovered: true
        )
        let reducedMotionHover = ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isHovered: true,
            reduceMotion: true
        )

        XCTAssertEqual(hover.accent, .neutral)
        XCTAssertTrue(hover.usesHoverFill)
        XCTAssertEqual(hover.fillOverlayOpacity, 0)
        XCTAssertFalse(draggingHover.usesHoverFill)
        XCTAssertEqual(draggingHover.fillOverlayOpacity, 0)
        XCTAssertEqual(draggingHover.strokeOpacity, 0)
        XCTAssertEqual(selectedHover.accent, .selected)
        XCTAssertTrue(selectedHover.usesHoverFill)
        XCTAssertGreaterThan(selectedHover.strokeOpacity, hover.strokeOpacity)
        XCTAssertTrue(reducedMotionHover.usesHoverFill)
        XCTAssertEqual(reducedMotionHover.animationDuration, 0)
    }

    func testProgramBoardInteractionChromeEasesThroughRelayMotionAndStopsUnderReducedMotion() {
        let hover = ProgramBoardInteractionPresentation.resolve(surface: .ticketCard, isHovered: true)
        let reducedMotionHover = ProgramBoardInteractionPresentation.resolve(
            surface: .ticketCard,
            isHovered: true,
            reduceMotion: true
        )

        XCTAssertEqual(ProgramBoardInteractionPresentation.motionDuration, RelayMotion.hoverDuration)
        XCTAssertEqual(
            hover.animation,
            RelayMotion.changeCurve.animation(duration: RelayMotion.hoverDuration)
        )
        XCTAssertNil(reducedMotionHover.animation)
    }

    func testProgramBoardControlHoverPresentationUsesNeutralGenericHover() {
        let hover = ProgramBoardInteractionPresentation.resolve(
            surface: .control,
            isHovered: true
        )
        let focused = ProgramBoardInteractionPresentation.resolve(
            surface: .control,
            isFocused: true
        )
        let disabled = ProgramBoardInteractionPresentation.resolve(
            surface: .control,
            isEnabled: false,
            isHovered: true,
            isFocused: true
        )

        XCTAssertEqual(hover.accent, .neutral)
        XCTAssertTrue(hover.usesHoverFill)
        XCTAssertEqual(hover.fillOverlayOpacity, 0)
        XCTAssertGreaterThan(hover.strokeOpacity, 0)
        XCTAssertEqual(focused.accent, .selected)
        XCTAssertFalse(focused.usesHoverFill)
        XCTAssertGreaterThan(focused.strokeOpacity, hover.strokeOpacity)
        XCTAssertFalse(disabled.usesHoverFill)
        XCTAssertEqual(disabled.fillOverlayOpacity, 0)
        XCTAssertEqual(disabled.foregroundOpacity, 0.45)
    }

    func testBoardUpdateCheckUsesUserFacingNotchStatus() {
        XCTAssertEqual(BoardUpdateStatus.workingLabel, "Checking for updates")
    }

    func testDecodesSummaryAndProviderNeutralWorkItems() throws {
        let summary = try decode("""
        {
          "query": "summary",
          "provider": null,
          "message": "Program summary: 1 indexed project.",
          "items": [
            {
              "project": {"name": "Relay Runner", "path": "/repo/relay-runner"},
              "open_tickets": 4,
              "active_runs": 2,
              "blocked": 1,
              "awaiting_merge": 1,
              "stale_runs": 0,
              "backlog_tickets": 1,
              "ready_tickets": 1,
              "in_progress_tickets": 1,
              "done_tickets": 1,
              "providers": ["Claude", "Codex"],
              "provider_health": []
            }
          ],
          "counts": {"projects": 1, "items": 1}
        }
        """)
        let inProgress = try decode("""
        {
          "query": "in_progress_lane",
          "provider": null,
          "message": "In progress: 2 tickets across 1 indexed project.",
          "items": [
            {
              "project": {"name": "Relay Runner", "path": "/repo/relay-runner"},
              "ticket_id": "RR-1",
              "title": "Build Program Board",
              "status": "active",
              "priority": "high",
              "depends_on": ["RR-0"],
              "run_id": 27,
              "attempt": 3,
              "run_state": "active",
              "provider": "Codex/gpt-5",
              "branch": "relay/rr-42",
              "worker_model": "strong",
              "worker_effort": "high",
              "worker_sizing_rationale": "Cross-provider dispatch enforcement.",
              "worker_provider_notes": "Codex uses model_reasoning_effort; Claude uses --effort.",
              "activity": "Editing Swift files"
            },
            {
              "project": {"name": "Relay Runner", "path": "/repo/relay-runner"},
              "ticket_id": "RR-2",
              "title": "Check Claude parity",
              "status": "active",
              "run_id": 28,
              "run_state": "active",
              "provider": "Claude/sonnet"
            }
          ],
          "counts": {"projects": 1, "items": 2}
        }
        """)
        let snapshot = ProgramDashboardSnapshot(
            summary: summary,
            backlogWork: emptyResponse(query: "backlog_lane"),
            readyWork: emptyResponse(query: "ready_lane"),
            inProgressWork: inProgress,
            doneWork: emptyResponse(query: "done_lane"),
            awaitingMerge: emptyResponse(query: "awaiting_merge")
        )

        XCTAssertTrue(snapshot.hasRegisteredProjects)
        XCTAssertTrue(snapshot.hasActiveWork)
        XCTAssertEqual(snapshot.projects.first?.providers, ["Claude", "Codex"])
        XCTAssertEqual(snapshot.projects.first?.backlogTickets, 1)
        XCTAssertEqual(snapshot.projects.first?.readyTickets, 1)
        XCTAssertEqual(snapshot.projects.first?.inProgressTickets, 1)
        XCTAssertEqual(snapshot.projects.first?.doneTickets, 1)
        XCTAssertEqual(snapshot.inProgressWork.items.map(\.ticketID), ["RR-2", "RR-1"])
        let codex = try XCTUnwrap(snapshot.inProgressWork.items.first { $0.ticketID == "RR-1" })
        XCTAssertEqual(codex.runID, "27")
        XCTAssertEqual(codex.priority, "high")
        XCTAssertEqual(codex.dependsOn, ["RR-0"])
        XCTAssertEqual(codex.workerModel, "strong")
        XCTAssertEqual(codex.workerEffort, "high")
        XCTAssertEqual(codex.attempt, "3")
        XCTAssertEqual(codex.workerSizingRationale, "Cross-provider dispatch enforcement.")
    }

    func testProjectSelectionFiltersCanonicalTicketLanesAcrossProjects() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 2,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientPath, backlog: 1, ready: 1, done: 1),
                    try projectItem(name: "Tools", path: toolsPath, backlog: 1, inProgress: 1),
                ]
            ),
            backlogWork: response(
                query: "backlog_lane",
                projects: 2,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-1", title: "Client backlog", status: "backlog"),
                    try ticketItem(projectName: "Tools", path: toolsPath, ticketID: "TL-1", title: "Tools backlog", status: "backlog"),
                ]
            ),
            readyWork: response(
                query: "ready_lane",
                projects: 2,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-2", title: "Client ready", status: "ready"),
                ]
            ),
            inProgressWork: response(
                query: "in_progress_lane",
                projects: 2,
                items: [
                    try ticketItem(
                        projectName: "Tools",
                        path: toolsPath,
                        ticketID: "TL-2",
                        title: "Tools active",
                        status: "in progress",
                        runID: 41,
                        runState: "active",
                        provider: "Claude/sonnet"
                    ),
                ]
            ),
            doneWork: response(
                query: "done_lane",
                projects: 2,
                items: [
                    try ticketItem(
                        projectName: "Client Dashboard",
                        path: clientPath,
                        ticketID: "CD-3",
                        title: "Client done",
                        status: "done",
                        runState: "awaiting_merge",
                        provider: "Codex/gpt-5"
                    ),
                ]
            ),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 2)
        )

        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: nil).map(\.ticketID), ["TL-1", "CD-1"])
        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: clientPath).map(\.ticketID), ["CD-1"])
        XCTAssertEqual(snapshot.ticketItems(in: .ready, selectedProjectPath: toolsPath).map(\.ticketID), [])
        XCTAssertEqual(snapshot.ticketItems(in: .inProgress, selectedProjectPath: toolsPath).map(\.provider), ["Claude/sonnet"])
        XCTAssertEqual(snapshot.ticketItems(in: .done, selectedProjectPath: clientPath).map(\.provider), ["Codex/gpt-5"])
        XCTAssertTrue(snapshot.containsProject(path: toolsPath))
        XCTAssertEqual(snapshot.projectName(for: toolsPath), "Tools")

        let model = ProgramBoardViewModel()
        model.snapshot = snapshot
        let allProjectsRequest = try XCTUnwrap(model.dropRequest(
            for: snapshot.ticketItems(in: .backlog, selectedProjectPath: nil)[0],
            sourceLane: .backlog,
            targetLane: .done
        ))
        XCTAssertEqual(allProjectsRequest.ticketID, "TL-1")
        XCTAssertEqual(allProjectsRequest.repoPath, toolsPath)

        model.selectProject(path: clientPath)
        let selectedProjectRequest = try XCTUnwrap(model.dropRequest(
            for: model.ticketItems(in: .backlog)[0],
            sourceLane: .backlog,
            targetLane: .ready
        ))
        XCTAssertEqual(selectedProjectRequest.ticketID, "CD-1")
        XCTAssertEqual(selectedProjectRequest.repoPath, clientPath)
        XCTAssertTrue(selectedProjectRequest.shouldDispatch)
    }

    func testProgramBoardTicketLanesSortByDashboardModificationKey() throws {
        let clientPath = "/missing/client-dashboard"
        let toolsPath = "/missing/tools"

        let snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 2,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientPath),
                    try projectItem(name: "Tools", path: toolsPath),
                ]
            ),
            backlogWork: response(
                query: "backlog_lane",
                projects: 2,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-90", title: "Old client backlog", status: "backlog", ticketModifiedAt: 1_700_000_000),
                    try ticketItem(projectName: "Tools", path: toolsPath, ticketID: "TL-8", title: "Middle tools backlog", status: "backlog", ticketModifiedAt: 1_700_000_500),
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-1", title: "Recent client backlog", status: "backlog", ticketModifiedAt: 1_700_000_900),
                ]
            ),
            readyWork: emptyResponse(query: "ready_lane", projects: 2),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 2),
            doneWork: emptyResponse(query: "done_lane", projects: 2),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 2)
        )

        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: nil).map(\.ticketID), ["CD-1", "TL-8", "CD-90"])
        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: clientPath).map(\.ticketID), ["CD-1", "CD-90"])
    }

    func testProgramBoardTicketLanesFallBackToNumericIdWhenModifiedAtTies() throws {
        let repoPath = "/missing/client-dashboard"

        let snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                items: [try projectItem(name: "Client Dashboard", path: repoPath)]
            ),
            backlogWork: response(
                query: "backlog_lane",
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: repoPath, ticketID: "CD-1", title: "Low id", status: "backlog", ticketModifiedAt: 1_700_000_000),
                    try ticketItem(projectName: "Client Dashboard", path: repoPath, ticketID: "CD-90", title: "High id", status: "backlog", ticketModifiedAt: 1_700_000_000),
                ]
            ),
            readyWork: emptyResponse(query: "ready_lane"),
            inProgressWork: emptyResponse(query: "in_progress_lane"),
            doneWork: emptyResponse(query: "done_lane"),
            awaitingMerge: emptyResponse(query: "awaiting_merge")
        )

        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: nil).map(\.ticketID), ["CD-90", "CD-1"])
    }

    func testProgramBoardViewModelSelectionRestoresAllTicketsWithoutReload() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 2,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientPath),
                    try projectItem(name: "Tools", path: toolsPath),
                ]
            ),
            backlogWork: response(
                query: "backlog_lane",
                projects: 2,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-1", title: "Client backlog", status: "backlog"),
                    try ticketItem(projectName: "Tools", path: toolsPath, ticketID: "TL-1", title: "Tools backlog", status: "backlog"),
                ]
            ),
            readyWork: emptyResponse(query: "ready_lane", projects: 2),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 2),
            doneWork: emptyResponse(query: "done_lane", projects: 2),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 2)
        )
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        model.selectProject(path: toolsPath)
        XCTAssertFalse(model.isAllSelected)
        XCTAssertEqual(model.selectedScopeTitle, "Tools")
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])

        model.selectAllProjects()
        XCTAssertTrue(model.isAllSelected)
        XCTAssertEqual(model.selectedScopeTitle, "All projects")
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1", "CD-1"])
    }

    func testProgramBoardCreateFlowRequiresProjectWhenAllSelectedAndPreselectsFilteredProject() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        model.beginCreate(in: .backlog)
        XCTAssertNil(model.creating?.selectedProjectPath)
        XCTAssertNil(model.createRequest(
            selectedProjectPath: nil,
            title: "  New client work  ",
            description: "Describe it."
        ))
        XCTAssertNil(model.createRequest(
            selectedProjectPath: "/repo/unknown",
            title: "Unknown work",
            description: "This should not mint."
        ))

        let allProjectsRequest = try XCTUnwrap(model.createRequest(
            selectedProjectPath: toolsPath,
            title: "  New tools work  ",
            description: "Build the tools flow."
        ))
        XCTAssertEqual(allProjectsRequest.repoPath, toolsPath)
        XCTAssertEqual(allProjectsRequest.status, .backlog)
        XCTAssertEqual(allProjectsRequest.title, "New tools work")
        XCTAssertFalse(allProjectsRequest.shouldDispatch)

        model.selectProject(path: clientPath)
        model.beginCreate(in: .ready)
        XCTAssertEqual(model.creating?.selectedProjectPath, clientPath)
        let selectedProjectRequest = try XCTUnwrap(model.createRequest(
            selectedProjectPath: model.creating?.selectedProjectPath,
            title: "",
            description: "Queued work."
        ))
        XCTAssertEqual(selectedProjectRequest.repoPath, clientPath)
        XCTAssertEqual(selectedProjectRequest.status, .ready)
        XCTAssertEqual(selectedProjectRequest.title, "Untitled")
        XCTAssertTrue(selectedProjectRequest.shouldDispatch)
    }

    func testProgramBoardMultiSelectionShowsEachSelectedProjectsTicketsAndClears() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let otherPath = "/repo/other"
        let snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 3,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientPath),
                    try projectItem(name: "Tools", path: toolsPath),
                    try projectItem(name: "Other", path: otherPath),
                ]
            ),
            backlogWork: response(
                query: "backlog_lane",
                projects: 3,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-1", title: "Client", status: "backlog"),
                    try ticketItem(projectName: "Tools", path: toolsPath, ticketID: "TL-1", title: "Tools", status: "backlog"),
                    try ticketItem(projectName: "Other", path: otherPath, ticketID: "OT-1", title: "Other", status: "backlog"),
                ]
            ),
            readyWork: emptyResponse(query: "ready_lane", projects: 3),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 3),
            doneWork: emptyResponse(query: "done_lane", projects: 3),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 3)
        )
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        XCTAssertTrue(model.isAllSelected)
        XCTAssertEqual(Set(model.ticketItems(in: .backlog).map(\.ticketID)), ["CD-1", "TL-1", "OT-1"])
        XCTAssertTrue(model.showsProjectContext)

        model.toggleProject(path: clientPath)
        XCTAssertEqual(model.selectedProjectPaths, [clientPath])
        XCTAssertEqual(model.selectedProjectPath, clientPath)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["CD-1"])
        XCTAssertFalse(model.showsProjectContext)
        XCTAssertEqual(model.selectedScopeTitle, "Client Dashboard")

        model.toggleProject(path: toolsPath)
        XCTAssertEqual(model.selectedProjectPaths, [clientPath, toolsPath])
        XCTAssertNil(model.selectedProjectPath)
        XCTAssertFalse(model.isAllSelected)
        XCTAssertTrue(model.showsProjectContext)
        XCTAssertEqual(Set(model.ticketItems(in: .backlog).map(\.ticketID)), ["CD-1", "TL-1"])
        XCTAssertEqual(model.selectedScopeTitle, "2 projects")
        XCTAssertTrue(model.isProjectSelected(path: toolsPath))
        XCTAssertFalse(model.isProjectSelected(path: otherPath))
        XCTAssertNotEqual(model.selectionScopeID, "all")

        model.toggleProject(path: clientPath)
        XCTAssertEqual(model.selectedProjectPaths, [toolsPath])
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])

        model.toggleProject(path: toolsPath)
        XCTAssertTrue(model.isAllSelected)
        model.toggleProject(path: clientPath)
        model.toggleProject(path: otherPath)
        model.selectAllProjects()
        XCTAssertTrue(model.isAllSelected)
        XCTAssertEqual(model.selectionScopeID, "all")
        XCTAssertEqual(Set(model.ticketItems(in: .backlog).map(\.ticketID)), ["CD-1", "TL-1", "OT-1"])

        model.selectProject(path: otherPath)
        model.toggleProject(path: clientPath)
        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPaths: [otherPath, clientPath]).count, 2)
    }

    func testProgramBoardCreateFlowRequiresProjectForNoneOrSeveralSelectedProjects() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let model = ProgramBoardViewModel()
        model.snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)

        model.beginCreate(in: .backlog)
        XCTAssertNil(model.creating?.selectedProjectPath)

        model.toggleProject(path: clientPath)
        model.beginCreate(in: .backlog)
        XCTAssertEqual(model.creating?.selectedProjectPath, clientPath)

        model.toggleProject(path: toolsPath)
        model.beginCreate(in: .backlog)
        XCTAssertNil(model.creating?.selectedProjectPath)
    }

    func testSelectionDropsProjectsRemovedFromTheSnapshotAndKeepsTheRest() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let model = ProgramBoardViewModel()
        model.setProjectScope([clientPath, toolsPath], selectedProjectPaths: [clientPath, toolsPath, "/repo/gone"])
        XCTAssertEqual(model.selectedProjectPaths, [clientPath, toolsPath])
        model.setProjectScope([clientPath], selectedProjectPaths: [clientPath, toolsPath])
        XCTAssertEqual(model.selectedProjectPaths, [clientPath])
    }

    func testTicketCardsNameTheirOneIssue() throws {
        func item(_ extra: [String: Any]) throws -> ProgramStatusItem {
            try decodeItem([
                "project": ["name": "Relay", "path": "/repo/relay"],
                "ticket_id": "RR-1",
                "title": "Ship it",
                "status": "in_progress",
            ].merging(extra) { $1 })
        }

        XCTAssertNil(try item([:]).programCardIssue)
        XCTAssertEqual(
            try item(["status": "verification_blocked", "last_error": "verification blocked: needs a device"]).programCardIssue,
            ProgramCardIssue(title: "Verification", detail: "verification blocked: needs a device")
        )
        XCTAssertEqual(try item(["run_state": "integration_blocked"]).programCardIssue?.title, "Integration")
        XCTAssertEqual(
            try item(["blocked_by": ["RR-7", "RR-9"], "last_error": "boom"]).programCardIssue,
            ProgramCardIssue(title: "Dependency", detail: "Waiting on RR-7, RR-9")
        )
        XCTAssertEqual(try item(["last_error": "worker crashed"]).programCardIssue?.title, "Error")
        XCTAssertNil(try item(["status": "done", "last_error": "old failure"]).programCardIssue)
    }

    func testProjectRowFilterMatchesNameOrPathAndLeadsWithGeneralTasks() throws {
        let general = "/Users/me/Library/Application Support/relay-runner/general-tasks"
        let items = [
            try projectItem(name: "Client Dashboard", path: "/repo/client-dashboard"),
            try projectItem(name: "Tools", path: "/work/toolbox"),
            try projectItem(name: "general-tasks", path: general),
        ]

        XCTAssertEqual(
            ProgramProjectRowFilter.visibleProjects(items, query: "").map(\.project?.name),
            ["general-tasks", "Client Dashboard", "Tools"]
        )
        XCTAssertEqual(
            ProgramProjectRowFilter.visibleProjects(items, query: "dash").map(\.project?.name),
            ["Client Dashboard"]
        )
        XCTAssertEqual(
            ProgramProjectRowFilter.visibleProjects(items, query: "  toolbox ").map(\.project?.name),
            ["Tools"]
        )
        XCTAssertEqual(ProgramProjectRowFilter.visibleProjects(items, query: "nothing-here").count, 0)
        XCTAssertEqual(
            ProgramProjectRowFilter.visibleProjects(items, query: "").count,
            3,
            "clearing the query restores every row"
        )
    }

    func testProgramBoardTicketCreatorWritesOnlySelectedProjectAndClearsDraft() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        try writeConfig(repo: clientRepo, prefix: "CD", nextID: 3)
        try writeConfig(repo: toolsRepo, prefix: "TL", nextID: 7)

        let request = ProgramBoardCreateRequest(
            repoPath: toolsRepo.path,
            status: .ready,
            title: "Build tools flow",
            description: "Implement the selected project flow."
        )
        let result = try ProgramBoardTicketCreator.create(request)

        XCTAssertEqual(result.ticket.id, "TL-7")
        XCTAssertEqual(result.ticket.status, .ready)
        XCTAssertFalse(result.ticket.draft)
        XCTAssertTrue(result.shouldDispatch)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".orchestrator").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: clientRepo.appendingPathComponent(".orchestrator/CD-3.md").path
        ))
        XCTAssertEqual(
            try String(contentsOf: clientRepo.appendingPathComponent(".orchestrator/config.toml"), encoding: .utf8),
            """
            prefix = "CD"
            next_id = 3

            """
        )
        XCTAssertEqual(
            try String(contentsOf: toolsRepo.appendingPathComponent(".orchestrator/config.toml"), encoding: .utf8),
            """
            prefix = "TL"
            next_id = 8

            """
        )

        let ticketContents = try String(
            contentsOf: toolsRepo.appendingPathComponent(".orchestrator/TL-7.md"),
            encoding: .utf8
        )
        let ticket = try TicketParser.parse(contents: ticketContents)
        XCTAssertEqual(ticket.title, "Build tools flow")
        XCTAssertEqual(ticket.description, "Implement the selected project flow.")
        XCTAssertFalse(ticket.draft)
    }

    func testProgramBoardTicketCreatorIngestsImageAttachments() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        try writeConfig(repo: repo, prefix: "TL", nextID: 7)
        let sourceDirectory = root.appendingPathComponent("designs", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sourceDirectory,
            withIntermediateDirectories: true
        )
        let sourceImage = sourceDirectory.appendingPathComponent("Settings Layout.PNG")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: sourceImage)
        let secondImage = sourceDirectory.appendingPathComponent("Mobile Mockup.jpeg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: secondImage)

        let request = ProgramBoardCreateRequest(
            repoPath: repo.path,
            status: .backlog,
            title: "Implement settings design",
            description: "Match the attached design.",
            imageURLs: [sourceImage, secondImage]
        )
        let result = try ProgramBoardTicketCreator.create(request)

        let storedImage = repo.appendingPathComponent(
            ".orchestrator/attachments/TL-7/Settings-Layout.png"
        )
        XCTAssertEqual(try Data(contentsOf: storedImage), Data([0x89, 0x50, 0x4E, 0x47]))
        XCTAssertEqual(
            TicketParser.extractImageAttachmentPaths(result.ticket.body),
            [
                "attachments/TL-7/Settings-Layout.png",
                "attachments/TL-7/Mobile-Mockup.jpeg",
            ]
        )
        XCTAssertTrue(
            result.ticket.body.contains(
                "- ![Settings-Layout.png](attachments/TL-7/Settings-Layout.png)"
            )
        )
    }

    func testProgramBoardViewModelReloadUsesDashboardFetcherForAllAndSelectedScopes() async throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let spy = ProgramDashboardFetchSpy(results: [.success(snapshot)], delayNanoseconds: 10_000_000)
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)

        let allTask = model.reload()
        XCTAssertEqual(model.reloadState, .loading)
        await allTask.value

        XCTAssertEqual(spy.callCount, 1)
        XCTAssertEqual(model.reloadState, .succeeded)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1", "CD-1"])

        model.selectProject(path: toolsPath)
        await model.reload().value

        XCTAssertEqual(spy.callCount, 2)
        XCTAssertEqual(model.selectedScopeTitle, "Tools")
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])
    }

    func testWarmUpFetchKeepsRunningThroughAnOpeningOfTheSameProjects() async throws {
        // RR-471: opening the Workspace waits for a running warm-up instead of
        // cancelling it and fetching the board again.
        let snapshot = try programBoardSnapshot(clientPath: "/repo/client-dashboard", toolsPath: "/repo/tools")
        let spy = ProgramDashboardFetchSpy(results: [.success(snapshot)], delayNanoseconds: 20_000_000)
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        model.setProjectScope(["/repo/client-dashboard", "/repo/tools"])

        let warmUp = try XCTUnwrap(model.reloadIfIdle(inBackground: true))
        model.setProjectScope(["/repo/client-dashboard", "/repo/tools"], selectedProjectPath: "/repo/tools")
        model.prepareForOpening()

        XCTAssertTrue(model.hasReloadInFlight)
        XCTAssertNotNil(model.inFlightReloadTask)
        await warmUp.value
        XCTAssertEqual(spy.callCount, 1)
        XCTAssertEqual(model.snapshot, snapshot)
        XCTAssertEqual(model.reloadState, .succeeded)
    }

    func testWarmUpFetchForOtherProjectsNeverLandsAsTheBoard() async throws {
        let snapshot = try programBoardSnapshot(clientPath: "/repo/client-dashboard", toolsPath: "/repo/tools")
        let spy = ProgramDashboardFetchSpy(results: [.success(snapshot)], delayNanoseconds: 20_000_000)
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        model.setProjectScope(["/repo/client-dashboard", "/repo/tools"])

        let warmUp = try XCTUnwrap(model.reloadIfIdle(inBackground: true))
        model.setProjectScope(["/repo/other"])

        XCTAssertFalse(model.hasReloadInFlight)
        await warmUp.value
        XCTAssertNil(model.snapshot)

        model.prepareForOpening()
        XCTAssertFalse(model.hasReloadInFlight)
    }

    func testBoardChangeRefreshSkipsTheReadySweepAndOtherReloadsKeepIt() async throws {
        let snapshot = try programBoardSnapshot(clientPath: "/repo/client-dashboard", toolsPath: "/repo/tools")
        let requests = LockedDashboardRequests()
        let model = ProgramBoardViewModel(fetchDashboardRequest: { request in
            requests.append(request)
            return snapshot
        })
        model.setProjectScope(["/repo/client-dashboard"])

        await model.reload().value
        await model.refreshInBackground().value
        await model.refreshInBackground(sweepsReadyTickets: false).value
        let changed = try XCTUnwrap(model.reloadIfIdle(inBackground: true, sweepsReadyTickets: false))
        await changed.value

        XCTAssertEqual(requests.values.map(\.sweepsReadyTickets), [true, true, false, false])
        XCTAssertEqual(Set(requests.values.map(\.repoPaths)), [["/repo/client-dashboard"]])
    }

    func testProgramBoardViewModelReloadPassesWorkspaceProjectScopeToDashboardFetcher() async throws {
        let snapshot = try programBoardSnapshot(
            clientPath: "/demo/aurora-web",
            toolsPath: "/demo/harbor-api"
        )
        let spy = ScopedProgramDashboardFetchSpy(snapshot: snapshot)
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        model.projectPaths = ["/demo/aurora-web", "/demo/harbor-api"]

        await model.reload().value

        XCTAssertEqual(spy.scopes, [["/demo/aurora-web", "/demo/harbor-api"]])
    }

    func testProgramBoardViewModelPreservesScopedPathWhileMatchingCanonicalSnapshot() async throws {
        let alias = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("relay-runner-path-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("project", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: alias.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: alias, withIntermediateDirectories: true)

        let canonicalPath = "/private\(alias.path)"
        let snapshot = try programBoardSnapshot(
            clientPath: canonicalPath,
            toolsPath: "/demo/harbor-api"
        )
        let spy = ScopedProgramDashboardFetchSpy(snapshot: snapshot)
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)

        model.setProjectScope([alias.path])
        await model.reload().value

        XCTAssertEqual(spy.scopes, [[alias.path]])
        XCTAssertNil(model.selectedProjectPath)
        XCTAssertNotNil(model.snapshot)

        model.setProjectScope([alias.path], selectedProjectPath: canonicalPath)

        XCTAssertEqual(model.selectedProjectPath, alias.path)
        XCTAssertEqual(model.selectedSessionProjectPath, alias.path)
        XCTAssertEqual(model.projectTargets.first?.path, alias.path)
        XCTAssertFalse(model.ticketItems(in: .backlog).isEmpty)
        XCTAssertNotNil(model.snapshot)
    }

    func testProgramBoardViewModelReloadFailureKeepsPreviousDataVisible() async throws {
        let previous = try programBoardSnapshot(
            clientPath: "/repo/client-dashboard",
            toolsPath: "/repo/tools"
        )
        let spy = ProgramDashboardFetchSpy(results: [
            .failure(ProgramBoardTestError(message: "daemon unavailable")),
        ])
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        model.snapshot = previous

        await model.reload().value

        XCTAssertEqual(spy.callCount, 1)
        XCTAssertEqual(model.snapshot, previous)
        let incidentID = try XCTUnwrap(model.workspaceIncidentID)
        let expectedMessage = "daemon unavailable Incident \(incidentID)."
        XCTAssertEqual(model.errorMessage, expectedMessage)
        XCTAssertEqual(model.reloadState, .failed(expectedMessage))
        XCTAssertEqual(model.workspaceRetryAttempt, 1)
        XCTAssertNotNil(model.supportBundlePreview)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1", "CD-1"])
    }

    func testProgramBoardViewModelBackgroundRefreshKeepsPersistentErrorSteady() async throws {
        let snapshot = try programBoardSnapshot(
            clientPath: "/repo/client-dashboard",
            toolsPath: "/repo/tools"
        )
        let spy = ProgramDashboardFetchSpy(
            results: [
                .failure(ProgramBoardTestError(message: "daemon unavailable")),
                .failure(ProgramBoardTestError(message: "daemon unavailable")),
                .success(snapshot),
            ],
            delayNanoseconds: 10_000_000
        )
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        model.snapshot = snapshot

        await model.refreshInBackground().value
        let failedMessage = try XCTUnwrap(model.errorMessage)
        let failedPreview = try XCTUnwrap(model.supportBundlePreview)

        let retry = model.refreshInBackground()
        XCTAssertEqual(model.errorMessage, failedMessage)
        XCTAssertEqual(model.supportBundlePreview, failedPreview)
        await retry.value
        XCTAssertEqual(model.errorMessage, failedMessage)

        await model.refreshInBackground().value
        XCTAssertEqual(spy.callCount, 3)
        XCTAssertEqual(model.reloadState, .succeeded)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.supportBundlePreview)
    }

    func testProgramBoardViewModelHealthyPollJournalsAndRendersNothingNew() async throws {
        // RR-440: the 10 s Workspace poll journaled a new started/ready
        // incident and re-rendered the board each time nothing had changed.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-quiet-refresh-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let diagnostics = RelayDiagnostics(directory: root)
        let snapshot = try programBoardSnapshot(
            clientPath: "/repo/client-dashboard",
            toolsPath: "/repo/tools"
        )
        let spy = ProgramDashboardFetchSpy(results: [
            .success(snapshot),
            .success(snapshot),
            .failure(ProgramBoardTestError(message: "daemon unavailable")),
            .success(snapshot),
        ])
        let model = ProgramBoardViewModel(fetchDashboard: { _ in try await spy.fetch() }, diagnostics: diagnostics)

        await model.reload().value
        XCTAssertEqual(diagnostics.preview().eventCount, 2)

        final class Flag: @unchecked Sendable { var raised = false }
        let snapshotChanged = Flag()
        withObservationTracking { _ = model.snapshot } onChange: { snapshotChanged.raised = true }
        await model.refreshInBackground().value
        XCTAssertFalse(snapshotChanged.raised)
        XCTAssertEqual(diagnostics.preview().eventCount, 2)

        await model.refreshInBackground().value
        let incidentID = try XCTUnwrap(model.workspaceIncidentID)
        XCTAssertEqual(diagnostics.preview().eventCount, 4, "a failed poll opens an incident")

        await model.refreshInBackground().value
        XCTAssertEqual(diagnostics.preview().eventCount, 6, "the next success closes it")
        XCTAssertNotEqual(model.workspaceIncidentID, incidentID)
        XCTAssertNil(model.workspaceIncidentID)
        XCTAssertEqual(model.reloadState, .succeeded)
        XCTAssertEqual(spy.callCount, 4)
    }

    func testProgramBoardViewModelSlowReloadIgnoresPollingRefreshUntilSettled() async throws {
        let snapshot = try programBoardSnapshot(
            clientPath: "/repo/client-dashboard",
            toolsPath: "/repo/tools"
        )
        let spy = ProgramDashboardFetchSpy(
            results: [.success(snapshot)],
            delayNanoseconds: 50_000_000
        )
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)

        let firstLoad = try XCTUnwrap(model.reloadIfIdle(inBackground: false))

        XCTAssertTrue(model.hasReloadInFlight)
        XCTAssertNil(model.reloadIfIdle(inBackground: false))
        XCTAssertNil(model.reloadIfIdle(inBackground: true))

        await firstLoad.value

        XCTAssertFalse(model.hasReloadInFlight)
        XCTAssertEqual(spy.callCount, 1)
        XCTAssertEqual(model.reloadState, .succeeded)
    }

    func testProgramBoardFirstLoadStaysLoadingWhileServiceRefreshes() async throws {
        let snapshot = try programBoardSnapshot(
            clientPath: "/repo/client-dashboard",
            toolsPath: "/repo/tools"
        )
        let spy = ProgramDashboardFetchSpy(results: [
            .failure(OrchestratorClientError.badStatus(
                503,
                #"{"error":"Program Workspace refresh is still in progress; retry shortly.","retryable":true}"#
            )),
            .success(snapshot),
        ])
        let backoffStarted = expectation(description: "Waiting for the busy service")
        let (backoff, resumeBackoff) = AsyncStream<Void>.makeStream()
        defer { resumeBackoff.finish() }
        let model = ProgramBoardViewModel(fetchDashboard: {
            try await OrchestratorClient.fetchProgramDashboardEnsuringDaemon(
                retryDelaysNanoseconds: [1],
                fetchDashboard: spy.fetch,
                ensureDaemon: {
                    XCTFail("A refreshing service is already running")
                    return .ready
                },
                sleep: { _ in
                    backoffStarted.fulfill()
                    for await _ in backoff { break }
                }
            )
        })

        let load = model.reload()
        await fulfillment(of: [backoffStarted], timeout: 2)
        XCTAssertEqual(model.reloadState, .loading)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.supportBundlePreview)
        XCTAssertNil(model.reloadIfIdle(inBackground: true))
        XCTAssertEqual(ProgramBoardContentPresentation.resolve(
            hasSnapshot: model.snapshot != nil,
            hasRegisteredProjects: false,
            reloadState: model.reloadState
        ), .settingUp)

        resumeBackoff.yield(())
        await load.value
        XCTAssertEqual(spy.callCount, 2)
        XCTAssertEqual(model.snapshot, snapshot)
        XCTAssertEqual(model.reloadState, .succeeded)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.workspaceIncidentID)
    }

    func testProgramBoardViewModelExplainsPersistentLocalServiceFailure() {
        XCTAssertEqual(
            ProgramBoardViewModel.reloadErrorMessage(for: URLError(.cannotConnectToHost)),
            "Relay Runner couldn’t reconnect to its local workspace service. Try again, or reopen the app if the problem continues."
        )
    }

    func testProgramBoardViewModelPrepareForOpeningPreservesVisibleSnapshot() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let item = try XCTUnwrap(snapshot.ticketItems(in: .backlog, selectedProjectPath: nil).first)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot
        model.reloadState = .failed("stale")
        model.errorMessage = "stale"
        model.selectProject(path: clientPath)
        model.selectTicket(item)
        model.beginCreate(in: .backlog)
        model.beginDrag(
            item: item,
            sourceLane: .backlog,
            location: CGPoint(x: 12, y: 34),
            cardCenterOffset: .zero,
            target: ProgramBoardDropTarget(lane: .ready, isValid: true)
        )

        model.prepareForOpening()

        XCTAssertEqual(model.snapshot, snapshot)
        XCTAssertEqual(model.reloadState, .idle)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.selectedProjectPath, clientPath)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["CD-1"])
        XCTAssertNil(model.selectedTicketDetail)
        XCTAssertNil(model.creating)
        XCTAssertNil(model.editing)
        XCTAssertNil(model.dragItemID)
        XCTAssertNil(model.dragTarget)
        XCTAssertNil(model.dragPreview)
    }

    func testProgramBoardViewModelTracksActiveSessionForHeaderActions() {
        let model = ProgramBoardViewModel()

        XCTAssertFalse(model.hasActiveSession)

        model.hasActiveSession = true

        XCTAssertTrue(model.hasActiveSession)
    }

    func testProgramStatusItemActiveWorkerBadgeShowsActivity() throws {
        let active = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-117",
            title: "Add End Session",
            status: "active",
            runID: 155,
            runState: "active",
            activity: "Running Swift tests"
        )
        let fallback = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-118",
            title: "No activity yet",
            status: "active",
            runID: 156,
            runState: "active"
        )

        XCTAssertEqual(active.activeWorkerBadgeLabel, "Running Swift tests")
        XCTAssertEqual(fallback.activeWorkerBadgeLabel, "Running")
    }

    func testProgramStatusItemCardPresentationOrdersMetadataAndShowsAgentActivity() throws {
        let codexActive = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-117",
            title: "Add End Session",
            status: "active",
            runID: 155,
            runState: "active",
            activity: "Reviewing code",
            provider: "Codex/gpt-5"
        )
        let claudeActive = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-118",
            title: "Check Claude parity",
            status: "active",
            runID: 156,
            runState: "active",
            activity: "Running Swift tests",
            provider: "Claude/sonnet"
        )

        XCTAssertEqual(codexActive.programCardMetadataParts, ["RR-117"])
        XCTAssertEqual(codexActive.programAgentActivityLine, "Reviewing code")
        XCTAssertEqual(claudeActive.programAgentActivityLine, "Running Swift tests")
    }

    func testProgramBoardViewModelExposesSelectedProjectForSessionLaunch() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        XCTAssertNil(model.selectedSessionProjectPath)

        model.selectProject(path: clientPath)
        XCTAssertEqual(model.selectedSessionProjectPath, clientPath)

        model.selectProject(path: "/repo/missing")
        XCTAssertNil(model.selectedSessionProjectPath)
    }

    func testProgramBoardViewModelApplyTicketMovesVisibleTicketImmediately() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        model.applyTicket(ticket(id: "CD-1", status: .ready), projectPath: clientPath)

        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])
        XCTAssertEqual(model.ticketItems(in: .ready).map(\.ticketID), ["CD-1"])
        XCTAssertEqual(model.ticketItems(in: .ready).first?.status, "ready")
        XCTAssertEqual(model.snapshot?.backlogWork.counts.items, 1)
        XCTAssertEqual(model.snapshot?.readyWork.counts.items, 1)
    }

    func testProgramBoardViewModelRemoveTicketUpdatesVisibleSnapshotImmediately() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        model.removeTicket(ticketID: "CD-1", projectPath: clientPath)

        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])
        XCTAssertEqual(model.snapshot?.backlogWork.counts.items, 1)
    }

    func testTicketCardUsesCreationDateWithoutFallingBackToModificationDate() throws {
        let payload = Data(#"{"ticket_id":"RR-378","project":{"name":"Relay Runner","path":"/repo/relay-runner"},"ticket_created_at":1790128800,"ticket_modified_at":1790215200}"#.utf8)
        let item = try JSONDecoder().decode(ProgramStatusItem.self, from: payload)
        XCTAssertEqual(item.programCardMetadataParts, ["RR-378", "23 Sep 2026"])
        XCTAssertEqual(ProgramBoardDate.label(iso8601: "2026-09-23T00:25:27.031298Z"), "23 Sep 2026")
        XCTAssertNil(ProgramBoardDate.label(iso8601: "invalid"))
    }

    func testGlobalNotesStayVisibleAcrossProjectsAndBacklogContainsOnlyTickets() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let model = ProgramBoardViewModel()
        model.projectPaths = [clientPath, toolsPath]
        model.snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        model.noteItems = [
            noteItem(id: "CD-N999", number: 999, projectName: "Client Dashboard", path: clientPath),
            noteItem(id: "TL-N2", number: 2, projectName: "Tools", path: toolsPath),
            noteItem(id: "CD-N1000", number: 1000, projectName: "Client Dashboard", path: clientPath),
        ]

        XCTAssertEqual(ProgramBoardLane.allCases.map(\.title), ["Backlog", "Queued", "In progress", "Done"])
        XCTAssertEqual(model.visibleNotes.map(\.card.noteID), ["CD-N1000", "CD-N999", "TL-N2"])
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1", "CD-1"])
        XCTAssertEqual(model.workItems(in: .backlog).count, 2)
        XCTAssertTrue(model.workItems(in: .backlog).allSatisfy { if case .ticket = $0 { return true }; return false })
        XCTAssertEqual(model.workItems(in: .ready).count, model.ticketItems(in: .ready).count)

        model.selectProject(path: clientPath)
        XCTAssertEqual(model.visibleNotes.map(\.card.noteID), ["CD-N1000", "CD-N999", "TL-N2"])
        XCTAssertEqual(model.workItems(in: .backlog).count, 1)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["CD-1"])
    }

    func testGlobalCodeDecodesAndSearchesWithoutChangingRecoveryIdentity() throws {
        let legacy = noteItem(id: "RR-N19", number: 19, projectName: "Relay", path: GlobalNoteStore.repositoryPath)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy.card)) as? [String: Any])
        payload["global_code"] = "N27"
        let card = try JSONDecoder().decode(RelayProjectNoteCard.self, from: JSONSerialization.data(withJSONObject: payload))
        let item = ProgramBoardNoteItem(card: card, projectName: legacy.projectName,
                                        projectPath: legacy.projectPath, sync: legacy.sync)
        XCTAssertEqual(item.code, "N27")
        XCTAssertEqual(item.noteNumber, 27)
        XCTAssertEqual(item.card.noteID, "RR-N19")
        let model = ProgramBoardViewModel()
        model.noteItems = [item]
        model.noteQuery = "N27"
        XCTAssertEqual(model.visibleNotes.map(\.id), [item.id])
        model.noteQuery = "RR-N19"
        XCTAssertTrue(model.visibleNotes.isEmpty)
    }

    func testNoteBacklogItemsCannotEnterTicketDropOrDispatchPolicy() throws {
        let clientPath = "/repo/client-dashboard"
        let note = noteItem(
            id: "CD-N1000",
            number: 1000,
            projectName: "Client Dashboard",
            path: clientPath
        )
        let ticket = try ticketItem(
            projectName: "Client Dashboard",
            path: clientPath,
            ticketID: "CD-1",
            title: "Client backlog",
            status: "backlog"
        )

        XCTAssertNil(ProgramBoardDropPolicy.request(
            for: .note(note),
            sourceLane: .backlog,
            targetLane: .ready
        ))
        XCTAssertEqual(
            ProgramBoardDropPolicy.request(
                for: .ticket(ticket),
                sourceLane: .backlog,
                targetLane: .ready
            ),
            ProgramBoardDropRequest(
                ticketID: "CD-1",
                repoPath: clientPath,
                targetStatus: .ready,
                shouldDispatch: true
            )
        )
    }

    func testNoteStatusDoesNotClaimSavedBeforeMaterialization() {
        let item = noteItem(
            id: "RR-N1",
            number: 1,
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            materialized: false,
            syncState: "pending"
        )

        XCTAssertEqual(item.recordingLabel, "Saving")
        XCTAssertEqual(item.syncLabel, "Remote sync pending")
    }

    @MainActor
    func testGlobalNotesRefreshWithoutProjectsAndIgnoreDashboardFailure() async {
        let item = noteItem(id: "RR-N1", number: 1, projectName: "", path: GlobalNoteStore.repositoryPath)
        let model = ProgramBoardViewModel(fetchDashboard: { _ in throw NSError(domain: "offline project", code: 1) })
        model.setNoteFetcher { paths in
            XCTAssertEqual(paths, [GlobalNoteStore.repositoryPath])
            return ProgramBoardNoteLoadResult(notes: [item], errorMessage: nil)
        }
        await model.reload().value
        await model.refreshNotes()
        XCTAssertEqual(model.visibleNotes.map(\.id), [item.id])
        model.beginNoteDetail(item)
        model.selectProject(path: "/repo/another")
        XCTAssertEqual(model.selectedNoteDetail?.item.id, item.id)
        model.noteQuery = "RR-N1"
        XCTAssertEqual(model.visibleNotes.count, 1)
        model.noteQuery = "unmatched"
        XCTAssertTrue(model.visibleNotes.isEmpty)
    }

    @MainActor
    func testViewNoteBelongsToTheOpenNote() {
        let first = noteItem(id: "RR-N1", number: 1, projectName: "p", path: "/repo/p")
        let second = noteItem(id: "RR-N2", number: 2, projectName: "p", path: "/repo/p")
        let model = ProgramBoardViewModel(fetchDashboard: { .empty() })
        model.beginNoteDetail(first)
        XCTAssertFalse(model.selectedNoteDetail?.canViewNote ?? true, "Nothing to view while the note loads")
        model.selectedNoteDetail = ProgramBoardNoteDetail(
            item: first, transcript: "Hello", isLoading: false, errorMessage: nil
        )
        XCTAssertTrue(model.selectedNoteDetail?.canViewNote ?? false)

        model.viewedNoteID = first.id
        XCTAssertEqual(model.noteBodyModal?.transcript, "Hello")
        // A refresh of the same note keeps View note open.
        model.selectedNoteDetail = ProgramBoardNoteDetail(
            item: first, transcript: "Hello again", isLoading: false, errorMessage: nil
        )
        XCTAssertEqual(model.noteBodyModal?.transcript, "Hello again")
        XCTAssertTrue(model.closeViewedDetail())
        XCTAssertNil(model.noteBodyModal)
        XCTAssertFalse(model.closeViewedDetail(), "Nothing left to close")

        model.viewedNoteID = first.id
        model.beginNoteDetail(second)
        XCTAssertNil(model.viewedNoteID, "Opening another note closes View note")
        model.beginNoteDetail(first)
        XCTAssertNil(model.noteBodyModal, "Reopening a note does not reopen View note")
    }

    func testNoteDetailShowsTheSummaryUnderItsTitleAndOneScrollView() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let board = try String(contentsOf: root, encoding: .utf8)
        let start = try XCTUnwrap(board.range(of: "private struct ProgramNoteDetailPanel: View {"))
        let end = try XCTUnwrap(board.range(of: "/// Everything that inserts or removes a control", range: start.upperBound..<board.endIndex))
        let panel = String(board[start.upperBound..<end.lowerBound])
        XCTAssertFalse(panel.contains("\"Summary\""), "No separate Summary heading")
        XCTAssertFalse(panel.contains("ScrollView"), "The chat is the pane's only scroll view")
        XCTAssertTrue(panel.contains("title: \"View note\""))
        let title = try XCTUnwrap(panel.range(of: "RelaySwap(detail.item.title"))
        let summary = try XCTUnwrap(panel.range(of: "metadata?.summary"))
        let actions = try XCTUnwrap(panel.range(of: "ProgramDetailActionButton("))
        XCTAssertTrue(title.lowerBound < summary.lowerBound && summary.lowerBound < actions.lowerBound,
                      "The summary sits directly under the title, above the actions")
    }

    @MainActor
    func testGlobalNotesKeepCacheDuringOutageAndRecoverSilently() async {
        let first = noteItem(id: "RR-N1", number: 1, projectName: "", path: GlobalNoteStore.repositoryPath)
        let second = noteItem(id: "RR-N2", number: 2, projectName: "", path: GlobalNoteStore.repositoryPath)
        let model = ProgramBoardViewModel()
        model.noteItems = [first]
        model.setNoteFetcher { _ in ProgramBoardNoteLoadResult(notes: [], errorMessage: "Unavailable") }
        await model.refreshNotes()
        XCTAssertEqual(model.noteItems.map(\.id), [first.id])
        XCTAssertEqual(model.noteLoadErrorMessage, "Unavailable", "The outage is named instead of hidden")
        model.setNoteFetcher { _ in ProgramBoardNoteLoadResult(notes: [first, second], errorMessage: nil) }
        await model.refreshNotes()
        XCTAssertEqual(model.noteItems.map(\.id), [first.id, second.id])
        XCTAssertNil(model.noteLoadErrorMessage)
        model.setNoteFetcher { _ in .empty }
        await model.refreshNotes()
        XCTAssertTrue(model.noteItems.isEmpty)
    }

    @MainActor
    func testNotesStayLoadingUntilTheFirstFetchFinishes() async {
        let model = ProgramBoardViewModel()
        XCTAssertFalse(model.notesLoaded, "An empty library before the first fetch is still loading")
        model.setNoteFetcher { _ in ProgramBoardNoteLoadResult(notes: [], errorMessage: "Unavailable") }
        await model.refreshNotes()
        XCTAssertTrue(model.notesLoaded, "A failed first fetch still ends loading")
        XCTAssertTrue(model.noteItems.isEmpty)
    }

    @MainActor
    func testNoteDetailDisplaysTranscriptButCopiesCompleteMarkdown() async throws {
        let item = noteItem(id: "RR-N1", number: 1, projectName: "Relay Runner", path: "/repo/relay-runner")
        let model = ProgramBoardViewModel()
        let markdown = "---\nnote_id: RR-N1\n---\n# Planning — café\n\n## Summary\nA complete note.\n\n## Transcript\n<!-- relay-note-segment -->\nFirst paragraph.\n\nSecond paragraph.\n"
        let response = RelayProjectNoteResponse(
            note: RelayProjectNoteUpdate(
                identity: RelayProjectNoteIdentity(
                    noteID: "RR-N1", artifactID: item.card.artifactID, projectID: item.card.projectID,
                    createdAt: item.card.createdAt, captureStartedAt: item.card.createdAt
                ),
                capturedAt: item.card.updatedAt, recordingState: .completed, checkpointReason: .complete,
                segments: [
                    RelayProjectNoteSegment(segmentID: "internal-1", capturedAt: item.card.createdAt, text: "First paragraph."),
                    RelayProjectNoteSegment(segmentID: "internal-2", capturedAt: item.card.createdAt, text: "Second paragraph.")
                ],
                captureEndedAt: item.card.updatedAt
            ),
            markdownBase64: Data(markdown.utf8).base64EncodedString(),
            materialized: true, artifactCommit: "commit", reference: item.card.reference,
            idempotent: false, sync: item.sync
        )
        model.beginNoteDetail(item)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("Previous clipboard", forType: .string)
        XCTAssertFalse(try XCTUnwrap(model.selectedNoteDetail).copyNote(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "Previous clipboard")
        model.finishNoteDetail(response, for: item)
        XCTAssertEqual(model.selectedNoteDetail?.transcript, "First paragraph.\n\nSecond paragraph.")
        XCTAssertNil(model.selectedNoteDetail?.errorMessage)
        XCTAssertTrue(try XCTUnwrap(model.selectedNoteDetail).copyNote(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), markdown)

        // Copy transcript copies only the transcript text.
        pasteboard.setString("Previous clipboard", forType: .string)
        var loaded = try XCTUnwrap(model.selectedNoteDetail)
        XCTAssertTrue(loaded.canCopyTranscript)
        XCTAssertTrue(loaded.copyTranscript(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "First paragraph.\n\nSecond paragraph.")

        pasteboard.setString("Previous clipboard", forType: .string)
        loaded.isLoading = true
        XCTAssertFalse(loaded.canCopyTranscript)
        XCTAssertFalse(loaded.copyTranscript(to: pasteboard))
        loaded.isLoading = false
        for missing in [nil, ""] as [String?] {
            loaded.transcript = missing
            XCTAssertFalse(loaded.canCopyTranscript)
            XCTAssertFalse(loaded.copyTranscript(to: pasteboard))
        }
        XCTAssertEqual(pasteboard.string(forType: .string), "Previous clipboard")
        pasteboard.setString(markdown, forType: .string)

        model.setNoteFetcher { _ in ProgramBoardNoteLoadResult(notes: [item], errorMessage: nil) }
        await model.refreshNotes()
        XCTAssertEqual(model.selectedNoteDetail?.markdown, markdown, "Refreshing cards must retain the loaded note document")

        model.failNoteDetail("Unavailable", for: item)
        XCTAssertFalse(try XCTUnwrap(model.selectedNoteDetail).copyNote(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), markdown)
    }

    func testArchivedNoteUsesHistoryStatusAndRetryableReadFailure() {
        let item = noteItem(
            id: "RR-N1",
            number: 1,
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            materialized: false,
            archivedAt: "2026-09-20T09:00:00Z"
        )
        let model = ProgramBoardViewModel()

        XCTAssertTrue(item.isArchived)
        XCTAssertEqual(item.recordingLabel, "Archived")
        XCTAssertEqual(item.localSaveLabel, "Archived in history")
        XCTAssertEqual(
            item.openFailureMessage,
            "This archived note could not be opened from history. Check project access and try again."
        )

        model.beginNoteDetail(item)
        model.failNoteDetail(item.openFailureMessage, for: item)
        XCTAssertEqual(model.selectedNoteDetail?.errorMessage, item.openFailureMessage)
        XCTAssertEqual(model.selectedNoteDetail?.isLoading, false)

        model.beginNoteDetail(item)
        XCTAssertNil(model.selectedNoteDetail?.errorMessage)
        XCTAssertEqual(model.selectedNoteDetail?.isLoading, true)
    }

    func testInterruptedRecoveryBindsOnlyToTheOriginalNoteAndProject() {
        let item = noteItem(
            id: "RR-N3",
            number: 3,
            projectName: "Relay Runner",
            path: "/repo/relay-runner"
        )
        let original = MeetingNoteRecoveryOffer(
            sessionID: "original-session",
            noteID: "RR-N3",
            project: MeetingNoteProjectBinding(
                repositoryPath: "/repo/relay-runner",
                expectedProjectID: item.card.projectID,
                provider: "codex"
            ),
            phase: .error,
            updatedAt: "2026-09-21T00:00:00Z",
            pendingAudioChunkCount: 1
        )
        let wrongProject = MeetingNoteRecoveryOffer(
            sessionID: "wrong-project",
            noteID: "RR-N3",
            project: MeetingNoteProjectBinding(
                repositoryPath: "/repo/other",
                expectedProjectID: "another-project",
                provider: "claude"
            ),
            phase: .error,
            updatedAt: "2026-09-21T00:00:01Z",
            pendingAudioChunkCount: 1
        )
        let wrongNote = MeetingNoteRecoveryOffer(
            sessionID: "wrong-note",
            noteID: "RR-N4",
            project: original.project,
            phase: .error,
            updatedAt: "2026-09-21T00:00:02Z",
            pendingAudioChunkCount: 1
        )
        let model = ProgramBoardViewModel()

        model.beginNoteDetail(item)
        model.bindRecoveryOffers([wrongProject, wrongNote, original], to: item)

        XCTAssertEqual(model.selectedNoteRecoveryOffer, original)
        XCTAssertTrue(model.beginNoteRecovery())
        XCTAssertFalse(model.beginNoteRecovery(), "repeated recovery actions must remain serialized")
        model.finishNoteRecovery(snapshot: MeetingNoteCoordinatorSnapshot(
            phase: .paused,
            noteID: "RR-N3",
            project: original.project,
            liveHypothesisCount: 0,
            durableSegmentCount: 1,
            syncState: "local_only",
            errorMessage: nil
        ))
        XCTAssertEqual(model.noteCaptureSnapshot.phase, .paused)
        XCTAssertEqual(model.selectedNoteRecoveryOffer, original)

        let global = noteItem(id: "RR-N999", number: 999, projectName: "", path: GlobalNoteStore.repositoryPath)
        var globalCard = global.card
        globalCard.legacyRecovery = RelayNoteLegacyRecovery(
            repositoryPath: original.project.repositoryPath,
            projectID: item.card.projectID,
            noteID: "RR-N3"
        )
        let imported = ProgramBoardNoteItem(card: globalCard, projectName: "", projectPath: global.projectPath, sync: global.sync)
        XCTAssertEqual(ProgramBoardViewModel.recoveryOffer(for: imported, in: [wrongProject, wrongNote, original]), original)
    }

    func testProgramBoardTicketDetailResolvesChildTicketFileFromAllProjects() throws {
        let root = try temporaryDirectory()
        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        try writeTicket(
            repo: clientRepo,
            id: "CD-1",
            title: "Client backlog",
            status: "backlog",
            dependsOn: ["CD-0"],
            body: """
            ## Description

            Prepare the client dashboard ticket for implementation.

            ## Acceptance criteria

            - [ ] User can inspect the dashboard ticket.
            """
        )
        let item = try ticketItem(
            projectName: "Client Dashboard",
            path: clientRepo.path,
            ticketID: "CD-1",
            title: "Client backlog",
            status: "backlog",
            dependsOn: ["CD-0"],
            runID: 41,
            runState: "active",
            branch: "relay/cd-1",
            provider: "Codex/gpt-5"
        )
        let model = ProgramBoardViewModel()
        model.snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                items: [try projectItem(name: "Client Dashboard", path: clientRepo.path, backlog: 1)]
            ),
            backlogWork: response(query: "backlog_lane", items: [item]),
            readyWork: emptyResponse(query: "ready_lane"),
            inProgressWork: emptyResponse(query: "in_progress_lane"),
            doneWork: emptyResponse(query: "done_lane"),
            awaitingMerge: emptyResponse(query: "awaiting_merge")
        )

        model.selectTicket(item)
        let detail = try XCTUnwrap(model.selectedTicketDetail)

        XCTAssertEqual(detail.identity?.projectPath, clientRepo.path)
        XCTAssertEqual(detail.identity?.ticketID, "CD-1")
        XCTAssertEqual(
            detail.ticketPath,
            clientRepo
                .appendingPathComponent(".orchestrator", isDirectory: true)
                .appendingPathComponent("CD-1.md")
                .path
        )
        XCTAssertEqual(detail.description, "Prepare the client dashboard ticket for implementation.")
        XCTAssertTrue(detail.acceptanceCriteria?.contains("User can inspect the dashboard ticket.") == true)
        XCTAssertEqual(detail.ticket?.dependsOn, ["CD-0"])
        XCTAssertEqual(detail.item.branch, "relay/cd-1")
        XCTAssertEqual(detail.item.provider, "Codex/gpt-5")
        XCTAssertEqual(detail.item.runID, "41")
    }

    func testProgramBoardFilteredSelectionResolvesOwningChildRepoForClaudeTicket() throws {
        let root = try temporaryDirectory()
        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        try writeTicket(
            repo: clientRepo,
            id: "CD-1",
            title: "Client backlog",
            status: "backlog",
            body: "## Description\n\nClient work."
        )
        try writeTicket(
            repo: toolsRepo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            body: """
            ## Description

            Tools work.

            ## Acceptance criteria

            - [ ] Tooling work is inspectable.
            """
        )
        let clientItem = try ticketItem(
            projectName: "Client Dashboard",
            path: clientRepo.path,
            ticketID: "CD-1",
            title: "Client backlog",
            status: "backlog",
            provider: "Codex/gpt-5"
        )
        let toolsItem = try ticketItem(
            projectName: "Tools",
            path: toolsRepo.path,
            ticketID: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            blockedBy: ["TL-0"],
            runID: 52,
            runState: "awaiting_merge",
            branch: "relay/tl-1",
            provider: "Claude/sonnet"
        )
        let model = ProgramBoardViewModel()
        model.snapshot = ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 2,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientRepo.path, backlog: 1),
                    try projectItem(name: "Tools", path: toolsRepo.path, backlog: 1),
                ]
            ),
            backlogWork: response(query: "backlog_lane", projects: 2, items: [clientItem, toolsItem]),
            readyWork: emptyResponse(query: "ready_lane", projects: 2),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 2),
            doneWork: emptyResponse(query: "done_lane", projects: 2),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 2)
        )

        model.selectProject(path: toolsRepo.path)
        let filteredItem = try XCTUnwrap(model.ticketItems(in: .backlog).first)
        model.selectTicket(filteredItem)
        let detail = try XCTUnwrap(model.selectedTicketDetail)

        XCTAssertEqual(filteredItem.ticketID, "TL-1")
        XCTAssertEqual(detail.identity?.projectPath, toolsRepo.path)
        XCTAssertEqual(
            detail.ticketPath,
            toolsRepo
                .appendingPathComponent(".orchestrator", isDirectory: true)
                .appendingPathComponent("TL-1.md")
                .path
        )
        XCTAssertTrue(detail.acceptanceCriteria?.contains("Tooling work is inspectable.") == true)
        XCTAssertEqual(detail.item.blockedBy, ["TL-0"])
        XCTAssertTrue(detail.item.isAwaitingMerge)
        XCTAssertEqual(detail.item.branch, "relay/tl-1")
        XCTAssertEqual(detail.item.provider, "Claude/sonnet")
        XCTAssertEqual(detail.item.runID, "52")
    }

    func testProgramBoardTicketDetailReportsMissingChildTicketFile() throws {
        let root = try temporaryDirectory()
        let missingRepo = root.appendingPathComponent("missing-project", isDirectory: true)
        let item = try ticketItem(
            projectName: "Missing",
            path: missingRepo.path,
            ticketID: "MP-1",
            title: "Missing file",
            status: "backlog"
        )

        let detail = ProgramTicketDetail.load(item: item)

        XCTAssertEqual(detail.identity?.ticketID, "MP-1")
        XCTAssertEqual(
            detail.ticketPath,
            missingRepo
                .appendingPathComponent(".orchestrator", isDirectory: true)
                .appendingPathComponent("MP-1.md")
                .path
        )
        XCTAssertNil(detail.ticket)
        XCTAssertTrue(detail.unavailableMessage?.contains("Ticket file was not found") == true)
    }

    func testTicketParserIgnoresAbsoluteAndRemoteImageAttachmentPaths() {
        let body = """
        ## Description

        Review the attachment handling.

        ## Attachments

        - ![safe.png](attachments/TL-1/safe.png)
        - ![absolute.png](/tmp/absolute.png)
        - ![remote.png](https://example.com/remote.png)
        """

        XCTAssertEqual(
            TicketParser.extractImageAttachmentPaths(body),
            ["attachments/TL-1/safe.png"]
        )
    }

    func testProgramBoardTicketDetailLoadsImageAttachmentsInTicketOrder() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        let attachmentDirectory = repo
            .appendingPathComponent(".orchestrator/attachments/TL-1", isDirectory: true)
        let portrait = attachmentDirectory.appendingPathComponent("portrait.png")
        let landscape = attachmentDirectory.appendingPathComponent("landscape.jpg")
        let screenshot = attachmentDirectory.appendingPathComponent("workspace-screenshot.png")
        try writeTestImage(at: portrait, fileType: .png, size: NSSize(width: 80, height: 140))
        try writeTestImage(at: landscape, fileType: .jpeg, size: NSSize(width: 180, height: 90))
        try writeTestImage(at: screenshot, fileType: .png, size: NSSize(width: 2400, height: 1600))
        try writeTicket(
            repo: repo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            body: """
            ## Description

            Show image previews.

            ## Acceptance criteria

            - [ ] Images are visible.

            ## Attachments

            - ![portrait.png](attachments/TL-1/portrait.png)
            - ![landscape.jpg](attachments/TL-1/landscape.jpg)
            - ![workspace-screenshot.png](attachments/TL-1/workspace-screenshot.png)
            """
        )
        let item = try ticketItem(
            projectName: "Tools",
            path: repo.path,
            ticketID: "TL-1",
            title: "Tools backlog",
            status: "backlog"
        )

        let detail = ProgramTicketDetail.load(item: item)

        XCTAssertEqual(
            detail.imageAttachments.map(\.filename),
            ["portrait.png", "landscape.jpg", "workspace-screenshot.png"]
        )
        XCTAssertEqual(
            detail.imageAttachments.compactMap { attachment in
                if case .preview(let url) = attachment.state {
                    return url.path
                }
                return nil
            },
            [portrait.path, landscape.path, screenshot.path]
        )
    }

    func testProgramBoardTicketDetailImageAttachmentsStayScopedToOwningProject() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        for repo in [clientRepo, toolsRepo] {
            try writeTicket(
                repo: repo,
                id: "TL-1",
                title: "Shared ticket",
                status: "backlog",
                body: """
                ## Description

                Verify project scoping.

                ## Attachments

                - ![shared.png](attachments/TL-1/shared.png)
                """
            )
            try writeTestImage(
                at: repo.appendingPathComponent(".orchestrator/attachments/TL-1/shared.png"),
                fileType: .png
            )
        }

        let clientDetail = ProgramTicketDetail.load(item: try ticketItem(
            projectName: "Client Dashboard",
            path: clientRepo.path,
            ticketID: "TL-1",
            title: "Shared ticket",
            status: "backlog"
        ))
        let toolsDetail = ProgramTicketDetail.load(item: try ticketItem(
            projectName: "Tools",
            path: toolsRepo.path,
            ticketID: "TL-1",
            title: "Shared ticket",
            status: "backlog"
        ))

        let clientPath = try XCTUnwrap(previewPath(clientDetail.imageAttachments.first))
        let toolsPath = try XCTUnwrap(previewPath(toolsDetail.imageAttachments.first))
        XCTAssertTrue(clientPath.hasPrefix(clientRepo.path + "/.orchestrator/attachments/TL-1/"))
        XCTAssertTrue(toolsPath.hasPrefix(toolsRepo.path + "/.orchestrator/attachments/TL-1/"))
        XCTAssertNotEqual(clientPath, toolsPath)
    }

    func testProgramBoardTicketDetailRejectsEscapingMissingAndCorruptImageAttachments() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        let attachmentDirectory = repo
            .appendingPathComponent(".orchestrator/attachments/TL-1", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)

        let valid = attachmentDirectory.appendingPathComponent("valid.png")
        try writeTestImage(at: valid, fileType: .png)
        let corrupt = attachmentDirectory.appendingPathComponent("corrupt.png")
        try Data([0x00, 0x01, 0x02]).write(to: corrupt)
        let outside = repo.appendingPathComponent(".orchestrator/outside.png")
        try writeTestImage(at: outside, fileType: .png)
        let link = attachmentDirectory.appendingPathComponent("escape-link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        try writeTicket(
            repo: repo,
            id: "TL-1",
            title: "Attachment safety",
            status: "backlog",
            body: """
            ## Description

            Validate attachment safety.

            ## Attachments

            - ![valid.png](attachments/TL-1/valid.png)
            - ![escape.png](attachments/TL-1/../escape.png)
            - ![missing.png](attachments/TL-1/missing.png)
            - ![corrupt.png](attachments/TL-1/corrupt.png)
            - ![escape-link.png](attachments/TL-1/escape-link.png)
            """
        )
        let item = try ticketItem(
            projectName: "Tools",
            path: repo.path,
            ticketID: "TL-1",
            title: "Attachment safety",
            status: "backlog"
        )

        let detail = ProgramTicketDetail.load(item: item)

        XCTAssertEqual(detail.imageAttachments.map(\.filename), [
            "valid.png",
            "escape.png",
            "missing.png",
            "corrupt.png",
            "escape-link.png",
        ])
        XCTAssertEqual(previewPath(detail.imageAttachments[0]), valid.path)
        XCTAssertEqual(failureReason(detail.imageAttachments[1]), "Image preview unavailable.")
        XCTAssertEqual(failureReason(detail.imageAttachments[2]), "Image file is missing.")
        XCTAssertEqual(failureReason(detail.imageAttachments[3]), "Image file could not be opened.")
        XCTAssertEqual(failureReason(detail.imageAttachments[4]), "Image preview unavailable.")
    }

    func testProgramBoardEditRequestRoutesAllAndFilteredItemsToOwningChildRepo() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        try writeTicket(
            repo: clientRepo,
            id: "CD-1",
            title: "Client backlog",
            status: "backlog",
            body: "## Description\n\nClient work."
        )
        try writeTicket(
            repo: toolsRepo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            body: """
            ## Description

            Tools work.

            ## Acceptance criteria

            - [ ] Tooling work is editable.
            """
        )
        let snapshot = try programBoardSnapshot(clientPath: clientRepo.path, toolsPath: toolsRepo.path)
        let model = ProgramBoardViewModel()
        model.snapshot = snapshot

        let allProjectsItem = try XCTUnwrap(snapshot.ticketItems(
            in: .backlog,
            selectedProjectPath: nil
        ).first { $0.ticketID == "TL-1" })
        model.beginEdit(item: allProjectsItem)
        let allProjectsRequest = try XCTUnwrap(model.editRequest(
            title: "  Updated tools  ",
            status: .ready,
            priority: .high,
            description: "Updated tools work.",
            acceptanceCriteria: "- [ ] Updated tools criteria."
        ))
        XCTAssertEqual(allProjectsRequest.repoPath, toolsRepo.path)
        XCTAssertEqual(allProjectsRequest.ticketID, "TL-1")
        XCTAssertEqual(allProjectsRequest.title, "Updated tools")
        XCTAssertEqual(allProjectsRequest.status, .ready)
        XCTAssertEqual(allProjectsRequest.priority, .high)

        model.cancelEdit()
        model.selectProject(path: clientRepo.path)
        let filteredItem = try XCTUnwrap(model.ticketItems(in: .backlog).first)
        model.beginEdit(item: filteredItem)
        let filteredRequest = try XCTUnwrap(model.editRequest(
            title: "",
            status: .done,
            priority: .low,
            description: "Client done.",
            acceptanceCriteria: ""
        ))
        XCTAssertEqual(filteredRequest.repoPath, clientRepo.path)
        XCTAssertEqual(filteredRequest.ticketID, "CD-1")
        XCTAssertEqual(filteredRequest.title, "Untitled")

        let missingIdentity = try ticketItem(
            projectName: "Missing",
            path: "",
            ticketID: "MS-1",
            title: "Missing owner",
            status: "backlog"
        )
        model.beginEdit(item: missingIdentity)
        XCTAssertNil(model.editing)
        XCTAssertNil(model.editRequest(
            title: "No owner",
            status: .backlog,
            priority: .medium,
            description: "",
            acceptanceCriteria: ""
        ))
    }

    func testDoneProgramTicketsAreReadOnly() throws {
        let repo = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeTicket(
            repo: repo,
            id: "RR-1",
            title: "Editable backlog",
            status: Ticket.Status.backlog.rawValue,
            body: "## Description\n\nEditable work."
        )
        try writeTicket(
            repo: repo,
            id: "RR-2",
            title: "Read-only done",
            status: Ticket.Status.done.rawValue,
            body: "## Description\n\nCompleted work."
        )
        let backlog = try ticketItem(
            projectName: "Relay Runner",
            path: repo.path,
            ticketID: "RR-1",
            title: "Editable backlog",
            status: Ticket.Status.backlog.rawValue
        )
        let done = try ticketItem(
            projectName: "Relay Runner",
            path: repo.path,
            ticketID: "RR-2",
            title: "Read-only done",
            status: Ticket.Status.done.rawValue
        )

        XCTAssertFalse(backlog.isProgramBoardDone)
        XCTAssertTrue(backlog.isProgramBoardEditable)
        XCTAssertTrue(done.isProgramBoardDone)
        XCTAssertFalse(done.isProgramBoardEditable)

        let model = ProgramBoardViewModel()
        model.beginEdit(item: backlog)
        XCTAssertNotNil(model.editing)

        model.beginEdit(item: done)
        XCTAssertNil(model.editing)
        XCTAssertEqual(model.selectedTicketDetail?.item.id, done.id)
    }

    func testProgramBoardTicketEditorSavesOnlyOwningChildTicketAndEditableFields() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        try writeTicket(
            repo: clientRepo,
            id: "CD-1",
            title: "Client backlog",
            status: "backlog",
            body: "## Description\n\nClient work."
        )
        try writeTicket(
            repo: toolsRepo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            dependsOn: ["TL-0"],
            body: """
            ## Description

            Tools work.

            ## Acceptance criteria

            - [ ] Tooling work is editable.

            ## Notes

            Preserve this section.
            """
        )

        let request = ProgramBoardEditRequest(
            repoPath: toolsRepo.path,
            ticketID: "TL-1",
            title: "Updated tools",
            status: .ready,
            priority: .urgent,
            description: "Updated tools work.\n\nSecond paragraph.",
            acceptanceCriteria: "- [x] Tooling work is editable.\n- [ ] Program Board refreshes."
        )
        let result = try ProgramBoardTicketEditor.save(request)

        XCTAssertEqual(result.ticket.id, "TL-1")
        XCTAssertEqual(result.ticket.status, .ready)
        XCTAssertEqual(result.ticket.priority, .urgent)
        XCTAssertFalse(result.shouldDispatch)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".orchestrator").path
        ))
        XCTAssertTrue(
            try String(contentsOf: clientRepo.appendingPathComponent(".orchestrator/CD-1.md"), encoding: .utf8)
                .contains("title: Client backlog")
        )

        let savedContents = try String(
            contentsOf: toolsRepo.appendingPathComponent(".orchestrator/TL-1.md"),
            encoding: .utf8
        )
        let saved = try TicketParser.parse(contents: savedContents)
        XCTAssertEqual(saved.title, "Updated tools")
        XCTAssertEqual(saved.status, .ready)
        XCTAssertEqual(saved.priority, .urgent)
        XCTAssertEqual(saved.dependsOn, ["TL-0"])
        XCTAssertEqual(TicketParser.extractFullDescription(saved.body), "Updated tools work.\n\nSecond paragraph.")
        XCTAssertEqual(
            TicketParser.extractAcceptanceCriteria(saved.body),
            "- [x] Tooling work is editable.\n- [ ] Program Board refreshes."
        )
        XCTAssertTrue(saved.body.contains("## Notes\n\nPreserve this section."))
    }

    func testProgramBoardTicketEditorAppendsImageWithoutReplacingExistingAttachment() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        try writeTicket(
            repo: repo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            body: """
            ## Description

            Tools work.

            ## Attachments

            - ![existing.png](attachments/TL-1/existing.png)
            """
        )
        let sourceImage = root.appendingPathComponent("Updated design.jpg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: sourceImage)
        let request = ProgramBoardEditRequest(
            repoPath: repo.path,
            ticketID: "TL-1",
            title: "Tools backlog",
            status: .backlog,
            priority: .medium,
            description: "Tools work.",
            acceptanceCriteria: "",
            imageURLs: [sourceImage]
        )

        let result = try ProgramBoardTicketEditor.save(request)

        XCTAssertEqual(
            TicketParser.extractImageAttachmentPaths(result.ticket.body),
            [
                "attachments/TL-1/existing.png",
                "attachments/TL-1/Updated-design.jpg",
            ]
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: repo.appendingPathComponent(
                    ".orchestrator/attachments/TL-1/Updated-design.jpg"
                ).path
            )
        )
    }

    func testProgramBoardTicketEditorRejectsMissingTicketWithoutCreatingPlaceholder() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        try writeConfig(repo: repo, prefix: "TL", nextID: 2)
        let missingPath = repo.appendingPathComponent(".orchestrator/TL-1.md").path
        let request = ProgramBoardEditRequest(
            repoPath: repo.path,
            ticketID: "TL-1",
            title: "Should not save",
            status: .backlog,
            priority: .medium,
            description: "No file exists.",
            acceptanceCriteria: "- [ ] Do not create."
        )

        XCTAssertThrowsError(try ProgramBoardTicketEditor.save(request)) { error in
            XCTAssertEqual(error as? ProgramBoardEditError, .missingTicketFile(missingPath))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPath))
    }

    func testProgramBoardTicketEditorRejectsConcurrentChangesAndPreservesDraftState() throws {
        let repo = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeTicket(
            repo: repo,
            id: "TL-1",
            title: "Original title",
            status: "backlog",
            body: "## Description\n\nOriginal description."
        )
        let item = try ticketItem(
            projectName: "Tools",
            path: repo.path,
            ticketID: "TL-1",
            title: "Original title",
            status: "backlog"
        )
        let model = ProgramBoardViewModel()
        model.beginEdit(item: item)
        let originalDraft = try XCTUnwrap(model.editing)
        let request = try XCTUnwrap(model.editRequest(
            title: "Draft title",
            status: .backlog,
            priority: .medium,
            description: "Draft description.",
            acceptanceCriteria: "- [ ] Keep this draft."
        ))

        let ticketURL = repo.appendingPathComponent(".orchestrator/TL-1.md")
        var externalContents = try String(contentsOf: ticketURL, encoding: .utf8)
        externalContents = externalContents.replacingOccurrences(
            of: "title: Original title",
            with: "title: External title"
        )
        try externalContents.write(to: ticketURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(10)],
            ofItemAtPath: ticketURL.path
        )

        XCTAssertThrowsError(try ProgramBoardTicketEditor.save(request)) { error in
            XCTAssertEqual(error as? ProgramBoardEditError, .concurrentlyModified(ticketURL.path))
        }
        model.reportEditFailure("The ticket changed outside this editor.")
        XCTAssertEqual(model.editing, originalDraft)
        XCTAssertEqual(model.editingErrorMessage, "The ticket changed outside this editor.")
        XCTAssertTrue(try String(contentsOf: ticketURL, encoding: .utf8).contains("title: External title"))

        model.cancelEdit()
        XCTAssertNil(model.editing)
        XCTAssertNil(model.editingErrorMessage)
    }

    func testProgramBoardTicketEditorPreservesUnknownFrontmatterAndDispatchesReadyOnce() throws {
        let repo = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeTicket(
            repo: repo,
            id: "TL-1",
            title: "Original title",
            status: "backlog",
            body: "## Description\n\nOriginal description."
        )
        let ticketURL = repo.appendingPathComponent(".orchestrator/TL-1.md")
        var contents = try String(contentsOf: ticketURL, encoding: .utf8)
        contents = contents.replacingOccurrences(
            of: "canceled: false\n",
            with: "canceled: false\ncustom_owner: platform-team\n# preserve this note\n"
        )
        try contents.write(to: ticketURL, atomically: true, encoding: .utf8)

        let result = try ProgramBoardTicketEditor.save(ProgramBoardEditRequest(
            repoPath: repo.path,
            ticketID: "TL-1",
            title: "Ready title",
            status: .ready,
            priority: .high,
            description: "Updated description.",
            acceptanceCriteria: "- [ ] Dispatch once."
        ))

        XCTAssertTrue(result.shouldDispatch)
        let savedContents = try String(contentsOf: ticketURL, encoding: .utf8)
        XCTAssertTrue(savedContents.contains("custom_owner: platform-team\n"))
        XCTAssertTrue(savedContents.contains("# preserve this note\n"))
        XCTAssertEqual(
            try TicketParser.parse(contents: savedContents).preservedFrontmatter,
            ["custom_owner: platform-team", "# preserve this note"]
        )
    }

    func testProgramBoardTicketDeleterDeletesOnlyOwningChildTicket() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let clientRepo = root.appendingPathComponent("client-dashboard", isDirectory: true)
        let toolsRepo = root.appendingPathComponent("tools", isDirectory: true)
        try writeTicket(
            repo: clientRepo,
            id: "CD-1",
            title: "Client backlog",
            status: "backlog",
            body: "## Description\n\nClient work."
        )
        try writeTicket(
            repo: toolsRepo,
            id: "TL-1",
            title: "Tools backlog",
            status: "backlog",
            body: "## Description\n\nTools work."
        )

        let result = try ProgramBoardTicketDeleter.delete(ProgramBoardDeleteRequest(
            repoPath: toolsRepo.path,
            ticketID: "TL-1"
        ))

        XCTAssertEqual(result.ticketID, "TL-1")
        XCTAssertEqual(result.repoPath, toolsRepo.path)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: clientRepo.appendingPathComponent(".orchestrator/CD-1.md").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: toolsRepo.appendingPathComponent(".orchestrator/TL-1.md").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".orchestrator").path
        ))
    }

    func testProgramBoardTicketDeleterTreatsMissingTicketAsNoOpWithoutCreatingPlaceholder() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("tools", isDirectory: true)
        try writeConfig(repo: repo, prefix: "TL", nextID: 2)
        let missingPath = repo.appendingPathComponent(".orchestrator/TL-1.md").path

        let result = try ProgramBoardTicketDeleter.delete(ProgramBoardDeleteRequest(
            repoPath: repo.path,
            ticketID: "TL-1"
        ))

        XCTAssertEqual(result.ticketID, "TL-1")
        XCTAssertEqual(result.repoPath, repo.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingPath))
    }

    func testProgramBoardEmptySnapshotHasNoTicketLanes() {
        let snapshot = ProgramDashboardSnapshot(
            summary: emptyResponse(query: "summary", projects: 0),
            backlogWork: emptyResponse(query: "backlog_lane", projects: 0),
            readyWork: emptyResponse(query: "ready_lane", projects: 0),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 0),
            doneWork: emptyResponse(query: "done_lane", projects: 0),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 0)
        )

        XCTAssertFalse(snapshot.hasRegisteredProjects)
        XCTAssertFalse(snapshot.hasActiveWork)
        XCTAssertEqual(snapshot.ticketItems(in: .backlog, selectedProjectPath: nil), [])
    }

    func testProgramBoardDropRequestRejectsInvalidTargetsAndOwnedWorkerStates() throws {
        let model = ProgramBoardViewModel()
        let backlog = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-1",
            title: "Backlog",
            status: "backlog"
        )
        XCTAssertNil(model.dropRequest(for: backlog, sourceLane: .backlog, targetLane: .backlog))
        XCTAssertNil(model.dropRequest(for: backlog, sourceLane: .backlog, targetLane: .inProgress))
        XCTAssertNil(model.dropRequest(for: backlog, sourceLane: .ready, targetLane: .inProgress))
        XCTAssertNil(model.dropRequest(for: backlog, sourceLane: .done, targetLane: .inProgress))

        let missingProject = try ticketItem(
            projectName: "Unknown",
            path: "unknown",
            ticketID: "RR-2",
            title: "Missing project",
            status: "backlog"
        )
        XCTAssertNil(model.dropRequest(for: missingProject, sourceLane: .backlog, targetLane: .ready))

        let active = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-3",
            title: "Active",
            status: "in progress",
            runID: 51,
            runState: "active",
            provider: "Codex/gpt-5"
        )
        XCTAssertNil(model.dropRequest(for: active, sourceLane: .inProgress, targetLane: .done))

        let blocked = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-5",
            title: "Blocked",
            status: "backlog",
            blockedBy: ["RR-4"]
        )
        let blockedRequest = try XCTUnwrap(model.dropRequest(
            for: blocked,
            sourceLane: .backlog,
            targetLane: .ready
        ))
        XCTAssertEqual(blockedRequest.ticketID, "RR-5")
        XCTAssertEqual(blockedRequest.targetStatus, .ready)

        let awaiting = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-4",
            title: "Awaiting review",
            status: "done",
            runID: 52,
            runState: "awaiting_merge",
            provider: "Claude/sonnet"
        )
        XCTAssertNil(model.dropRequest(for: awaiting, sourceLane: .done, targetLane: .backlog))
    }

    func testProgramBoardDragPreviewPreservesGrabOffsetAndSeparatesTarget() throws {
        let model = ProgramBoardViewModel()
        let item = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-1",
            title: "Drag me",
            status: "backlog"
        )
        let validTarget = ProgramBoardDropTarget(lane: .ready, isValid: true)

        model.beginDrag(
            item: item,
            sourceLane: .backlog,
            location: CGPoint(x: 120, y: 80),
            cardCenterOffset: CGSize(width: 35, height: -18),
            target: validTarget
        )

        XCTAssertEqual(model.dragItemID, item.id)
        XCTAssertEqual(model.dragTarget, validTarget)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 155, y: 62))

        model.updateDrag(
            location: CGPoint(x: 150, y: 110),
            target: ProgramBoardDropTarget(lane: .done, isValid: true)
        )

        XCTAssertEqual(model.dragTarget?.lane, .done)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 185, y: 92))

        model.updateDrag(location: CGPoint(x: 160, y: 120), target: model.dragTarget)

        XCTAssertEqual(model.dragTarget?.lane, .done)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 195, y: 102))

        model.endDrag()

        XCTAssertNil(model.dragItemID)
        XCTAssertNil(model.dragTarget)
        XCTAssertNil(model.dragPreview)
    }

    func testProgramBoardDragOffsetUsesReportedCardFrame() {
        let offset = ProgramBoardDragState.cardCenterOffset(
            cardFrame: CGRect(x: 100, y: 50, width: 246, height: 90),
            startLocation: CGPoint(x: 126, y: 70)
        )

        XCTAssertEqual(offset, CGSize(width: 97, height: 25))
        XCTAssertEqual(
            ProgramBoardDragState.cardCenterOffset(cardFrame: nil, startLocation: CGPoint(x: 126, y: 70)),
            .zero
        )
    }

    func testProgramBoardDropTargetUsesColumnFrameCoordinates() throws {
        let model = ProgramBoardViewModel()
        let item = try ticketItem(
            projectName: "Relay Runner",
            path: "/repo/relay-runner",
            ticketID: "RR-1",
            title: "Drag me",
            status: "backlog"
        )
        model.columnFrames = [
            .backlog: CGRect(x: 100, y: 50, width: 270, height: 633),
            .ready: CGRect(x: 390, y: 50, width: 270, height: 633),
            .inProgress: CGRect(x: 680, y: 50, width: 270, height: 633),
            .done: CGRect(x: 970, y: 50, width: 270, height: 633),
        ]

        XCTAssertEqual(
            model.dropTarget(at: CGPoint(x: 430, y: 180), for: item, sourceLane: .backlog),
            ProgramBoardDropTarget(lane: .ready, isValid: true)
        )
        XCTAssertEqual(
            model.dropTarget(at: CGPoint(x: 180, y: 180), for: item, sourceLane: .backlog),
            ProgramBoardDropTarget(lane: .backlog, isValid: false)
        )
        XCTAssertEqual(
            model.dropTarget(at: CGPoint(x: 720, y: 180), for: item, sourceLane: .backlog),
            ProgramBoardDropTarget(lane: .inProgress, isValid: false)
        )
        XCTAssertNil(model.dropTarget(at: CGPoint(x: 30, y: 180), for: item, sourceLane: .backlog))
    }

    func testProgramBoardResolvedDropQueuesUnsatisfiedReadyDependenciesWithoutDispatch() {
        let dependencyBacklog = ticket(id: "RR-1", status: .backlog)
        let dependencyDone = ticket(id: "RR-1", status: .done)
        let blocked = ticket(id: "RR-2", status: .backlog, dependsOn: ["RR-1"])
        let request = ProgramBoardDropRequest(
            ticketID: "RR-2",
            repoPath: "/repo/relay-runner",
            targetStatus: .ready,
            shouldDispatch: true
        )

        let queued = ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: blocked,
            allTickets: [dependencyBacklog, blocked]
        )
        XCTAssertEqual(queued?.ticketID, "RR-2")
        XCTAssertEqual(queued?.targetStatus, .ready)
        XCTAssertFalse(queued?.shouldDispatch == true)

        let validated = ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: blocked,
            allTickets: [dependencyDone, blocked]
        )
        XCTAssertEqual(validated?.ticketID, "RR-2")
        XCTAssertEqual(validated?.targetStatus, .ready)
        XCTAssertTrue(validated?.shouldDispatch == true)
    }

    func testProgramBoardResolvedDropRejectsNoOpCanceledAndClaimedTickets() {
        let request = ProgramBoardDropRequest(
            ticketID: "RR-1",
            repoPath: "/repo/relay-runner",
            targetStatus: .ready,
            shouldDispatch: true
        )

        XCTAssertNil(ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: ticket(id: "RR-1", status: .ready),
            allTickets: []
        ))
        XCTAssertNil(ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: ticket(id: "RR-1", status: .backlog, canceled: true),
            allTickets: []
        ))
        XCTAssertNil(ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: ticket(id: "RR-1", status: .backlog, runId: 51),
            allTickets: []
        ))
        XCTAssertNil(ProgramBoardDropPolicy.validateResolvedDrop(
            request: ProgramBoardDropRequest(
                ticketID: "RR-1",
                repoPath: "/repo/relay-runner",
                targetStatus: .inProgress,
                shouldDispatch: false
            ),
            ticket: ticket(id: "RR-1", status: .backlog),
            allTickets: []
        ))
    }

    func testProgramBoardTicketMoverWritesOwningRepoAndRoutesReadyDispatch() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("child-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try writeTicket(repo: root, id: "RR-1", title: "Parent copy", status: "backlog", body: "Parent body")
        try writeTicket(repo: child, id: "RR-1", title: "Child work", status: "backlog", body: "Child body")

        let defaults = TicketWriter.WorkerSizingDefaults(
            workerModel: "strong",
            workerEffort: "xhigh",
            workerSizingRationale: "User default from Relay Runner Settings.",
            workerProviderNotes: "User default applies to Codex and Claude; Codex uses model_reasoning_effort and Claude uses --effort."
        )

        let result = try ProgramBoardTicketMover.move(ProgramBoardDropRequest(
            ticketID: "RR-1",
            repoPath: child.path,
            targetStatus: .ready,
            shouldDispatch: true
        ), workerSizingDefaults: defaults)

        let childPath = child.standardizedFileURL.resolvingSymlinksInPath().path
        XCTAssertEqual(result.ticket.status, .ready)
        XCTAssertEqual(
            result.dispatchRequest,
            ProgramBoardDispatchRequest(ticketID: "RR-1", repoPath: childPath, source: "board-drop")
        )
        XCTAssertEqual(try readTicket(repo: child, id: "RR-1").status, .ready)
        XCTAssertEqual(try readTicket(repo: child, id: "RR-1").workerModel, "strong")
        XCTAssertEqual(try readTicket(repo: child, id: "RR-1").workerEffort, "xhigh")
        XCTAssertEqual(try readTicket(repo: root, id: "RR-1").status, .backlog)

        let dispatch = try XCTUnwrap(result.dispatchRequest)
        let request = try XCTUnwrap(OrchestratorClient.dispatchRequest(
            ticketId: dispatch.ticketID,
            repoPath: dispatch.repoPath,
            source: dispatch.source,
            port: 8123
        ))
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8123/v1/runs")
        let body = try jsonBody(request)
        XCTAssertEqual(body["ticket_id"] as? String, "RR-1")
        XCTAssertEqual(body["repo_path"] as? String, childPath)
        XCTAssertEqual(body["source"] as? String, "board-drop")
    }

    func testProgramBoardTicketMoverQueuesUnsatisfiedDependenciesWithoutDispatch() throws {
        let repo = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeTicket(repo: repo, id: "RR-1", title: "Dependency", status: "backlog", body: "Dependency body")
        try writeTicket(
            repo: repo,
            id: "RR-2",
            title: "Dependent",
            status: "backlog",
            dependsOn: ["RR-1"],
            body: "Dependent body"
        )

        let result = try ProgramBoardTicketMover.move(ProgramBoardDropRequest(
            ticketID: "RR-2",
            repoPath: repo.path,
            targetStatus: .ready,
            shouldDispatch: true
        ))

        XCTAssertEqual(result.ticket.status, .ready)
        XCTAssertNil(result.dispatchRequest)
        XCTAssertEqual(try readTicket(repo: repo, id: "RR-2").status, .ready)
    }

    func testProgramBoardTicketMoverRejectsInvalidResolvedDropWithoutChangingFile() throws {
        let repo = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeTicket(
            repo: repo,
            id: "RR-2",
            title: "Blocked work",
            status: "ready",
            body: "Blocked body"
        )
        let ticketURL = repo
            .appendingPathComponent(".orchestrator", isDirectory: true)
            .appendingPathComponent("RR-2.md")
        let before = try String(contentsOf: ticketURL)

        XCTAssertThrowsError(try ProgramBoardTicketMover.move(ProgramBoardDropRequest(
            ticketID: "RR-2",
            repoPath: repo.path,
            targetStatus: .ready,
            shouldDispatch: true
        ))) { error in
            guard case ProgramBoardDropError.rejected(let ticketID) = error else {
                return XCTFail("Expected rejected drop, got \(error)")
            }
            XCTAssertEqual(ticketID, "RR-2")
        }
        XCTAssertEqual(try String(contentsOf: ticketURL), before)
    }

    func testProgramStatusOverlayFormatsActiveAndAwaitingMergeWorkers() throws {
        let active = try decode("""
        {
          "query": "in_progress_lane",
          "provider": null,
          "message": "In progress: 1 ticket.",
          "items": [
            {
              "project": {"name": "Relay Runner", "path": "/repo/relay-runner"},
              "ticket_id": "RR-58",
              "title": "Show program status in response overlay",
              "run_id": 46,
              "run_state": "active",
              "provider": "Codex/gpt-5"
            }
          ],
          "counts": {"projects": 1, "items": 1}
        }
        """)
        let awaitingMerge = try decode("""
        {
          "query": "awaiting_merge",
          "provider": null,
          "message": "Awaiting review: 1 ticket.",
          "items": [
            {
              "project": {"name": "Desktop Tools", "path": "/repo/desktop-tools"},
              "ticket_id": "DT-12",
              "title": "Check Claude parity",
              "run_id": 52,
              "run_state": "awaiting_merge",
              "provider": "Claude/sonnet"
            }
          ],
          "counts": {"projects": 2, "items": 1}
        }
        """)

        let message = ProgramStatusOverlayFormatter.message(
            active: active,
            awaitingMerge: awaitingMerge
        )

        XCTAssertEqual(message.title, "Program Status")
        XCTAssertTrue(message.body.contains("Active:"))
        XCTAssertTrue(message.body.contains("Relay Runner RR-58 - Show program status in response overlay"))
        XCTAssertTrue(message.body.contains("Codex/gpt-5, active, run 46"))
        XCTAssertTrue(message.body.contains("Awaiting review:"))
        XCTAssertTrue(message.body.contains("Desktop Tools DT-12 - Check Claude parity"))
        XCTAssertTrue(message.body.contains("Claude/sonnet, awaiting review, run 52"))
    }

    func testProgramStatusOverlayFormatsEmptyState() {
        let message = ProgramStatusOverlayFormatter.message(
            active: emptyResponse(query: "in_progress_lane"),
            awaitingMerge: emptyResponse(query: "awaiting_merge")
        )

        XCTAssertEqual(message.title, "Program Status")
        XCTAssertEqual(message.body, "No active workers or tickets awaiting review.")
    }

    func testProgramStatusOverlayFormatsUnavailableDaemonState() {
        let message = ProgramStatusOverlayFormatter.errorMessage(
            for: URLError(.cannotConnectToHost)
        )

        XCTAssertEqual(message.title, "Program status unavailable")
        XCTAssertEqual(message.body, "Relay Runner orchestrator is not reachable.")
    }

    func testProgramStatusStateDoesNotUseTTSMessagePreview() {
        let stateMachine = StateMachine()

        stateMachine.showProgramStatus(title: "Program Status", body: "Local status")

        XCTAssertEqual(
            stateMachine.state,
            .programStatus(title: "Program Status", body: "Local status")
        )
        XCTAssertNil(stateMachine.messagePreview)
    }

    func testProgramBoardContentPresentationDistinguishesLoadingAndFirstLoadFailure() {
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: false,
                hasRegisteredProjects: false,
                reloadState: .loading
            ),
            .settingUp
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.settingUpTitle,
            "Setting up your project..."
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: false,
                hasRegisteredProjects: false,
                reloadState: .failed("daemon unavailable")
            ),
            .loadFailure
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: true,
                hasRegisteredProjects: true,
                reloadState: .failed("daemon unavailable")
            ),
            .board
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: true,
                hasRegisteredProjects: false,
                reloadState: .succeeded
            ),
            .noRegisteredProjects
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: true,
                hasRegisteredProjects: true,
                reloadState: .succeeded
            ),
            .board
        )
    }

    /// RR-569: with no usable Git the board asks the daemon for nothing.
    /// RR-566: it names the missing developer tools, with an incident and
    /// Finish setup, instead of setting up for ever.
    @MainActor
    func testWithoutGitTheBoardNamesTheDeveloperToolsAndFetchesNothing() async throws {
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: true,
                hasRegisteredProjects: true,
                reloadState: .succeeded,
                gitReady: false
            ),
            .settingUp
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: false,
                hasRegisteredProjects: false,
                reloadState: .failed("no git"),
                gitReady: false
            ),
            .loadFailure
        )
        var fetches = 0
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ProgramBoardViewModel(
            fetchDashboardRequest: { _ in
                fetches += 1
                return .empty()
            },
            diagnostics: RelayDiagnostics(directory: root)
        )
        model.gitAvailability = { false }
        await model.reload().value
        XCTAssertFalse(model.gitReady)
        XCTAssertEqual(fetches, 0)
        guard case .failed = model.reloadState else {
            return XCTFail("Expected the developer tools failure, got \(model.reloadState)")
        }
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertTrue(message.hasPrefix(WorkspaceSetupBlocker.developerToolsMessage), message)
        XCTAssertTrue(message.contains("Incident inc-"), message)
        XCTAssertTrue(model.setupBlocked)
        let attempt = model.workspaceRetryAttempt

        // A status poll records it once, not on every refresh.
        await model.refreshInBackground().value
        XCTAssertEqual(model.workspaceRetryAttempt, attempt)
        XCTAssertEqual(fetches, 0)

        model.gitAvailability = { true }
        await model.reload().value
        XCTAssertTrue(model.gitReady)
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(model.reloadState, .succeeded)
        XCTAssertFalse(model.setupBlocked)
    }

    /// RR-566: the Workspace's bounded wait ends a first load that never
    /// answers with the failure, its incident and the setup reason; a late
    /// answer to that load is dropped.
    @MainActor
    func testFailLoadEndsAFirstLoadThatNeverAnswers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var blocker: WorkspaceSetupBlocker?
        let model = ProgramBoardViewModel(
            fetchDashboardRequest: { _ in
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return .empty()
            },
            diagnostics: RelayDiagnostics(directory: root)
        )
        model.gitAvailability = { true }
        model.setupBlocker = { blocker }
        model.setProjectScope(["/tmp/rr-566-project"])

        let load = model.reload()
        XCTAssertTrue(model.hasReloadInFlight)
        let incident = try XCTUnwrap(model.workspaceIncidentID)
        model.failLoad(WorkspaceSetupBlocker.serviceNotRespondingMessage)
        await load.value

        XCTAssertFalse(model.hasReloadInFlight)
        XCTAssertEqual(
            model.errorMessage,
            "\(WorkspaceSetupBlocker.serviceNotRespondingMessage) Incident \(incident)."
        )
        XCTAssertEqual(model.workspaceRetryAttempt, 1, "The load's own incident attempt is the one that failed")
        XCTAssertFalse(model.setupBlocked)
        XCTAssertNil(model.snapshot)

        // Unfinished setup is the reason the board names.
        blocker = .unfinishedSetup
        let retry = model.reload()
        model.failLoad(WorkspaceSetupBlocker.serviceNotRespondingMessage)
        await retry.value
        XCTAssertEqual(
            model.errorMessage,
            "\(WorkspaceSetupBlocker.unfinishedSetupMessage) Incident \(incident)."
        )
        XCTAssertTrue(model.setupBlocked)
    }

    func testSetupBlockerNamesGitOnlyWhileSetupIsUnfinished() {
        func snapshot(git: SetupItemState) -> SetupReadinessSnapshot {
            SetupReadinessSnapshot(entries: [
                .init(id: .git, title: "Git", resumeStep: .voiceSetup, state: git),
                .init(id: .orchestrator, title: "Relay background service", resumeStep: .voiceSetup,
                      state: .missing(nil)),
            ])
        }
        XCTAssertNil(WorkspaceSetupBlocker.resolve(snapshot(git: .missing(nil)), setupUnfinished: false))
        XCTAssertEqual(
            WorkspaceSetupBlocker.resolve(snapshot(git: .missing(nil)), setupUnfinished: true),
            .developerTools
        )
        XCTAssertEqual(
            WorkspaceSetupBlocker.resolve(snapshot(git: .failed("x")), setupUnfinished: true),
            .developerTools
        )
        XCTAssertEqual(
            WorkspaceSetupBlocker.resolve(snapshot(git: .ready), setupUnfinished: true),
            .unfinishedSetup
        )
        XCTAssertEqual(
            WorkspaceSetupBlocker.developerToolsMessage,
            "Relay's task board couldn't start because Apple's developer tools aren't installed."
        )
        XCTAssertEqual(WorkspaceSetupBlocker.finishSetupTitle, "Finish setup")
    }

    func testProgramBoardContentPresentationTransitionsFromPassiveLoadingToBoard() {
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: false,
                hasRegisteredProjects: false,
                reloadState: .loading
            ),
            .settingUp
        )
        XCTAssertEqual(
            ProgramBoardContentPresentation.resolve(
                hasSnapshot: true,
                hasRegisteredProjects: true,
                reloadState: .succeeded
            ),
            .board
        )
    }

    private func decode(_ json: String) throws -> ProgramStatusResponse {
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try JSONDecoder().decode(ProgramStatusResponse.self, from: data)
    }

    private func response(
        query: String,
        projects: Int = 1,
        items: [ProgramStatusItem]
    ) -> ProgramStatusResponse {
        ProgramStatusResponse(
            query: query,
            provider: nil,
            message: "Response.",
            items: items,
            counts: ProgramStatusCounts(projects: projects, items: items.count)
        )
    }

    private func emptyResponse(query: String, projects: Int = 1) -> ProgramStatusResponse {
        ProgramStatusResponse(
            query: query,
            provider: nil,
            message: "No work.",
            items: [],
            counts: ProgramStatusCounts(projects: projects, items: 0)
        )
    }

    // MARK: - RR-622: ticket writes off the main thread

    func testAFailedCreateKeepsTheDraftOpenAndSaysWhy() throws {
        let clientPath = "/repo/client-dashboard"
        let toolsPath = "/repo/tools"
        let model = ProgramBoardViewModel(fetchDashboard: { _ in .empty() })
        model.snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: toolsPath)
        let controller = ProgramBoardOverlayController(
            boardRouteResolver: { ProjectResolver.BoardRoute.project(.init(repoPath: URL(fileURLWithPath: clientPath))) },
            model: model
        )
        let release = DispatchSemaphore(value: 0)
        var wroteOnMainThread: Bool?
        controller.ticketWrites.create = { _, _, _ in
            wroteOnMainThread = Thread.isMainThread
            release.wait()
            throw ProgramBoardTestError(message: "The daemon is not running.")
        }

        model.beginCreate(in: .backlog)
        let request = try XCTUnwrap(model.createRequest(
            selectedProjectPath: toolsPath,
            title: "Kept",
            description: "Kept text"
        ))
        controller.commitCreate(request)

        // The call came back while the daemon has still to answer.
        XCTAssertTrue(model.ticketSaveInFlight)
        XCTAssertNotNil(model.creating)
        XCTAssertNil(model.beginTicketSave(), "A second Save does nothing while one is in flight")

        release.signal()
        spinMainRunLoop { !model.ticketSaveInFlight }

        XCTAssertEqual(wroteOnMainThread, false)
        XCTAssertNotNil(model.creating, "The draft stays open, so its text is kept")
        XCTAssertEqual(model.creatingErrorMessage, "The ticket was not saved. The daemon is not running.")
        XCTAssertEqual(model.ticketItems(in: .backlog).count, 2)
        XCTAssertNotNil(model.beginTicketSave(), "Save works again after the failure")
    }

    func testACreateThatFailsAfterItsDraftClosedIsReportedOnTheBoard() throws {
        let toolsPath = "/repo/tools"
        let model = ProgramBoardViewModel(fetchDashboard: { _ in .empty() })
        model.snapshot = try programBoardSnapshot(clientPath: "/repo/client-dashboard", toolsPath: toolsPath)
        let controller = ProgramBoardOverlayController(
            boardRouteResolver: { ProjectResolver.BoardRoute.project(.init(repoPath: URL(fileURLWithPath: toolsPath))) },
            model: model
        )
        let release = DispatchSemaphore(value: 0)
        controller.ticketWrites.create = { _, _, _ in
            release.wait()
            throw ProgramBoardTestError(message: "The daemon is not running.")
        }

        model.beginCreate(in: .backlog)
        let request = try XCTUnwrap(model.createRequest(
            selectedProjectPath: toolsPath,
            title: "Closed",
            description: "Closed before the answer"
        ))
        controller.commitCreate(request)
        model.cancelCreate()
        XCTAssertFalse(model.ticketSaveInFlight)

        release.signal()
        spinMainRunLoop { model.errorMessage != nil }

        XCTAssertNil(model.creating)
        XCTAssertEqual(model.errorMessage, "The new ticket was not saved. The daemon is not running.")
    }

    func testADeletedCardLeavesAtOnceAndReturnsWhenTheDeleteFails() async throws {
        let clientPath = "/repo/client-dashboard"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: "/repo/tools")
        let spy = ProgramDashboardFetchSpy(results: [.success(snapshot)])
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        await model.reload().value

        let pending = model.beginPendingTicketChange(ticketID: "CD-1", projectPath: clientPath, lane: nil)
        XCTAssertNotNil(pending)
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])

        // A poll that lands before the daemon answers does not bring it back.
        await model.reload().value
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])

        model.revertPendingTicketChange(pending)
        XCTAssertEqual(Set(model.ticketItems(in: .backlog).map(\.ticketID)), ["TL-1", "CD-1"])
    }

    func testADroppedCardSitsInItsNewLaneAndGoesBackWhenTheMoveFails() async throws {
        let clientPath = "/repo/client-dashboard"
        let snapshot = try programBoardSnapshot(clientPath: clientPath, toolsPath: "/repo/tools")
        let spy = ProgramDashboardFetchSpy(results: [.success(snapshot)])
        let model = ProgramBoardViewModel(fetchDashboard: spy.fetch)
        await model.reload().value

        let pending = model.beginPendingTicketChange(ticketID: "CD-1", projectPath: clientPath, lane: .ready)
        XCTAssertEqual(model.ticketItems(in: .ready).map(\.ticketID), ["CD-1"])
        XCTAssertEqual(model.ticketItems(in: .backlog).map(\.ticketID), ["TL-1"])

        // The daemon has not saved the move yet, so its board still has the
        // card in Backlog; the card stays where it was dropped.
        await model.reload().value
        XCTAssertEqual(model.ticketItems(in: .ready).map(\.ticketID), ["CD-1"])

        model.revertPendingTicketChange(pending)
        XCTAssertEqual(model.ticketItems(in: .ready).map(\.ticketID), [])
        XCTAssertEqual(Set(model.ticketItems(in: .backlog).map(\.ticketID)), ["TL-1", "CD-1"])

        // A settled change no longer overrides what the daemon reports.
        let settled = model.beginPendingTicketChange(ticketID: "CD-1", projectPath: clientPath, lane: .ready)
        model.settlePendingTicketChange(settled)
        await model.reload().value
        XCTAssertEqual(model.ticketItems(in: .ready).map(\.ticketID), [])
    }

    // MARK: - RR-622: a released card travels to its place

    func testACancelledDragReturnsTheCardToWhereItBegan() throws {
        let item = try ticketItem(
            projectName: "Tools", path: "/repo/tools", ticketID: "TL-1", title: "Tools backlog", status: "backlog"
        )
        let model = ProgramBoardViewModel()
        model.beginDrag(
            item: item,
            sourceLane: .backlog,
            location: CGPoint(x: 300, y: 200),
            startLocation: CGPoint(x: 100, y: 100),
            cardCenterOffset: CGSize(width: 10, height: 20),
            target: nil
        )
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 310, y: 220))

        // Letting go ends the drag at once; its card stays up where it was.
        model.releaseDrag()
        XCTAssertNil(model.dragItemID)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 310, y: 220))
        XCTAssertEqual(model.dragPreview?.isSettling, false)
        model.updateDrag(location: CGPoint(x: 900, y: 900), target: nil)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 310, y: 220), "A released card no longer follows the pointer")

        model.settleDrag(to: nil)
        XCTAssertEqual(model.dragPreview?.isSettling, true)
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 110, y: 120))

        spinMainRunLoop { model.dragPreview == nil }
        XCTAssertNil(model.dragPreview)
        XCTAssertNil(model.dragItemID)
    }

    func testADroppedCardTravelsToItsCardInTheNewLane() throws {
        let item = try ticketItem(
            projectName: "Tools", path: "/repo/tools", ticketID: "TL-1", title: "Tools backlog", status: "backlog"
        )
        let model = ProgramBoardViewModel()
        model.columnFrames = [.ready: CGRect(x: 400, y: 0, width: 260, height: 600)]

        // The card is still mounted in the lane it left: no destination yet.
        model.workCardCenter = { _ in CGPoint(x: 130, y: 80) }
        XCTAssertNil(model.settledCardCenter(itemID: item.id, lane: .ready))
        // Laid out in Ready, but scrolled below the lane: stay inside it.
        model.workCardCenter = { _ in CGPoint(x: 530, y: 900) }
        XCTAssertEqual(model.settledCardCenter(itemID: item.id, lane: .ready), CGPoint(x: 530, y: 600))

        func drag() {
            model.beginDrag(
                item: item,
                sourceLane: .backlog,
                location: CGPoint(x: 500, y: 300),
                startLocation: CGPoint(x: 100, y: 100),
                cardCenterOffset: .zero,
                target: nil
            )
        }
        drag()
        model.releaseDrag()
        model.settleDrag(to: CGPoint(x: 530, y: 80))
        XCTAssertEqual(model.dragPreview?.cardCenter, CGPoint(x: 530, y: 80))

        // A drag begun while the last card settles is not ended by it.
        drag()
        XCTAssertEqual(model.dragPreview?.isSettling, false)
        spinMainRunLoop(for: ProgramBoardViewModel.dragSettleDuration + 0.15) { false }
        XCTAssertNotNil(model.dragPreview)
        model.endDrag()
    }

    func testTicketCardAccessibilityLabelNamesTheTicketAndItsTrouble() throws {
        let plain = try ticketItem(
            projectName: "Tools", path: "/repo/tools", ticketID: "TL-1", title: "Tools backlog", status: "backlog"
        )
        XCTAssertEqual(
            plain.programCardAccessibilityLabel,
            (plain.programCardMetadataParts + ["Tools backlog"]).joined(separator: ", ")
        )
        XCTAssertTrue(plain.programCardAccessibilityLabel.hasPrefix("TL-1"))

        let blocked = try ticketItem(
            projectName: "Tools", path: "/repo/tools", ticketID: "TL-2", title: "Blocked work", status: "backlog",
            blockedBy: ["TL-1"]
        )
        let issue = try XCTUnwrap(blocked.programCardIssue)
        XCTAssertTrue(blocked.programCardAccessibilityLabel.contains("Blocked work"))
        XCTAssertTrue(blocked.programCardAccessibilityLabel.hasSuffix("\(issue.title): \(issue.detail)"))
    }

    private func spinMainRunLoop(for timeout: TimeInterval = 5, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func programBoardSnapshot(clientPath: String, toolsPath: String) throws -> ProgramDashboardSnapshot {
        ProgramDashboardSnapshot(
            summary: response(
                query: "summary",
                projects: 2,
                items: [
                    try projectItem(name: "Client Dashboard", path: clientPath),
                    try projectItem(name: "Tools", path: toolsPath),
                ]
            ),
            backlogWork: response(
                query: "backlog_lane",
                projects: 2,
                items: [
                    try ticketItem(projectName: "Client Dashboard", path: clientPath, ticketID: "CD-1", title: "Client backlog", status: "backlog"),
                    try ticketItem(projectName: "Tools", path: toolsPath, ticketID: "TL-1", title: "Tools backlog", status: "backlog"),
                ]
            ),
            readyWork: emptyResponse(query: "ready_lane", projects: 2),
            inProgressWork: emptyResponse(query: "in_progress_lane", projects: 2),
            doneWork: emptyResponse(query: "done_lane", projects: 2),
            awaitingMerge: emptyResponse(query: "awaiting_merge", projects: 2)
        )
    }

    private func projectItem(
        name: String,
        path: String,
        backlog: Int = 0,
        ready: Int = 0,
        inProgress: Int = 0,
        done: Int = 0
    ) throws -> ProgramStatusItem {
        try decodeItem([
            "project": ["name": name, "path": path],
            "backlog_tickets": backlog,
            "ready_tickets": ready,
            "in_progress_tickets": inProgress,
            "done_tickets": done,
            "providers": ["Codex", "Claude"],
        ])
    }

    func testNoteMetadataDecodingPreservesLegacyFallbackAndShowsDerivedContent() throws {
        let legacy = noteItem(id: "RR-N1", number: 1, projectName: "Relay", path: "/repo/relay")
        XCTAssertEqual(legacy.title, "Meeting transcript")
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy.card)) as? [String: Any])
        payload["metadata"] = [
            "origin": "generated", "state": "ready", "title": "Launch checklist review",
            "summary": "Documentation needs review before Friday.",
            "source_sha256": String(repeating: "a", count: 64),
        ]
        let card = try JSONDecoder().decode(RelayProjectNoteCard.self, from: JSONSerialization.data(withJSONObject: payload))
        let item = ProgramBoardNoteItem(card: card, projectName: legacy.projectName,
                                        projectPath: legacy.projectPath, sync: legacy.sync)
        XCTAssertEqual(item.title, "Launch checklist review")
        XCTAssertEqual(item.card.metadata?.summary, "Documentation needs review before Friday.")
        XCTAssertNil(item.card.metadata?.statusLabel)
        payload["metadata"] = ["origin": "generated", "state": "failed", "error_code": "input_too_large"]
        let failed = try JSONDecoder().decode(RelayProjectNoteCard.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(failed.metadata?.statusLabel, "This note is too long to summarize. Shorten it and retry.")
        XCTAssertEqual(failed.noteID, legacy.card.noteID)
        XCTAssertEqual(failed.recordingState, legacy.card.recordingState)
    }

    private func noteItem(
        id: String,
        number: Int,
        projectName: String,
        path: String,
        materialized: Bool = true,
        archivedAt: String? = nil,
        syncState: String = "synced"
    ) -> ProgramBoardNoteItem {
        let reference = RelayProjectNoteReference(
            path: ".orchestrator/notes/\(id).md",
            artifactRef: "refs/heads/relay/artifacts",
            commit: "commit-\(number)",
            revision: "revision-\(number)",
            historyReference: "history-\(number)",
            verified: true,
            catalogCommit: "catalog-\(number)"
        )
        return ProgramBoardNoteItem(
            card: RelayProjectNoteCard(
                noteID: id,
                artifactID: "artifact-\(number)-\(projectName)",
                projectID: "project-\(projectName)",
                createdAt: "2026-09-20T10:00:00Z",
                updatedAt: "2026-09-20T11:00:00Z",
                recordingState: .completed,
                segmentCount: number,
                materialized: materialized,
                archivedAt: archivedAt,
                reference: reference
            ),
            projectName: projectName,
            projectPath: path,
            sync: RelayProjectNoteSyncState(
                mode: "sync",
                state: syncState,
                recovery: nil
            )
        )
    }

    private func ticketItem(
        projectName: String,
        path: String,
        ticketID: String,
        title: String,
        status: String,
        priority: String = "medium",
        dependsOn: [String] = [],
        blockedBy: [String] = [],
        ticketModifiedAt: TimeInterval? = nil,
        runID: Int? = nil,
        runState: String? = nil,
        activity: String? = nil,
        branch: String? = nil,
        provider: String? = nil
    ) throws -> ProgramStatusItem {
        var object: [String: Any] = [
            "project": ["name": projectName, "path": path],
            "ticket_id": ticketID,
            "title": title,
            "status": status,
            "priority": priority,
            "depends_on": dependsOn,
            "blocked_by": blockedBy,
        ]
        if let runID {
            object["run_id"] = runID
        }
        if let ticketModifiedAt {
            object["ticket_modified_at"] = ticketModifiedAt
        }
        if let runState {
            object["run_state"] = runState
        }
        if let activity {
            object["activity"] = activity
        }
        if let branch {
            object["branch"] = branch
        }
        if let provider {
            object["provider"] = provider
        }
        return try decodeItem(object)
    }

    private func decodeItem(_ object: [String: Any]) throws -> ProgramStatusItem {
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(ProgramStatusItem.self, from: data)
    }

    private func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        let decoded = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(decoded as? [String: Any])
    }

    private func previewPath(_ attachment: ProgramTicketImageAttachment?) -> String? {
        guard let attachment else { return nil }
        if case .preview(let url) = attachment.state {
            return url.path
        }
        return nil
    }

    private func failureReason(_ attachment: ProgramTicketImageAttachment) -> String? {
        if case .failure(let reason) = attachment.state {
            return reason
        }
        return nil
    }

    private func writeTestImage(
        at url: URL,
        fileType: NSBitmapImageRep.FileType,
        size: NSSize = NSSize(width: 64, height: 64)
    ) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let width = max(Int(size.width), 1)
        let height = max(Int(size.height), 1)
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.systemBlue.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try XCTUnwrap(rep.representation(using: fileType, properties: [:]))
        try data.write(to: url)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-runner-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readTicket(repo: URL, id: String) throws -> Ticket {
        let url = repo
            .appendingPathComponent(".orchestrator", isDirectory: true)
            .appendingPathComponent("\(id).md")
        let contents = try String(contentsOf: url)
        return try TicketParser.parse(contents: contents)
    }

    private func writeTicket(
        repo: URL,
        id: String,
        title: String,
        status: String,
        dependsOn: [String] = [],
        body: String
    ) throws {
        let dir = repo.appendingPathComponent(".orchestrator", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let contents = """
        ---
        id: \(id)
        title: \(title)
        status: \(status)
        priority: medium
        depends_on: [\(dependsOn.joined(separator: ", "))]
        run_id: null
        canceled: false
        ---

        \(body)
        """
        try contents.write(
            to: dir.appendingPathComponent("\(id).md"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func writeConfig(repo: URL, prefix: String, nextID: Int) throws {
        let dir = repo.appendingPathComponent(".orchestrator", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let contents = """
        prefix = "\(prefix)"
        next_id = \(nextID)

        """
        try contents.write(
            to: dir.appendingPathComponent("config.toml"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func ticket(
        id: String,
        status: Ticket.Status,
        dependsOn: [String] = [],
        canceled: Bool = false,
        runId: Int? = nil
    ) -> Ticket {
        Ticket(
            id: id,
            title: id,
            status: status,
            priority: .medium,
            dependsOn: dependsOn,
            runId: runId,
            canceled: canceled,
            order: 0,
            description: nil,
            body: ""
        )
    }
}

private final class ProgramDashboardFetchSpy {
    private let lock = NSLock()
    private var results: [Result<ProgramDashboardSnapshot, Error>]
    private let delayNanoseconds: UInt64
    private var calls = 0

    init(results: [Result<ProgramDashboardSnapshot, Error>], delayNanoseconds: UInt64 = 0) {
        self.results = results
        self.delayNanoseconds = delayNanoseconds
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func fetch() async throws -> ProgramDashboardSnapshot {
        let result = nextResult()

        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        return try result.get()
    }

    private func nextResult() -> Result<ProgramDashboardSnapshot, Error> {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return results.count > 1 ? results.removeFirst() : results[0]
    }
}

private final class LockedDashboardRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [ProgramBoardDashboardRequest] = []

    var values: [ProgramBoardDashboardRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func append(_ request: ProgramBoardDashboardRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }
}

private final class ScopedProgramDashboardFetchSpy {
    private let snapshot: ProgramDashboardSnapshot
    private(set) var scopes: [[String]] = []

    init(snapshot: ProgramDashboardSnapshot) {
        self.snapshot = snapshot
    }

    func fetch(repoPaths: [String]) async throws -> ProgramDashboardSnapshot {
        scopes.append(repoPaths)
        return snapshot
    }
}

private struct ProgramBoardTestError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}
