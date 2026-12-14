import SwiftUI

enum WorkspaceTerminalLayout {
    static let tabHeight: CGFloat = 40
    static let tabGap: CGFloat = 8
    static let tabCornerRadius: CGFloat = 12
    static let addButtonSize: CGFloat = 32
    static let addButtonCornerRadius: CGFloat = GraphicalTheme.radiusXS
    static let shoulderRadius = tabCornerRadius + tabGap
    static let horizontalPadding = BoardDarkSurfaceStyle.columnCornerRadius + shoulderRadius
}

/// The Workspace terminal's panel. RR-469/RR-519/RR-523: while a session runs,
/// a tab strip lists its agents by name in table order, and a "+" opens a menu
/// of the agents not running. The selected tab and terminal
/// share one outline; only that outline morphs on selection, leaving the live
/// terminal's layout and hit targets stationary.
struct WorkspaceTerminalSurface<Content: View>: View {
    var tabs: [AppState.PMTab] = []
    var selectedID: String?
    /// Non-nil when "+" is unavailable; the reason names why, such as all four agents running.
    var addUnavailableReason: String?
    /// The agents the "+" menu lists: those not running, in table order.
    var addableAgents: [SessionAgent] = []
    /// Command-T sets this to open the "+" menu; closing the menu clears it.
    var addMenuRequested: Binding<Bool> = .constant(false)
    var select: (String) -> Void = { _ in }
    var close: (String) -> Void = { _ in }
    var add: (SessionAgent) -> Void = { _ in }
    /// RR-634: each agent's status glyph and status line, as on Relay Remote's tabs.
    var tabStates: [SessionAgent: AgentChatScreenState.Tab] = [:]
    /// RR-556: the selected agent's panel mode, switched from the
    /// Chat | Terminal toggle on the strip's far right (RR-632).
    var mode: WorkspaceTerminalMode = .terminal
    var setMode: (WorkspaceTerminalMode) -> Void = { _ in }
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var contentTop: CGFloat {
        tabs.isEmpty ? 0 : WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
    }

    var body: some View {
        VStack(spacing: 0) {
            if !tabs.isEmpty {
                HStack(spacing: WorkspaceTerminalLayout.tabGap) {
                    ForEach(tabs) { tab in
                        WorkspaceSessionTab(
                            tab: tab,
                            state: tabStates[tab.agent],
                            selected: tab.id == selectedID,
                            select: { select(tab.id) },
                            close: { close(tab.id) }
                        )
                        .anchorPreference(key: TerminalTabBounds.self, value: .bounds) { [tab.id: $0] }
                        .transition(.relayElement)
                    }
                    WorkspaceAddTabButton(unavailableReason: addUnavailableReason, agents: addableAgents,
                                          isMenuPresented: addMenuRequested, add: add)
                    Spacer(minLength: 0)
                    WorkspaceModeSwitch(mode: mode, setMode: setMode)
                }
                .frame(height: WorkspaceTerminalLayout.tabHeight)
                .padding(.horizontal, WorkspaceTerminalLayout.horizontalPadding)
                .padding(.bottom, WorkspaceTerminalLayout.tabGap)
            }
            content()
        }
        .backgroundPreferenceValue(TerminalTabBounds.self) { anchors in
            GeometryReader { proxy in
                let frame = selectedID.flatMap { anchors[$0] }.map { proxy[$0] } ?? .zero
                let outline = WorkspaceTerminalOutline(tabFrame: frame, contentTop: contentTop)
                outline
                    .fill(BoardDarkSurfaceStyle.panelFill)
                    .overlay {
                        outline.stroke(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                    }
                    .background {
                        PanelGlassUnderlay().clipShape(outline)
                    }
                    .animation(reduceMotion ? nil : RelayMotion.change, value: frame)
            }
            .allowsHitTesting(false)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: tabs.map(\.id))
    }
}

private struct TerminalTabBounds: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Rounded shoulders make the raised tab flow into the terminal. Interpolating
/// its position and width gives the selection one continuous, liquid contour.
struct WorkspaceTerminalOutline: Shape {
    var tabFrame: CGRect
    let contentTop: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(tabFrame.minX, tabFrame.width) }
        set { tabFrame.origin.x = newValue.first; tabFrame.size.width = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: 0.5, dy: 0.5)
        let top = bounds.minY + contentTop
        let radius = BoardDarkSurfaceStyle.columnCornerRadius - 0.5
        // Stroke centers sit half a point inside each surface. The concave
        // shoulder shares its center with the adjacent tab's convex corner.
        let shoulder = WorkspaceTerminalLayout.shoulderRadius + 0.5
        let cap = WorkspaceTerminalLayout.tabCornerRadius - 0.5
        let left = max(bounds.minX + radius + shoulder, tabFrame.minX + 0.5)
        let right = min(bounds.maxX - radius - shoulder, tabFrame.maxX - 0.5)
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: top + radius))
        path.addArc(tangent1End: CGPoint(x: bounds.minX, y: top), tangent2End: CGPoint(x: bounds.minX + radius, y: top), radius: radius)
        if contentTop > 0, right - left > cap * 2 {
            path.addLine(to: CGPoint(x: left - shoulder, y: top))
            path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left, y: top - shoulder), radius: shoulder)
            path.addLine(to: CGPoint(x: left, y: bounds.minY + cap))
            path.addArc(tangent1End: CGPoint(x: left, y: bounds.minY), tangent2End: CGPoint(x: left + cap, y: bounds.minY), radius: cap)
            path.addLine(to: CGPoint(x: right - cap, y: bounds.minY))
            path.addArc(tangent1End: CGPoint(x: right, y: bounds.minY), tangent2End: CGPoint(x: right, y: bounds.minY + cap), radius: cap)
            path.addLine(to: CGPoint(x: right, y: top - shoulder))
            path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right + shoulder, y: top), radius: shoulder)
        }
        path.addLine(to: CGPoint(x: bounds.maxX - radius, y: top))
        path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: top), tangent2End: CGPoint(x: bounds.maxX, y: top + radius), radius: radius)
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - radius))
        path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: bounds.maxY), tangent2End: CGPoint(x: bounds.maxX - radius, y: bounds.maxY), radius: radius)
        path.addLine(to: CGPoint(x: bounds.minX + radius, y: bounds.maxY))
        path.addArc(tangent1End: CGPoint(x: bounds.minX, y: bounds.maxY), tangent2End: CGPoint(x: bounds.minX, y: bounds.maxY - radius), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// RR-556: the toggle on the strip's far right switches the selected agent's
/// panel between the chat and the terminal. It is the app's standard segmented
/// toggle, detached from the panel outline (user, 2026-11-29). RR-632: it reads
/// Chat | Terminal; Chat is the chat beside the live terminal.
private struct WorkspaceModeSwitch: View {
    let mode: WorkspaceTerminalMode
    let setMode: (WorkspaceTerminalMode) -> Void

    var body: some View {
        SettingsSegmentedPicker(
            "Panel mode",
            selection: Binding(get: { mode }, set: setMode),
            options: WorkspaceTerminalMode.allCases.map { (label: $0.title, value: $0) }
        )
        // Wide enough that "Terminal" clears its segment's edges.
        .frame(width: 184)
        .notchHint("Switch between chat and terminal (⌘J)")
    }
}

private struct WorkspaceSessionTab: View {
    let tab: AppState.PMTab
    var state: AgentChatScreenState.Tab?
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var isHovered = false
    @State private var closeHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// RR-634: the hint is the agent's status line, as under its name on the iPhone.
    private var hint: String {
        if let status = state?.status { return "\(tab.name) · \(status)" }
        return tab.isLive ? (selected ? "\(tab.name) active" : "Make \(tab.name) active") : "Start \(tab.name)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: select) {
                HStack(spacing: 8) {
                    Text(tab.name)
                        .font(AppTypography.font(.menuTab))
                        .lineLimit(1)
                        .opacity(tab.isLive ? 1 : 0.5)
                    // RR-634: the agent's status glyph, as on the iPhone's tabs.
                    if let state {
                        AgentChatStatusGlyph(glyph: state.glyph)
                    }
                    // A tab whose agent wants attention carries a white dot
                    // after its name until it is opened (user, 2026-11-28).
                    if tab.needsAttention {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 6, height: 6)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                .animation(RelayMotion.hover, value: tab.needsAttention)
                .padding(.leading, 16)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .notchHint(hint)
            .accessibilityLabel(tab.isLive ? (tab.needsAttention ? "\(tab.name), needs attention" : tab.name)
                                : "\(tab.name), off")
            .accessibilityValue(state?.status ?? "")
            .accessibilityHint(tab.isLive ? "Make \(tab.name) the active agent; voice and replies follow it."
                               : "Start \(tab.name) again, resuming its conversation, and make it active.")
            Button(action: close) {
                LucideImage(.x, size: 14)
                    .frame(width: 28, height: 28)
                    .background(closeHovered ? BoardDarkSurfaceStyle.cardActiveFill : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.graphicalPress)
            .padding(.trailing, 8)
            .onHover { closeHovered = $0 }
            .notchHint("Stop \(tab.name)")
            .accessibilityLabel("Stop \(tab.name)")
        }
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .background {
            if !selected {
                // The selected tab's surface, so every tab is one colour at rest.
                RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.tabCornerRadius, style: .circular)
                    .fill(isHovered ? BoardDarkSurfaceStyle.tabActionHoverFill : BoardDarkSurfaceStyle.panelFill)
                    .background {
                        PanelGlassUnderlay().clipShape(
                            RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.tabCornerRadius, style: .circular)
                        )
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.tabCornerRadius, style: .circular)
                            .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                    }
                    .transition(.opacity)
            }
        }
        .onHover { isHovered = $0 }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: selected)
        .animation(RelayMotion.hover, value: isHovered)
        .animation(RelayMotion.hover, value: closeHovered)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// RR-523: opens the menu of agents not running; choosing one starts it.
/// Disabled while all four run, and while one is starting.
private struct WorkspaceAddTabButton: View {
    let unavailableReason: String?
    let agents: [SessionAgent]
    @Binding var isMenuPresented: Bool
    let add: (SessionAgent) -> Void
    @State private var isHovered = false

    private var isAvailable: Bool { unavailableReason == nil && !agents.isEmpty }

    var body: some View {
        Button { isMenuPresented.toggle() } label: {
            LucideImage(.plus, size: 16)
                // Only the icon dims while unavailable: dimming the whole
                // button let the background show through its glass.
                .opacity(isAvailable ? 1 : 0.45)
                .frame(width: WorkspaceTerminalLayout.addButtonSize, height: WorkspaceTerminalLayout.addButtonSize)
                .background {
                    RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.addButtonCornerRadius, style: .continuous)
                        .fill(isHovered && isAvailable
                            ? BoardDarkSurfaceStyle.tabActionHoverFill : BoardDarkSurfaceStyle.panelFill)
                        .background {
                            PanelGlassUnderlay().clipShape(
                                RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.addButtonCornerRadius, style: .continuous)
                            )
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: WorkspaceTerminalLayout.addButtonCornerRadius, style: .continuous)
                                .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                        }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .disabled(!isAvailable)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint(unavailableReason ?? "Add agent")
        .accessibilityLabel("Add agent")
        .accessibilityHint(unavailableReason ?? "Choose \(SessionAgent.list(agents)) to start.")
        .background {
            SettingsDropdownPresenter(isPresented: $isMenuPresented, minWidth: 160) {
                SessionAgentMenuOptions(agents: agents, start: add) { isMenuPresented = false }
            }
        }
        .onChange(of: isAvailable) { _, available in
            if !available { isMenuPresented = false }
        }
    }
}
