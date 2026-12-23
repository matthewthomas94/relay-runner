import SwiftUI

struct SessionWheelView: View {
    @Bindable var model: SessionWheelModel
    let selectSlot: (Int, Bool) -> Void
    let performAgentAction: (SessionWheelAgentAction) -> Void
    let selectCenter: () -> Void
    let dismiss: () -> Void
    var performNoteAction: (SessionWheelNoteAction) -> Void = { _ in }
    var performWorkspaceAction: (SessionWheelWorkspaceAction) -> Void = { _ in }
    var hoverFeedback: (CGPoint?, SessionWheelHaptics.Target?) -> Void = { _, _ in }
    var performVoiceInput: (VoiceInput) -> Void = { _ in }
    var performKeepAwake: () -> Void = {}
    var performRemoteMode: () -> Void = {}
    var performAutoPlay: () -> Void = {}
    var presentation = SessionWheelPresentation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hubHovered = false
    @State private var hintOwner = UUID()
    @State var menuMotion = SessionWheelMenuMotion()

    private let geometry = SessionWheelGeometry.self
    static let coordinateSpace = "session-wheel"
    /// The submenu arc's icons, sized to read inside its narrow sectors.
    static let submenuIconSize: CGFloat = 12
    private var submenuSlot: Int? { model.submenuSlot }

    var body: some View {
        let requestedMenu = SessionWheelMenu(model)
        TimelineView(.animation(paused: !menuMotion.motion.isAnimating)) { _ in
            let menuProgress = menuMotion.motion.progress(at: ProcessInfo.processInfo.systemUptime)
            let progress = reduceMotion ? menuProgress : min(presentation.progress, menuProgress)
            SessionWheelSubmenuAnimation(progress: .init(slot: submenuSlot)) { submenus in
                wheel(menu: menuMotion.displayed ?? requestedMenu,
                      tiles: SessionWheelPresentation(progress: progress, reduceMotion: reduceMotion),
                      submenus: submenus)
            }
            .animation(SessionWheelSubmenuPresentation.animation(reduceMotion: reduceMotion), value: submenuSlot)
        }
        .task(id: requestedMenu) {
            await menuMotion.update(to: requestedMenu, reduceMotion: reduceMotion)
        }
    }

    func wheel(menu: SessionWheelMenu, tiles: SessionWheelPresentation,
               submenus: SessionWheelSubmenuProgress? = nil) -> some View {
        let submenus = submenus ?? .init(slot: submenuSlot)
        return ZStack {
            Color.clear.contentShape(Rectangle()).onTapGesture { point in
                if !geometry.contains(point, submenuSlot: geometry.submenuSlot(at: point) { submenus[$0] > 0 }) {
                    dismiss()
                }
            }
            // Pure black, like the notch and the recording pill; the glass is on the tiles.
            SessionWheelLiquidBackdrop(progress: submenus, reduceMotion: reduceMotion)
                .shadow(color: .black.opacity(0.45), radius: 16, y: 6)
                .scaleEffect(presentation.discScale)
                .opacity(presentation.discScale == 0 ? 0 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            ZStack {
                ForEach(0..<geometry.slotCount, id: \.self) { index in
                    slot(index, menu: menu)
                        .compositingGroup()
                        .blur(radius: tiles.segmentBlur)
                        .offset(tiles.segmentOffset(index))
                }
            }
            .mask {
                Circle().frame(width: geometry.wheelRadius * 2, height: geometry.wheelRadius * 2)
            }
            .scaleEffect(tiles.discScale)
            .opacity(tiles.segmentVisibility * tiles.opacity)
            .allowsHitTesting(!menuMotion.motion.isAnimating && menu.identity == SessionWheelMenu(model).identity)
            .accessibilityHidden(menuMotion.motion.isAnimating)
            .transaction { $0.animation = nil }
            ZStack {
                ForEach(0..<geometry.slotCount, id: \.self) { index in
                    let frame = SessionWheelSubmenuPresentation(progress: submenus[index], reduceMotion: reduceMotion)
                    if index == SessionWheelShortcut.noteTaker.rawValue,
                       menu.shortcut(at: index) == .noteTaker, frame.progress > 0 {
                        ZStack {
                            ForEach(SessionWheelNoteAction.allCases, id: \.rawValue) { action in
                                noteActionButton(action)
                            }
                        }
                        .compositingGroup()
                        .scaleEffect(frame.scale)
                        .opacity(frame.controlsOpacity)
                        .allowsHitTesting(model.isHoveringNoteTaker
                            && frame.controlsTakeClicks(pointerOnRing: model.isPointerOnSubmenuRing))
                        .accessibilityHidden(!model.isHoveringNoteTaker)
                        .transition(.identity)
                        .transaction { $0.animation = nil }
                    } else if index == SessionWheelShortcut.workspace.rawValue,
                              menu.shortcut(at: index) == .workspace, frame.progress > 0 {
                        ZStack {
                            ForEach(SessionWheelWorkspaceAction.allCases, id: \.rawValue) { action in
                                workspaceActionButton(action)
                            }
                        }
                        .compositingGroup()
                        .scaleEffect(frame.scale)
                        .opacity(frame.controlsOpacity)
                        .allowsHitTesting(model.isHoveringWorkspace
                            && frame.controlsTakeClicks(pointerOnRing: model.isPointerOnSubmenuRing))
                        .accessibilityHidden(!model.isHoveringWorkspace)
                        .transition(.identity)
                        .transaction { $0.animation = nil }
                    } else if index == SessionWheelShortcut.settings.rawValue,
                              menu.shortcut(at: index) == .settings, frame.progress > 0 {
                        ZStack {
                            voiceInputSwitch
                            remoteModeButton
                            keepAwakeButton
                            autoPlayButton
                        }
                        .compositingGroup()
                        .scaleEffect(frame.scale)
                        .opacity(frame.controlsOpacity)
                        .allowsHitTesting(model.isHoveringSettings
                            && frame.controlsTakeClicks(pointerOnRing: model.isPointerOnSubmenuRing))
                        .accessibilityHidden(!model.isHoveringSettings)
                        .transition(.identity)
                        .transaction { $0.animation = nil }
                    } else if index == geometry.sessionSlots[0], frame.progress > 0 {
                        let items = model.sessionItems
                        ZStack {
                            ForEach(Array(items.enumerated()), id: \.element.id) { position, item in
                                agentItemButton(item, index: position, slot: index)
                            }
                        }
                        .compositingGroup()
                        .scaleEffect(frame.scale)
                        .opacity(frame.controlsOpacity)
                        .allowsHitTesting(model.isHoveringSession
                            && frame.controlsTakeClicks(pointerOnRing: model.isPointerOnSubmenuRing))
                        .accessibilityHidden(!model.isHoveringSession)
                        .transition(.identity)
                        .transaction { $0.animation = nil }
                    }
                }
            }
            .mask { SessionWheelSubmenuExterior().fill(style: FillStyle(eoFill: true)) }
            .scaleEffect(presentation.discScale)
            .opacity(presentation.segmentVisibility)
            hub
                .compositingGroup()
                .blur(radius: presentation.hubBlur)
                .opacity(presentation.hubVisibility)
                .mask {
                    Circle().frame(width: geometry.wheelRadius * 2, height: geometry.wheelRadius * 2)
                        .scaleEffect(presentation.discScale)
                }
        }
        .frame(width: geometry.diameter, height: geometry.diameter)
        .coordinateSpace(name: Self.coordinateSpace)
        .opacity(presentation.opacity)
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .preferredColorScheme(.dark)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                model.hover(at: point)
                updateHint(at: point)
                var target = SessionWheelHaptics.target(at: point, model: model)
                if menuMotion.motion.isAnimating || menu.identity != SessionWheelMenu(model).identity
                    || tiles.progress < 1 || presentation.progress < 1 {
                    target = nil
                }
                if case .action(let slot, _) = target, !reduceMotion, submenus[slot] < 0.95 {
                    target = nil
                }
                hoverFeedback(point, target)
            case .ended:
                model.clearHover()
                NotchHoverDescriptor.hide(owner: hintOwner)
                hoverFeedback(nil, nil)
            }
        }
        .onDisappear { NotchHoverDescriptor.hide(owner: hintOwner) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session wheel")
    }

    /// Names the hovered segment or outer control in the notch.
    private func updateHint(at point: CGPoint) {
        if let hint = model.hoverDescriptor(at: point) {
            NotchHoverDescriptor.show(hint, owner: hintOwner)
        } else {
            NotchHoverDescriptor.hide(owner: hintOwner)
        }
    }

    private func slot(_ index: Int, menu: SessionWheelMenu) -> some View {
        let session = menu.sessions[index]
        let shortcut = menu.shortcut(at: index)
        // Tiles show only their icon; the title names the tile to VoiceOver and
        // the notch names the action a click takes. RR-521: the session tile
        // always reads Agents and never starts a session.
        let title = shortcut?.title ?? SessionWheelSessionSlot.title
        let sessionHint = "Open Workspace on the Agents tab. Move outward to start or switch to an agent."
        let presentation = ProgramBoardInteractionPresentation.resolve(
            surface: .projectCard,
            // RR-521: the session tile is always Agents, so a running
            // session doesn't light it; only hover (and a recording Note Taker) does.
            isSelected: shortcut == .noteTaker && model.notePhase.ownsForeground,
            isHovered: !menuMotion.motion.isAnimating && model.hoveredSlot == index, reduceMotion: reduceMotion
        )
        let shape = SessionWheelSector(slot: index, innerRadius: geometry.segmentInnerRadius,
                                       outerRadius: geometry.segmentOuterRadius)
        return Button {
            selectSlot(index, true)
        } label: {
            ZStack {
                controlBackground(shape, presentation: presentation)
                LucideImage(shortcut?.symbol ?? SessionWheelSessionSlot.symbol, size: 20)
                    .position(geometry.position(slot: index, radius: 119))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(presentation.animation, value: presentation)
        .accessibilityLabel(session.map { "\(title), \($0.name)" } ?? title)
        .accessibilityHint(shortcut == .noteTaker
            ? "Open Notetaker. Move outward for recording controls."
            : shortcut == .workspace ? "Open Workspace. Move outward to create a ticket or a project, or add a project."
            : shortcut == .settings ? "Open Settings. Move outward for voice input, Keep Awake, voice autoplay and Remote mode."
            : shortcut != nil ? "Open \(title)" : sessionHint)
        .accessibilityAction {
            selectSlot(index, false)
        }
        .accessibilityActions {
            if shortcut == .noteTaker {
                ForEach(SessionWheelNoteAction.allCases, id: \.rawValue) { action in
                    if action.isEnabled(for: model.notePhase) {
                        Button(action.title(for: model.notePhase)) { performNoteAction(action) }
                    }
                }
            }
            if shortcut == .workspace {
                ForEach(SessionWheelWorkspaceAction.allCases, id: \.rawValue) { action in
                    if model.isEnabled(action) {
                        Button(action.caption) { performWorkspaceAction(action) }
                    }
                }
            }
            if shortcut == .settings {
                ForEach(VoiceInput.allCases, id: \.self) { input in
                    if model.voiceInput.takesClicks(input) {
                        Button(SessionWheelVoiceInput.actionTitle(input)) { performVoiceInput(input) }
                    }
                }
                if model.remoteMode != .unavailable {
                    Button(model.remoteMode.actionTitle) { performRemoteMode() }
                }
                if !model.keepAwake.isPending {
                    Button(model.keepAwake.actionTitle) { performKeepAwake() }
                }
                Button(model.autoPlayActionTitle) { performAutoPlay() }
            }
            if shortcut == nil {
                // RR-521: each agent's segment, named as the notch names it.
                // RR-613: one action each; the active agent has nothing to switch to.
                ForEach(model.sessionItems) { item in
                    if !item.isActive, model.isEnabled(item.labelAction) {
                        Button(item.labelAction.title) { performAgentAction(item.labelAction) }
                    }
                }
            }
        }
    }

    /// The active agent's label is orange, another running agent's is the
    /// primary text colour and a stopped agent's is grey.
    static func agentLabelColor(_ item: SessionWheelAgent) -> Color {
        if item.isActive { return ProgramBoardStyle.activeTrayOrange }
        return item.isRunning ? ProgramBoardStyle.primaryText : ProgramBoardStyle.mutedText
    }

    /// RR-613: an agent segment shows only the agent's name.
    private func agentItemButton(_ item: SessionWheelAgent, index: Int, slot: Int) -> some View {
        let action = item.labelAction
        let layout = geometry.sessionAgentLayout(index, label: item.label)
        return submenuButton(index: index, slot: slot, title: action.title, help: model.caption(for: action),
                             symbol: nil, enabled: true,
                             hovered: model.hoveredSessionItem == item,
                             destructive: false,
                             labelGlyphs: layout.glyphs,
                             selected: item.isActive, labelColor: Self.agentLabelColor(item),
                             attentionDot: item.needsAttention ? layout.attentionDot : nil,
                             arc: geometry.sessionItemArc(index)) {
            guard model.isHoveringSession else { return }
            performAgentAction(action)
        }
        .accessibilityValue(item.needsAttention ? "Needs attention" : "")
        .accessibilityAddTraits(item.isActive ? .isSelected : [])
    }

    private func noteActionButton(_ action: SessionWheelNoteAction) -> some View {
        submenuButton(index: action.rawValue, slot: SessionWheelShortcut.noteTaker.rawValue,
                      title: action.title(for: model.notePhase), help: action.caption(for: model.notePhase),
                      symbol: action.symbol(for: model.notePhase), enabled: action.isEnabled(for: model.notePhase),
                      hovered: model.hoveredNoteAction == action, destructive: action == .cancel) {
            guard model.isHoveringNoteTaker else { return }
            performNoteAction(action)
        }
    }

    /// RR-614: icon-only cells; the caption is the VoiceOver name and the notch descriptor.
    private func workspaceActionButton(_ action: SessionWheelWorkspaceAction) -> some View {
        submenuButton(index: action.rawValue, slot: SessionWheelShortcut.workspace.rawValue,
                      title: action.caption, help: action.title,
                      symbol: action.symbol, enabled: model.isEnabled(action),
                      hovered: model.hoveredWorkspaceAction == action, destructive: false) {
            guard model.isHoveringWorkspace else { return }
            performWorkspaceAction(action)
        }
    }

    /// RR-662: `SettingsSegmentedPicker` bent around the wheel: one track, and
    /// a highlight that glides to the choice voice input is in.
    private var voiceInputSwitch: some View {
        let track = SessionWheelVoiceInputHighlight.track
        let choices = VoiceInput.allCases
        let current = model.voiceInput.current
        return ZStack {
            Group {
                controlBackground(track, presentation: .resolve(surface: .control, reduceMotion: reduceMotion))
                // Reduce Motion fades one highlight out and the other in.
                if reduceMotion {
                    ForEach(choices, id: \.self) { voiceInputHighlight($0).opacity($0 == current ? 1 : 0) }
                } else {
                    voiceInputHighlight(current)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: current)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(choices, id: \.self) { voiceInputButton($0) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Voice input")
    }

    private func voiceInputHighlight(_ input: VoiceInput) -> some View {
        let shape = SessionWheelVoiceInputHighlight(input)
        return shape
            .fill(GraphicalTheme.neutral4)
            .overlay(SessionWheelGlassRim(shape: shape, stops: BoardDarkSurfaceStyle.glassRimStops))
            .overlay { if contrast == .increased { shape.stroke(.white.opacity(0.55), lineWidth: 1) } }
    }

    private func voiceInputButton(_ input: VoiceInput) -> some View {
        let state = model.voiceInput
        let isCurrent = state.current == input
        let symbol = state.symbol(for: input)
        let isHovered = model.hoveredSettingsControl?.voiceInput == input && state.takesClicks(input)
        let color = !state.isOffered(input)
            ? (contrast == .increased ? GraphicalTheme.neutral7 : GraphicalTheme.neutral6)
            : isCurrent || isHovered ? ProgramBoardStyle.primaryText : ProgramBoardStyle.mutedText
        let cell = SessionWheelVoiceInputCell(input: input)
        return Button {
            guard model.isHoveringSettings else { return }
            performVoiceInput(input)
        } label: {
            ZStack {
                // The name gives way to the symbol as Keep Awake's symbols do to
                // each other, one after the other.
                if let symbol {
                    LucideImage(symbol, size: Self.submenuIconSize)
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .id(symbol)
                        .transition(Self.voiceInputSwap)
                        .position(SessionWheelVoiceInputHighlight.position(of: input))
                } else {
                    Path { path in cell.label.forEach { path.addPath(Path($0.outline)) } }
                        .fill(color)
                        .transition(Self.voiceInputSwap)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: symbol)
            .animation(reduceMotion ? nil : RelayMotion.hover, value: color)
            .contentShape(cell)
        }
        .buttonStyle(SessionWheelActionButtonStyle())
        .disabled(!state.isOffered(input))
        .accessibilityLabel(input.title)
        .accessibilityHint(state.accessibilityHint(for: input))
        .accessibilityValue(state.pending == input ? "Pending" : "")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private static let voiceInputSwap = AnyTransition.asymmetric(
        insertion: .opacity.animation(RelayMotion.enterCurve.animation(duration: SessionWheelKeepAwakeGlyph.enterDuration)
            .delay(SessionWheelKeepAwakeGlyph.exitDuration)),
        removal: .opacity.animation(RelayMotion.exitCurve.animation(duration: SessionWheelKeepAwakeGlyph.exitDuration)))

    /// RR-645: the phone's Remote mode, orange while on; dimmed with no phone.
    private var remoteModeButton: some View {
        let mode = model.remoteMode
        return submenuButton(index: SessionWheelSettingsControl.remoteMode.rawValue, slot: SessionWheelShortcut.settings.rawValue,
                             title: mode.actionTitle, help: mode.accessibilityHint,
                             symbol: .smartphone, enabled: mode != .unavailable,
                             hovered: model.hoveredSettingsControl == .remoteMode,
                             destructive: false, isOn: mode == .on,
                             subdivisions: SessionWheelSettingsControl.subdivisionCount) {
            guard model.isHoveringSettings else { return }
            performRemoteMode()
        }
        .accessibilityValue(mode == .unavailable ? "No phone connected" : mode == .on ? "On" : "Off")
    }

    private var keepAwakeButton: some View {
        let state = model.keepAwake
        return submenuButton(index: SessionWheelSettingsControl.keepAwake.rawValue, slot: SessionWheelShortcut.settings.rawValue,
                             title: state.isPending ? state.status : state.actionTitle,
                             help: state.hoverAction,
                             symbol: SessionWheelKeepAwakeGlyph.Look(state).symbol,
                             // Pending stays legible; the controller ignores clicks until it settles.
                             enabled: true, hovered: model.hoveredSettingsControl == .keepAwake && !state.isPending,
                             destructive: false, keepAwake: state,
                             subdivisions: SessionWheelSettingsControl.subdivisionCount) {
            guard model.isHoveringSettings else { return }
            performKeepAwake()
        }
    }

    private var autoPlayButton: some View {
        submenuButton(index: SessionWheelSettingsControl.autoPlay.rawValue, slot: SessionWheelShortcut.settings.rawValue,
                      title: model.autoPlayActionTitle,
                      help: model.autoPlay ? "Turn off autoplay" : "Turn on autoplay",
                      symbol: .fastForward, enabled: true,
                      hovered: model.hoveredSettingsControl == .autoPlay,
                      destructive: false, isOn: model.autoPlay,
                      subdivisions: SessionWheelSettingsControl.subdivisionCount) {
            guard model.isHoveringSettings else { return }
            performAutoPlay()
        }
        .accessibilityValue(model.autoPlay ? "On" : "Off")
    }

    /// An agent segment passes `labelGlyphs` (its label set along the arc)
    /// and no symbol.
    private func submenuButton(index: Int, slot: Int, title: String, help: String, symbol: LucideIcon?,
                               enabled: Bool, hovered: Bool, destructive: Bool,
                               keepAwake: KeepAwakeState? = nil,
                               isOn: Bool? = nil, subdivisions: Int = 3,
                               labelGlyphs: [SessionWheelGeometry.Glyph]? = nil,
                               selected: Bool = false, labelColor: Color? = nil,
                               attentionDot: CGPoint? = nil,
                               arc: (start: CGFloat, width: CGFloat)? = nil,
                               perform: @escaping () -> Void) -> some View {
        let presentation = ProgramBoardInteractionPresentation.resolve(
            surface: .control, isEnabled: enabled,
            isSelected: selected,
            isHovered: hovered,
            reduceMotion: reduceMotion
        )
        let shape = SessionWheelSector(slot: slot, innerRadius: geometry.actionInnerRadius,
                                       outerRadius: geometry.actionOuterRadius, subdivision: index, subdivisions: subdivisions,
                                       arcStart: arc?.start, arcWidth: arc?.width)
        let offset = arc.map { $0.start + $0.width / 2 } ?? geometry.actionOffset(index, subdivisions: subdivisions)
        let foreground: Color = !enabled
            ? (contrast == .increased ? GraphicalTheme.neutral7 : GraphicalTheme.neutral6) // Kit disabled label
            : destructive ? ProgramBoardStyle.red
            : selected ? ProgramBoardStyle.activeTrayOrange
            : isOn.map { $0 ? ProgramBoardStyle.activeTrayOrange : .white } ?? ProgramBoardStyle.primaryText
        return Button(action: perform) {
            ZStack {
                controlBackground(shape, presentation: presentation)
                if let labelGlyphs {
                    // The label curves with its cell: one shape of its letters'
                    // outlines, so no letter snaps to the pixel grid off the arc.
                    Path { path in labelGlyphs.forEach { path.addPath(Path($0.outline)) } }
                        .fill(labelColor ?? foreground)
                } else {
                    Group {
                        if let keepAwake {
                            SessionWheelKeepAwakeGlyph(state: keepAwake, size: Self.submenuIconSize)
                        } else if let symbol {
                            LucideImage(symbol, size: Self.submenuIconSize)
                        }
                    }
                    .contentTransition(.opacity)
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: symbol)
                    .frame(width: geometry.actionLabelSize.width, height: geometry.actionLabelSize.height)
                    .foregroundStyle(foreground)
                    .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isOn)
                    // RR-615: icons stay upright wherever their cell sits on the arc.
                    .position(geometry.position(slot: slot, radius: geometry.actionRadius, offset: offset))
                }
                if let attentionDot {
                    // An agent that wants attention carries a white dot after
                    // its name, as its Workspace tab does, until it is
                    // switched to (user, 2026-11-28).
                    Circle()
                        .fill(Color.white)
                        .frame(width: geometry.agentAttentionDotDiameter, height: geometry.agentAttentionDotDiameter)
                        .position(attentionDot)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(SessionWheelActionButtonStyle())
        .disabled(!enabled)
        .animation(presentation.animation, value: presentation)
        .accessibilityLabel(title)
        .accessibilityHint(help)
    }

    private var hub: some View {
        let presentation = ProgramBoardInteractionPresentation.resolve(
            surface: .control, isHovered: hubHovered, reduceMotion: reduceMotion
        )
        let title = "Hide Workspace"
        let detail = model.notice ?? model.startUnavailableReason ?? ""
        return Button(action: selectCenter) {
            SessionWheelCloseGlyph()
                .frame(width: geometry.hubRadius * 2, height: geometry.hubRadius * 2)
                .background(controlBackground(Circle(), presentation: presentation))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .onHover { hubHovered = $0 }
    }

    private func controlBackground<S: Shape>(
        _ shape: S, presentation: ProgramBoardInteractionPresentation
    ) -> some View {
        // Glass tiles: the tile fill, lighter on hover or when selected, with
        // the rim drawn inside the tile's edge.
        shape
            .fill(presentation.usesHoverFill
                ? BoardDarkSurfaceStyle.wheelTileActiveFill : BoardDarkSurfaceStyle.wheelTileFill)
            .overlay(SessionWheelGlassRim(shape: shape, stops: BoardDarkSurfaceStyle.glassRimStops))
        .overlay {
            if contrast == .increased { shape.stroke(.white.opacity(0.55), lineWidth: 1) }
        }
        .animation(presentation.animation, value: presentation)
    }
}

/// A tile's glass edge. Wheel shapes are drawn in the whole wheel's frame, so
/// the highlight runs across the shape's own bounds, not the wheel's: every
/// tile catches the light at its top left wherever it sits.
private struct SessionWheelGlassRim<S: Shape>: View {
    let shape: S
    let stops: [Gradient.Stop]

    var body: some View {
        GeometryReader { proxy in
            let box = shape.path(in: CGRect(origin: .zero, size: proxy.size)).boundingRect
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)
            shape
                .stroke(
                    LinearGradient(
                        stops: stops,
                        startPoint: UnitPoint(x: box.minX / width, y: box.minY / height),
                        endPoint: UnitPoint(x: box.maxX / width, y: box.maxY / height)
                    ),
                    lineWidth: 2
                )
                .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}

private struct SessionWheelActionButtonStyle: ButtonStyle {
    // The wheel dims only the disabled icon, keeping the segment's fill intact.
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct SessionWheelSector: Shape {
    let slot: Int
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    var subdivision: Int?
    var cornerRadius: CGFloat?
    var padding: CGFloat = 0
    /// Adjacent subdivisions joined into one control.
    var span = 1
    var subdivisions = 3
    /// RR-469: an explicit arc relative to the slot's centre, for the session
    /// submenu's agent segments. Overrides the subdivision.
    var arcStart: CGFloat? = nil
    var arcWidth: CGFloat? = nil

    func path(in rect: CGRect) -> Path {
        let innerRadius = self.innerRadius - padding
        let outerRadius = self.outerRadius + padding
        let step = 2 * CGFloat.pi / CGFloat(SessionWheelGeometry.slotCount)
        let subdivisionWidth = step / CGFloat(subdivisions)
        let halfGap = SessionWheelGeometry.segmentGap / 2 - padding
        let width: CGFloat
        let start: CGFloat
        // Screen angles here run clockwise from the +x axis, a quarter turn behind the wheel's.
        let centre = SessionWheelGeometry.screenAngle(slot: slot) - .pi / 2
        if let arcStart, let arcWidth {
            width = arcWidth
            start = centre + arcStart
        } else {
            width = subdivision == nil ? step : subdivisionWidth * CGFloat(span)
            start = centre - step / 2 + CGFloat(subdivision ?? 0) * subdivisionWidth
        }
        let end = start + width
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let corner = min((cornerRadius ?? (subdivision == nil && arcStart == nil ? SessionWheelGeometry.segmentCornerRadius
                                                             : SessionWheelGeometry.actionCornerRadius)) + padding,
                         (outerRadius - innerRadius) / 2)
        // Offset each straight edge by half the gap so spacing stays constant at every radius.
        // Corner circles still meet those parallel edges and concentric arcs tangentially.
        // Backdrop padding expands all edges and corners by the same amount.
        let outerInset = asin((corner + halfGap) / (outerRadius - corner))
        let innerInset = asin((corner + halfGap) / (innerRadius + corner))
        func point(_ radius: CGFloat, _ angle: CGFloat) -> CGPoint {
            CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        let innerEndCorner = point(innerRadius + corner, end - innerInset)
        let outerStartCorner = point(outerRadius - corner, start + outerInset)
        var path = Path()
        path.addArc(center: center, radius: outerRadius,
                    startAngle: .radians(start + outerInset), endAngle: .radians(end - outerInset), clockwise: false)
        path.addArc(center: point(outerRadius - corner, end - outerInset), radius: corner,
                    startAngle: .radians(end - outerInset), endAngle: .radians(end + .pi / 2), clockwise: false)
        path.addLine(to: CGPoint(x: innerEndCorner.x - corner * sin(end),
                                y: innerEndCorner.y + corner * cos(end)))
        path.addArc(center: innerEndCorner, radius: corner,
                    startAngle: .radians(end + .pi / 2), endAngle: .radians(end - innerInset + .pi), clockwise: false)
        path.addArc(center: center, radius: innerRadius,
                    startAngle: .radians(end - innerInset), endAngle: .radians(start + innerInset), clockwise: true)
        path.addArc(center: point(innerRadius + corner, start + innerInset), radius: corner,
                    startAngle: .radians(start + innerInset + .pi), endAngle: .radians(start + 3 * .pi / 2), clockwise: false)
        path.addLine(to: CGPoint(x: outerStartCorner.x + corner * sin(start),
                                y: outerStartCorner.y - corner * cos(start)))
        path.addArc(center: outerStartCorner, radius: corner,
                    startAngle: .radians(start - .pi / 2), endAngle: .radians(start + outerInset), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// RR-662: the voice input switch's highlight, inside its track. `index` is
/// the choice it sits on, and in between while it glides.
struct SessionWheelVoiceInputHighlight: Shape {
    private static let geometry = SessionWheelGeometry.self
    static let slot = SessionWheelShortcut.settings.rawValue
    /// Between the track's edge and the highlight.
    static let inset: CGFloat = 3
    /// Half the track's gap to its neighbours is already inside its arc.
    private static let edge = (inset + geometry.segmentGap / 2) / geometry.actionRadius
    static let start = -geometry.sliceAngle / 2 + edge
    /// The track spans the first three of the submenu's six cells.
    static let width = (geometry.sliceAngle / 2 - 2 * edge) / CGFloat(VoiceInput.allCases.count)

    static let track = SessionWheelSector(slot: slot, innerRadius: geometry.actionInnerRadius,
                                          outerRadius: geometry.actionOuterRadius, subdivision: 0,
                                          span: VoiceInput.allCases.count,
                                          subdivisions: SessionWheelSettingsControl.subdivisionCount)

    var index: CGFloat
    var animatableData: CGFloat {
        get { index }
        set { index = newValue }
    }

    init(_ input: VoiceInput) { index = CGFloat(SessionWheelSettingsControl(input).rawValue) }

    /// A choice's middle, from the Settings slot's centre.
    static func offset(of input: VoiceInput) -> CGFloat {
        start + (CGFloat(SessionWheelSettingsControl(input).rawValue) + 0.5) * width
    }

    static func position(of input: VoiceInput) -> CGPoint {
        geometry.position(slot: slot, radius: geometry.actionRadius, offset: offset(of: input))
    }

    func path(in rect: CGRect) -> Path {
        // The padding cancels the sector's own gap, so choices sit edge to edge.
        let gap = SessionWheelGeometry.segmentGap / 2
        return SessionWheelSector(slot: Self.slot,
                                  innerRadius: SessionWheelGeometry.actionInnerRadius + Self.inset + gap,
                                  outerRadius: SessionWheelGeometry.actionOuterRadius - Self.inset - gap,
                                  cornerRadius: 0, padding: gap,
                                  arcStart: Self.start + index * Self.width, arcWidth: Self.width).path(in: rect)
    }
}

/// One choice's part of the voice input switch's track. The three meet, so
/// the switch has no dead strip between them.
struct SessionWheelVoiceInputCell: Shape {
    let input: VoiceInput

    /// Smaller than the agents' names, so that "True Whisper" fits its cell on
    /// two lines.
    static let labelSize: CGFloat = 10
    static let labelTracking: CGFloat = 0.5
    static let lineHeight: CGFloat = 11.5

    var label: [SessionWheelGeometry.Glyph] {
        let slot = SessionWheelVoiceInputHighlight.slot
        let centre = SessionWheelVoiceInputHighlight.offset(of: input)
        let lines = input.title.split(separator: " ").map(String.init)
        return lines.enumerated().flatMap { index, line in
            // Settings is on the lower half, where the tops of the letters
            // face the hub, so the first line is the inner one.
            let shift = (CGFloat(index) - CGFloat(lines.count - 1) / 2) * Self.lineHeight
            return SessionWheelGeometry.arcLabel(
                line, slot: slot, centre: centre,
                rotation: SessionWheelGeometry.labelRotation(slot: slot, offset: centre),
                radius: SessionWheelGeometry.actionRadius + shift,
                size: Self.labelSize, tracking: Self.labelTracking).glyphs
        }
    }

    func path(in rect: CGRect) -> Path {
        let geometry = SessionWheelGeometry.self
        let cell = geometry.sliceAngle / CGFloat(SessionWheelSettingsControl.subdivisionCount)
        let start = geometry.screenAngle(slot: SessionWheelVoiceInputHighlight.slot, offset: -geometry.sliceAngle / 2)
            - .pi / 2 + CGFloat(SessionWheelSettingsControl(input).rawValue) * cell
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var wedge = Path()
        wedge.move(to: center)
        wedge.addArc(center: center, radius: geometry.diameter,
                     startAngle: .radians(start), endAngle: .radians(start + cell), clockwise: false)
        wedge.closeSubpath()
        return SessionWheelVoiceInputHighlight.track.path(in: rect).intersection(wedge)
    }
}
