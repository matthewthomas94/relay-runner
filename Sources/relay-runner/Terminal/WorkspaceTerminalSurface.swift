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
    /// RR-556: the selected agent's panel mode, switched from the raised
    /// GUI | TUI tab on the strip's far right.
    var mode: WorkspaceTerminalMode = .tui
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
                    WorkspaceModeTab(mode: mode, setMode: setMode)
                        .anchorPreference(key: TerminalTabBounds.self, value: .bounds) { [Self.modeTabID: $0] }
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
                let modeFrame = anchors[Self.modeTabID].map { proxy[$0] } ?? .zero
                let outline = WorkspaceTerminalOutline(tabFrame: frame, modeTabFrame: modeFrame, contentTop: contentTop)
                outline
                    .fill(BoardDarkSurfaceStyle.panelFill)
                    .overlay {
                        outline.stroke(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)
                    .background {
                        PanelGlassUnderlay().clipShape(outline)
                    }
                    .animation(reduceMotion ? nil : RelayMotion.change, value: frame)
            }
            .allowsHitTesting(false)
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: tabs.map(\.id))
    }

    /// The mode tab's key among the tab bounds; no context id has this form.
    private static var modeTabID: String { "workspace-terminal-mode-tab" }
}

private struct TerminalTabBounds: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

/// Rounded shoulders make a raised tab flow into the terminal. Interpolating
/// the selected agent tab's position and width gives the selection one
/// continuous, liquid contour. RR-556: the mode tab on the far right is raised
/// the same way and always; it follows its frame without interpolation, so
/// selecting an agent morphs only the agent tab.
struct WorkspaceTerminalOutline: Shape {
    var tabFrame: CGRect
    var modeTabFrame: CGRect = .zero
    let contentTop: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(tabFrame.minX, tabFrame.width) }
        set { tabFrame.origin.x = newValue.first; tabFrame.size.width = newValue.second }
    }

    /// A raised tab's left and right edges on the stroke's centre line.
    struct Raised: Equatable {
        var left: CGFloat
        var right: CGFloat
    }

    /// The tabs the outline rises into, left to right: each clamped inside the
    /// panel's corners, dropped when too narrow to round, and a tab that would
    /// run into the one before it gives way to it.
    static func raisedTabs(_ frames: [CGRect], in bounds: CGRect, contentTop: CGFloat) -> [Raised] {
        guard contentTop > 0 else { return [] }
        let radius = BoardDarkSurfaceStyle.columnCornerRadius - 0.5
        let shoulder = WorkspaceTerminalLayout.shoulderRadius + 0.5
        let cap = WorkspaceTerminalLayout.tabCornerRadius - 0.5
        var raised: [Raised] = []
        for frame in frames.sorted(by: { $0.minX < $1.minX }) {
            let left = max(bounds.minX + radius + shoulder, frame.minX + 0.5)
            let right = min(bounds.maxX - radius - shoulder, frame.maxX - 0.5)
            guard right - left > cap * 2 else { continue }
            if let previous = raised.last, left - previous.right < 2 { continue }
            raised.append(Raised(left: left, right: right))
        }
        return raised
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: 0.5, dy: 0.5)
        let top = bounds.minY + contentTop
        let radius = BoardDarkSurfaceStyle.columnCornerRadius - 0.5
        // Stroke centers sit half a point inside each surface. The concave
        // shoulder shares its center with the adjacent tab's convex corner.
        let shoulder = WorkspaceTerminalLayout.shoulderRadius + 0.5
        let cap = WorkspaceTerminalLayout.tabCornerRadius - 0.5
        let raised = Self.raisedTabs([tabFrame, modeTabFrame], in: bounds, contentTop: contentTop)
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: top + radius))
        path.addArc(tangent1End: CGPoint(x: bounds.minX, y: top), tangent2End: CGPoint(x: bounds.minX + radius, y: top), radius: radius)
        for (index, tab) in raised.enumerated() {
            // Two tabs closer than two shoulders share the gap between them.
            let before = index > 0 ? min(shoulder, (tab.left - raised[index - 1].right) / 2) : shoulder
            let after = index + 1 < raised.count ? min(shoulder, (raised[index + 1].left - tab.right) / 2) : shoulder
            path.addLine(to: CGPoint(x: tab.left - before, y: top))
            path.addArc(tangent1End: CGPoint(x: tab.left, y: top), tangent2End: CGPoint(x: tab.left, y: top - before), radius: before)
            path.addLine(to: CGPoint(x: tab.left, y: bounds.minY + cap))
            path.addArc(tangent1End: CGPoint(x: tab.left, y: bounds.minY), tangent2End: CGPoint(x: tab.left + cap, y: bounds.minY), radius: cap)
            path.addLine(to: CGPoint(x: tab.right - cap, y: bounds.minY))
            path.addArc(tangent1End: CGPoint(x: tab.right, y: bounds.minY), tangent2End: CGPoint(x: tab.right, y: bounds.minY + cap), radius: cap)
            path.addLine(to: CGPoint(x: tab.right, y: top - after))
            path.addArc(tangent1End: CGPoint(x: tab.right, y: top), tangent2End: CGPoint(x: tab.right + after, y: top), radius: after)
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

/// RR-556: the always-raised tab on the strip's far right. Its surface is the
/// panel's own outline, like the selected agent tab's; inside, GUI | TUI
/// switches the selected agent's panel between the chat and the terminal.
private struct WorkspaceModeTab: View {
    let mode: WorkspaceTerminalMode
    let setMode: (WorkspaceTerminalMode) -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceTerminalMode.allCases, id: \.self) { option in
                WorkspaceModeSegment(option: option, selected: option == mode, selection: selection) {
                    setMode(option)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: WorkspaceTerminalLayout.tabHeight)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Panel mode")
    }
}

private struct WorkspaceModeSegment: View {
    let option: WorkspaceTerminalMode
    let selected: Bool
    let selection: Namespace.ID
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(option.title)
                .font(AppTypography.font(.menuTab))
                .lineLimit(1)
                .foregroundStyle(selected ? ProgramBoardStyle.primaryText : ProgramBoardStyle.secondaryText)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(BoardDarkSurfaceStyle.cardActiveFill)
                            .matchedGeometryEffect(id: "selection", in: selection)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(BoardDarkSurfaceStyle.tabActionHoverFill)
                            .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint(selected ? "\(option.accessibilityName) showing" : "Show the \(option.accessibilityName.lowercased()) (⌘J)")
        .accessibilityLabel(option.accessibilityName)
        .accessibilityHint("Show the selected agent's \(option.accessibilityName.lowercased()). Command-J switches.")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct WorkspaceSessionTab: View {
    let tab: AppState.PMTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var isHovered = false
    @State private var closeHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .notchHint(tab.isLive ? (selected ? "\(tab.name) active" : "Make \(tab.name) active") : "Start \(tab.name)")
            .accessibilityLabel(tab.isLive ? (tab.needsAttention ? "\(tab.name), needs attention" : tab.name)
                                : "\(tab.name), off")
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
        .opacity(isAvailable ? 1 : 0.45)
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
