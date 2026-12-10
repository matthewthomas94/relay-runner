import AppKit
import SwiftUI

enum WorkspaceTab: String, CaseIterable, Identifiable, Equatable {
    case work
    case terminal
    case notes
    /// RR-627: two-voice audio digests of links, text and documents.
    case digests
    case systemSettings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .work: return "Workspace"
        case .notes: return "Notetaker"
        case .digests: return "Digests"
        case .terminal: return "Terminal"
        case .systemSettings: return "Settings"
        }
    }

    var requiresKeyWindow: Bool {
        self == .notes || self == .digests || self == .terminal || self == .systemSettings
    }

    func allowsEscapeDismissal(terminalHasFocus: Bool) -> Bool {
        self != .terminal || !terminalHasFocus
    }
}

@Observable
final class WorkspaceViewModel {
    var selectedTab: WorkspaceTab = .work
    var showsWorkTab = true
    var showsTerminalTab = true
    var showsSettingsTab = false
    var updater: RelayUpdaterController?
    var isGeneralContext = true
    var contextPath: String?
    /// RR-564: true while the Workspace is, or is about to become, a
    /// standard window: from the moment it opens until it has docked back
    /// under the notch. It fills the window and leads with window buttons.
    var isDetached = false
    /// True from a close until the Workspace next opens: the tabs leave
    /// before the window moves into the notch.
    var isClosing = false

    /// RR-622: the Workspace polls its context ten times a second, and
    /// Observation notifies on every assignment, so an unchanged context
    /// must not redraw the Workspace.
    func setContext(isGeneral: Bool, path: String?) {
        if isGeneralContext != isGeneral {
            isGeneralContext = isGeneral
        }
        if contextPath != path {
            contextPath = path
        }
    }

    var availableTabs: [WorkspaceTab] {
        WorkspaceViewModel.availableTabs(
            showsWorkTab: showsWorkTab,
            showsTerminalTab: showsTerminalTab,
            showsSettingsTab: showsSettingsTab
        )
    }

    func configure(
        showsWorkTab: Bool,
        showsTerminalTab: Bool,
        showsSettingsTab: Bool,
        initialTab: WorkspaceTab
    ) {
        self.showsWorkTab = showsWorkTab
        self.showsTerminalTab = showsTerminalTab
        self.showsSettingsTab = showsSettingsTab
        selectedTab = Self.normalized(
            initialTab,
            showsWorkTab: showsWorkTab,
            showsTerminalTab: showsTerminalTab,
            showsSettingsTab: showsSettingsTab
        )
    }

    func select(_ tab: WorkspaceTab) {
        selectedTab = Self.normalized(
            tab,
            showsWorkTab: showsWorkTab,
            showsTerminalTab: showsTerminalTab,
            showsSettingsTab: showsSettingsTab
        )
    }

    static func availableTabs(
        showsWorkTab: Bool,
        showsTerminalTab: Bool,
        showsSettingsTab: Bool
    ) -> [WorkspaceTab] {
        var tabs: [WorkspaceTab] = []
        if showsWorkTab { tabs.append(.work) }
        if showsTerminalTab { tabs.append(.terminal) }
        tabs.append(.notes)
        tabs.append(.digests)
        if showsSettingsTab { tabs.append(.systemSettings) }
        return tabs
    }

    static func normalized(
        _ tab: WorkspaceTab,
        showsWorkTab: Bool,
        showsTerminalTab: Bool,
        showsSettingsTab: Bool
    ) -> WorkspaceTab {
        let tabs = availableTabs(
            showsWorkTab: showsWorkTab,
            showsTerminalTab: showsTerminalTab,
            showsSettingsTab: showsSettingsTab
        )
        if tabs.contains(tab) { return tab }
        return tabs.first ?? .work
    }
}

enum TrayIconAsset {
    static func name(hasActiveSession: Bool) -> String {
        hasActiveSession ? "TrayIconActive" : "TrayIcon"
    }
}

/// The Workspace's page tabs: white triggers on no background, with the
/// Settings sidebar's neutral-4 pill behind the selected one. `listFill` is
/// the kit's neutral-3 list, still used by the Settings segmented control.
enum WorkspaceNavigationStyle {
    static let listPadding: CGFloat = GraphicalTheme.spaceXXS
    static let listFill = BoardDarkSurfaceStyle.cardFill
    static let controlHeight: CGFloat = BoardSurfaceLayout.navigationHeight - 2 * listPadding
    static let horizontalPadding: CGFloat = GraphicalTheme.spaceS
    static let verticalPadding: CGFloat = 4
    static let cornerRadius: CGFloat = GraphicalTheme.radiusS
    static let iconTextSpacing: CGFloat = 6
    /// Icons sit at 1em of the tab label.
    static let iconSize: CGFloat = AppTypography.definition(for: .menuTab).size
    static let systemFocusEffectDisabled = true
    static let activeTextOpacity: Double = 0.98
    static let selectedFillOpacity: Double = 0.08
    static let focusedFillOpacity: Double = 0.12
    static let textColor = GraphicalTheme.neutral10.opacity(activeTextOpacity)
    static let selectedFill = BoardDarkSurfaceStyle.cardActiveFill
}

struct WorkspaceMenuBarStrip: View {
    @Bindable var workspace: WorkspaceViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tabFrames: [WorkspaceTab: CGRect] = [:]

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            if workspace.isDetached {
                WorkspaceWindowControls()
                    .padding(.trailing, WorkspaceWindowControls.metrics.trailingGap)
                    .transition(.relayElement)
            }
            // Equal flexible space either side centres the tabs; when the
            // window is too narrow it collapses and the tabs sit right of
            // the window buttons.
            Spacer(minLength: 0)
            HStack(spacing: GraphicalTheme.spaceXXS) {
                ForEach(workspace.availableTabs) { tab in
                    WorkspaceTabButton(
                        tab: tab,
                        selected: workspace.selectedTab == tab,
                        action: { workspace.select(tab) }
                    )
                    // Selects on press, like a Mac segmented control, rather
                    // than waiting for the click to release.
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
                        if workspace.selectedTab != tab { workspace.select(tab) }
                    })
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: WorkspaceTabFramesKey.self,
                                value: [tab: proxy.frame(in: .named(Self.tabsSpace))]
                            )
                        }
                    }
                    .transition(.relayElement)
                }
            }
            // One highlight slides between the measured tabs, so it never
            // fades out of one tab and into another. Reduce Motion moves it
            // without sliding.
            .background(alignment: .topLeading) {
                if let frame = tabFrames[workspace.selectedTab] {
                    RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                        .fill(WorkspaceNavigationStyle.selectedFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                                .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                        )
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .animation(reduceMotion ? nil : WorkspaceTabMotion.highlight, value: frame)
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: Self.tabsSpace)
            .onPreferenceChange(WorkspaceTabFramesKey.self) { tabFrames = $0 }
            // Closing, the tabs leave before the window moves into the notch.
            .modifier(RelayMotionEffect(style: .element, hidden: workspace.isClosing))
            .animation(workspace.isClosing ? RelayMotion.exit : RelayMotion.enter, value: workspace.isClosing)
            .padding(WorkspaceNavigationStyle.listPadding)
            .onTapGesture { }
            Spacer(minLength: 0)
            if workspace.isDetached {
                // Mirrors the window buttons so the tabs centre in the window.
                Color.clear
                    .frame(width: WorkspaceWindowControls.metrics.size.width
                        + WorkspaceWindowControls.metrics.trailingGap, height: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: BoardSurfaceLayout.navigationHeight)
        // The window buttons sit as far from the left edge as from the top.
        .padding(.leading, workspace.isDetached
            ? WorkspaceWindowControls.metrics.leadingPadding
            : Self.dockedLeadingInset)
        .padding(.trailing, workspace.isDetached
            ? WorkspaceWindowControls.metrics.leadingPadding
            : Self.dockedLeadingInset)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.availableTabs)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.selectedTab)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.isDetached)
    }

    static let dockedLeadingInset: CGFloat = 20
    private static let tabsSpace = "workspaceTabs"
}

enum WorkspaceTabMotion {
    /// The selected-tab highlight's slide: the change spring, without bounce
    /// so it lands on the tab without overshooting.
    static let highlight = Animation.spring(duration: RelayMotion.changeDuration, bounce: 0)
    /// How long the tabs take to leave before the window docks.
    static let exitBeforeDock: TimeInterval = RelayMotion.exitDuration
}

private struct WorkspaceTabFramesKey: PreferenceKey {
    static let defaultValue: [WorkspaceTab: CGRect] = [:]
    static func reduce(value: inout [WorkspaceTab: CGRect], nextValue: () -> [WorkspaceTab: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// RR-564: the red, yellow and green buttons of the detached Workspace,
/// leading its tab row. Drawn here rather than borrowed from the hidden title
/// bar, so hover answers at once and they blur in and out of the notch with
/// the rest of the strip. They close, minimise and enter full screen like any
/// Mac window's buttons.
struct WorkspaceWindowControls: View {
    @State private var window = WorkspaceWindowReference()
    @State private var isHovering = false

    var body: some View {
        let metrics = Self.metrics
        HStack(spacing: max(0, metrics.pitch - metrics.buttonSize.width)) {
            WorkspaceWindowLight(kind: .close, size: metrics.buttonSize, showsGlyph: isHovering) {
                window.window?.performClose(nil)
            }
            WorkspaceWindowLight(kind: .minimize, size: metrics.buttonSize, showsGlyph: isHovering) {
                window.window?.miniaturize(nil)
            }
            WorkspaceWindowLight(kind: .fullScreen, size: metrics.buttonSize, showsGlyph: isHovering) {
                window.window?.toggleFullScreen(nil)
            }
        }
        .onHover { isHovering = $0 }
        .padding(.leading, metrics.buttonInset.x)
        .padding(.top, metrics.buttonInset.y)
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .topLeading)
        .background(WorkspaceWindowReader(reference: window))
    }

    /// A real title bar's button area, read from a titled window so the
    /// buttons keep the system's size and spacing on every macOS release.
    struct Metrics {
        let size: CGSize
        let buttonSize: CGSize
        let pitch: CGFloat
        /// The close button's offset from the area's left and top edges.
        var buttonInset = CGPoint(x: 9, y: 9)
        /// The strip's leading padding that puts the buttons as far from the
        /// window's left edge as they are from its top edge.
        var leadingPadding: CGFloat {
            let top = BoardSurfaceLayout.navigationTopPadding
                + (BoardSurfaceLayout.navigationHeight - size.height) / 2
                + buttonInset.y
            return max(0, top - buttonInset.x)
        }
        /// The tabs keep the gap the buttons keep from each other.
        var trailingGap: CGFloat { max(0, pitch - buttonSize.width) + 4 }
    }

    static let metrics: Metrics = {
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: mask, backing: .buffered, defer: true)
        guard let close = window.standardWindowButton(.closeButton),
              let zoom = window.standardWindowButton(.zoomButton),
              let minimize = window.standardWindowButton(.miniaturizeButton) else {
            return Metrics(size: CGSize(width: 69, height: 28), buttonSize: CGSize(width: 14, height: 14), pitch: 20)
        }
        let titlebarHeight = close.superview?.frame.height ?? (close.frame.minY * 2 + close.frame.height)
        return Metrics(
            size: CGSize(width: zoom.frame.maxX, height: titlebarHeight),
            buttonSize: close.frame.size,
            pitch: minimize.frame.minX - close.frame.minX,
            buttonInset: CGPoint(x: close.frame.minX, y: titlebarHeight - close.frame.maxY)
        )
    }()
}

private struct WorkspaceWindowLight: View {
    enum Kind {
        case close, minimize, fullScreen

        var fill: Color {
            switch self {
            case .close: Color(red: 1, green: 0.373, blue: 0.341)
            case .minimize: Color(red: 0.996, green: 0.737, blue: 0.180)
            case .fullScreen: Color(red: 0.157, green: 0.784, blue: 0.251)
            }
        }

        var icon: LucideIcon {
            switch self {
            case .close: .x
            case .minimize: .minus
            case .fullScreen: .maximize2
            }
        }

        var label: String {
            switch self {
            case .close: "Close"
            case .minimize: "Minimise"
            case .fullScreen: "Enter Full Screen"
            }
        }
    }

    let kind: Kind
    let size: CGSize
    let showsGlyph: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Rune draws inside a padded 24-unit box, so the glyphs match
            // the system's at these sizes.
            LucideImage(kind.icon, size: size.width * (kind == .fullScreen ? 0.55 : 0.8))
                .foregroundStyle(Color.black.opacity(0.55))
                .opacity(showsGlyph ? 1 : 0)
                .frame(width: size.width, height: size.height)
        }
        .buttonStyle(WorkspaceWindowLightStyle(fill: kind.fill))
        .accessibilityLabel(kind.label)
    }
}

private struct WorkspaceWindowLightStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(fill))
            .overlay(Circle().fill(Color.black.opacity(configuration.isPressed ? 0.2 : 0)))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
            .contentShape(Circle())
    }
}

/// Holds the window the controls act on.
private final class WorkspaceWindowReference {
    weak var window: NSWindow?
}

private struct WorkspaceWindowReader: NSViewRepresentable {
    let reference: WorkspaceWindowReference

    func makeNSView(context: Context) -> WorkspaceWindowReaderView {
        WorkspaceWindowReaderView(reference: reference)
    }

    func updateNSView(_ nsView: WorkspaceWindowReaderView, context: Context) {
        reference.window = nsView.window
    }
}

private final class WorkspaceWindowReaderView: NSView {
    let reference: WorkspaceWindowReference

    init(reference: WorkspaceWindowReference) {
        self.reference = reference
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reference.window = window
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// RR-564: the detached Workspace's top bar moves the window when dragged,
/// and a double-click zooms or minimises it as the user's Dock setting says.
struct WorkspaceWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WorkspaceWindowDragView {
        WorkspaceWindowDragView()
    }

    func updateNSView(_ nsView: WorkspaceWindowDragView, context: Context) {}
}

final class WorkspaceWindowDragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Only a detached window moves; docked, the click falls through.
        window?.styleMask.contains(.titled) == true ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
            return
        }
        window.performDrag(with: event)
    }
}

/// RR-583: whether a surface without the Workspace's tabs (onboarding) is,
/// or is about to become, a detached window.
@Observable
final class DetachedWindowChromeModel {
    var isDetached = false
}

/// RR-583: the detached Workspace's top bar for a surface without tabs: the
/// same window buttons, in the same place, over the same drag area.
struct DetachedWindowChrome: View {
    let model: DetachedWindowChromeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height = WorkspaceWindowPlacement.topBarHeight + BoardSurfaceLayout.navigationTopPadding

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.isDetached {
                WorkspaceWindowDragArea()
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.height)
                WorkspaceWindowControls()
                    .frame(height: BoardSurfaceLayout.navigationHeight)
                    .padding(.leading, WorkspaceWindowControls.metrics.leadingPadding)
                    .padding(.top, BoardSurfaceLayout.navigationTopPadding)
                    .transition(.relayElement)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: model.isDetached)
    }
}

/// "Update available" sits just before the clock at the strip's far end,
/// once Sparkle finds a newer release.
struct WorkspaceMenuBarUpdateButton: View {
    let updater: RelayUpdaterController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let updater, let version = updater.availableVersion {
                WorkspaceNavigationButton(
                    title: "Update available",
                    icon: .arrowDownToLine,
                    accessibilityLabel: "Update available, version \(version)",
                    help: "Download update",
                    usesDotHover: true,
                    action: { updater.checkForUpdates() }
                )
                .transition(.relayElement)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: updater?.availableVersion)
    }
}

private struct WorkspaceTabButton: View {
    let tab: WorkspaceTab
    let selected: Bool
    let action: () -> Void

    var body: some View {
        WorkspaceNavigationButton(
            title: tab.title,
            selected: selected,
            accessibilityLabel: "\(tab.title) tab",
            help: selected ? "" : "Open \(tab.title.lowercased()) tab",
            usesDotHover: true,
            action: action
        )
    }
}

struct WorkspaceNavigationButton: View {
    let title: String
    let icon: LucideIcon?
    let selected: Bool
    let accessibilityLabel: String
    let help: String
    let usesDotHover: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        icon: LucideIcon? = nil,
        selected: Bool = false,
        accessibilityLabel: String? = nil,
        help: String? = nil,
        usesDotHover: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.accessibilityLabel = accessibilityLabel ?? title
        self.help = help ?? ""
        self.usesDotHover = usesDotHover
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: WorkspaceNavigationStyle.iconTextSpacing) {
                if let icon {
                    RelaySwap(icon) { icon in
                        LucideImage(icon, size: WorkspaceNavigationStyle.iconSize)
                    }
                }
                // Start ↔ End session and note-taker titles swap in place.
                RelaySwap(title, style: .text, alignment: .leading) { title in
                    Text(title)
                        .font(AppTypography.font(.menuTab))
                        .lineLimit(1)
                }
            }
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: title)
            .foregroundStyle(WorkspaceNavigationStyle.textColor)
            .frame(height: WorkspaceNavigationStyle.controlHeight - 2 * WorkspaceNavigationStyle.verticalPadding)
            .padding(.horizontal, WorkspaceNavigationStyle.horizontalPadding)
            .padding(.vertical, WorkspaceNavigationStyle.verticalPadding)
            // Hover lifts the item to the active action fill (top tabs and update: dots). The selected
            // fill is drawn by the strip so it can glide between tabs.
            .background {
                if usesDotHover {
                    // The top tabs and "Update available" use the shimmering dots.
                    FluxDotsBackground(
                        cornerRadius: WorkspaceNavigationStyle.cornerRadius,
                        style: .standard,
                        isVisible: isHovered && !selected
                    )
                } else {
                    RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                        .fill(BoardDarkSurfaceStyle.cardActiveFill)
                        .opacity(isHovered && !selected ? 1 : 0)
                }
            }
            .contentShape(
                RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
            )
            .animation(reduceMotion ? nil : RelayMotion.hover, value: isHovered)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: selected)
        }
        .buttonStyle(.graphicalPress)
        .focusable()
        .focusEffectDisabled(WorkspaceNavigationStyle.systemFocusEffectDisabled)
        .keyboardFocusRing(
            RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
        )
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .notchHint(help)
    }
}
