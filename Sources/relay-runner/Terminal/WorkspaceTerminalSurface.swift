import SwiftUI

enum WorkspaceTerminalLayout {
    static let tabHeight: CGFloat = 40
    static let tabGap: CGFloat = 8
    static let tabCornerRadius: CGFloat = 12
    static let addButtonSize: CGFloat = 32
    static let addButtonCornerRadius: CGFloat = GraphicalTheme.radiusXS
    static let shoulderRadius = tabCornerRadius + tabGap
    static let horizontalPadding = BoardDarkSurfaceStyle.columnCornerRadius + shoulderRadius
    /// The browser's tab in the strip's bounds, beside the agents' tab ids.
    static let browserTabID = "browser-tab"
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
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The pane divider's x while the browser shows beside the chat; the
    /// browser's controls tab then runs from it to the panel's end (user,
    /// 2026-12-19).
    @State private var rightPane: AgentRightPane?
    /// The Browser | Terminal toggle's width, which sizes the tab with the
    /// terminal on the right.
    @State private var toggleWidth = AgentBrowserTabLayout.toggleWidth
    /// How far the agent tabs and "+" reach, so the browser's tab never
    /// runs into them.
    @State private var agentTabsWidth: CGFloat = 0
    /// The tab outlines last drawn, which hold their place while the strip
    /// leaves.
    @State private var drawnTabs: DrawnTabs?
    /// The strip has been up a moment, so its outlines slide between tabs.
    /// Before that the first tab rises where it sits.
    @State private var stripSettled = false

    private struct DrawnTabs: Equatable {
        var tab: CGRect
        var browser: CGRect?
    }

    private var contentTop: CGFloat {
        tabs.isEmpty ? 0 : WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
    }

    var body: some View {
        VStack(spacing: 0) {
            if !tabs.isEmpty {
                HStack(spacing: WorkspaceTerminalLayout.tabGap) {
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
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { agentTabsWidth = $0 }
                    Spacer(minLength: 0)
                }
                .overlay {
                    if let rightPane {
                        GeometryReader { strip in
                            // From the divider, clear of the agent tabs and
                            // both tabs' shoulders, to the panel's end; with
                            // the terminal on the right, just the toggle at
                            // the end (user, 2026-12-20).
                            let end = strip.size.width + WorkspaceTerminalLayout.horizontalPadding
                            let x = max(rightPane.dividerX - WorkspaceTerminalLayout.horizontalPadding,
                                        agentTabsWidth + 2 * WorkspaceTerminalLayout.shoulderRadius)
                            let width = rightPane.showsTerminal
                                ? min(end - x, AgentBrowserTabLayout.compactWidth(toggleWidth: toggleWidth))
                                : end - x
                            AgentBrowserTab(width: width, pane: rightPane, toggleWidth: $toggleWidth)
                                .frame(width: width)
                                .anchorPreference(key: TerminalTabBounds.self, value: .bounds) {
                                    [WorkspaceTerminalLayout.browserTabID: $0]
                                }
                                .offset(x: end - width)
                                .animation(RelayMotion.change(reduceMotion: reduceMotion), value: rightPane.showsTerminal)
                        }
                    }
                }
                .frame(height: WorkspaceTerminalLayout.tabHeight)
                .padding(.horizontal, WorkspaceTerminalLayout.horizontalPadding)
                .padding(.bottom, WorkspaceTerminalLayout.tabGap)
                // The tab rises first, then its name and controls fade in on it.
                .transition(.asymmetric(insertion: .opacity.animation(RelayMotion.replacingEnter),
                                        removal: .opacity.animation(RelayMotion.exit)))
            }
            content()
        }
        .backgroundPreferenceValue(TerminalTabBounds.self) { anchors in
            GeometryReader { proxy in
                let shown = tabs.isEmpty ? nil : DrawnTabs(
                    tab: selectedID.flatMap { anchors[$0] }.map { proxy[$0] } ?? .zero,
                    browser: anchors[WorkspaceTerminalLayout.browserTabID].map { proxy[$0] }
                )
                let frame = (shown ?? drawnTabs)?.tab ?? .zero
                let browserTab = (shown ?? drawnTabs)?.browser
                let outline = WorkspaceTerminalOutline(tabFrame: frame, contentTop: contentTop, trailingTabFrame: browserTab,
                                                       slides: stripSettled)
                outline
                    .fill(BoardDarkSurfaceStyle.panelFill)
                    .overlay {
                        outline.gradientStroke(BoardDarkSurfaceStyle.glassRim)
                    }
                    .background {
                        PanelGlassUnderlay().clipShape(outline)
                    }
                    .animation(reduceMotion ? nil : RelayMotion.change, value: frame)
                    .animation(reduceMotion ? nil : RelayMotion.change, value: rightPane?.showsTerminal)
                    .animation(reduceMotion ? nil : RelayMotion.change, value: contentTop)
                    .onChange(of: shown) { _, shown in if let shown { drawnTabs = shown } }
            }
            .allowsHitTesting(false)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: tabs.map(\.id))
        .onPreferenceChange(AgentBrowserDividerX.self) { rightPane = $0 }
        .task(id: tabs.isEmpty) {
            stripSettled = false
            guard !tabs.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2 * RelayMotion.changeDuration))
            if !Task.isCancelled { stripSettled = true }
        }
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
    /// How far the panel's top sits under the strip; it grows from 0 as the
    /// first tab rises out of the panel, and falls back when the last leaves.
    var contentTop: CGFloat
    /// The browser's tab, which also rises out of the panel; it runs to the
    /// panel's end, so its top right corner is the panel's (user,
    /// 2026-12-19). It grows and shrinks with the Browser | Terminal toggle
    /// (user, 2026-12-20); a drag of the divider moves it once, on release.
    var trailingTabFrame: CGRect? = nil
    /// False while the strip rises or falls: only `contentTop` animates.
    var slides = true

    typealias Span = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<Span, Span>> {
        get {
            AnimatablePair(contentTop, AnimatablePair(
                Span(tabFrame.minX, tabFrame.width),
                Span(trailingTabFrame?.minX ?? 0, trailingTabFrame?.width ?? 0)
            ))
        }
        set {
            contentTop = newValue.first
            guard slides else { return }
            tabFrame.origin.x = newValue.second.first.first
            tabFrame.size.width = newValue.second.first.second
            if var trailing = trailingTabFrame {
                trailing.origin.x = newValue.second.second.first
                trailing.size.width = newValue.second.second.second
                trailingTabFrame = trailing
            }
        }
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: 0.5, dy: 0.5)
        let top = bounds.minY + contentTop
        let radius = BoardDarkSurfaceStyle.columnCornerRadius - 0.5
        // Stroke centers sit half a point inside each surface. The concave
        // shoulder shares its center with the adjacent tab's convex corner.
        // Both shrink with a tab still rising, so its curves always fit its height.
        let risen = min(1, max(0, contentTop / (WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap)))
        let shoulder = (WorkspaceTerminalLayout.shoulderRadius + 0.5) * risen
        let cap = (WorkspaceTerminalLayout.tabCornerRadius - 0.5) * risen
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: top + radius))
        path.addArc(tangent1End: CGPoint(x: bounds.minX, y: top), tangent2End: CGPoint(x: bounds.minX + radius, y: top), radius: radius)
        var previousRight = -CGFloat.infinity
        var reachedEnd = false
        for frame in [tabFrame, trailingTabFrame ?? .zero].sorted(by: { $0.minX < $1.minX }) {
            // A tab that runs to the panel's end takes the panel's corner.
            let toEnd = frame.width > 0 && frame.maxX >= bounds.maxX
            // Each tab rises clear of the panel's corners and of the tab before it.
            let left = max(bounds.minX + radius + shoulder, frame.minX + 0.5, previousRight + 2 * shoulder)
            let right = toEnd ? bounds.maxX : min(bounds.maxX - radius - shoulder, frame.maxX - 0.5)
            guard contentTop > 0, right - left > cap * 2 else { continue }
            previousRight = right
            path.addLine(to: CGPoint(x: left - shoulder, y: top))
            path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left, y: top - shoulder), radius: shoulder)
            path.addLine(to: CGPoint(x: left, y: bounds.minY + cap))
            path.addArc(tangent1End: CGPoint(x: left, y: bounds.minY), tangent2End: CGPoint(x: left + cap, y: bounds.minY), radius: cap)
            path.addLine(to: CGPoint(x: right - cap, y: bounds.minY))
            path.addArc(tangent1End: CGPoint(x: right, y: bounds.minY), tangent2End: CGPoint(x: right, y: bounds.minY + cap), radius: cap)
            if toEnd {
                reachedEnd = true
                break
            }
            path.addLine(to: CGPoint(x: right, y: top - shoulder))
            path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right + shoulder, y: top), radius: shoulder)
        }
        if !reachedEnd {
            path.addLine(to: CGPoint(x: bounds.maxX - radius, y: top))
            path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: top), tangent2End: CGPoint(x: bounds.maxX, y: top + radius), radius: radius)
        }
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - radius))
        path.addArc(tangent1End: CGPoint(x: bounds.maxX, y: bounds.maxY), tangent2End: CGPoint(x: bounds.maxX - radius, y: bounds.maxY), radius: radius)
        path.addLine(to: CGPoint(x: bounds.minX + radius, y: bounds.maxY))
        path.addArc(tangent1End: CGPoint(x: bounds.minX, y: bounds.maxY), tangent2End: CGPoint(x: bounds.minX, y: bounds.maxY - radius), radius: radius)
        path.closeSubpath()
        return path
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
