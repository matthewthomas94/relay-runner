import AppKit
import SwiftUI

enum WorkspaceTab: String, CaseIterable, Identifiable, Equatable {
    case work
    case terminal
    case notes
    case history
    case systemSettings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .work: return "Workspace"
        case .notes: return "Notetaker"
        case .terminal: return "Terminal"
        case .history: return "History"
        case .systemSettings: return "Settings"
        }
    }

    var requiresKeyWindow: Bool {
        self == .notes || self == .terminal || self == .history || self == .systemSettings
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
        // History lists a project's archived tickets, so it only shows with the Workspace tab.
        if showsWorkTab { tabs.append(.history) }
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
    /// Lucide icons sit at 1em of the tab label.
    static let iconSize: CGFloat = AppTypography.definition(for: .menuTab).size
    static let systemFocusEffectDisabled = true
    static let activeTextOpacity: Double = 0.98
    static let selectedFillOpacity: Double = 0.08
    static let focusedFillOpacity: Double = 0.12
    static let textColor = GraphicalTheme.neutral10.opacity(activeTextOpacity)
    static let selectedFill = BoardDarkSurfaceStyle.cardActiveFill
}

/// The day, date and time at the strip's far end, where the menu bar's
/// clock sits, so they stay in view while the Workspace covers it.
struct WorkspaceMenuBarClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(Self.text(for: context.date))
                .font(AppTypography.font(.menuTab))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(WorkspaceNavigationStyle.textColor)
        }
        .frame(height: BoardSurfaceLayout.navigationHeight)
    }

    /// Written as the menu bar writes it, in the user's locale and 12- or
    /// 24-hour preference, without the locale's comma: "Sun 1 Nov  8:49 pm".
    static func text(for date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let day = formatter.string(from: date).replacingOccurrences(of: ",", with: "")
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return day + "  " + formatter.string(from: date)
    }
}

struct WorkspaceMenuBarStrip: View {
    @Bindable var workspace: WorkspaceViewModel
    let hasActiveSession: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionHighlight

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            if workspace.isDetached {
                WorkspaceWindowControls()
                    .frame(
                        width: WorkspaceWindowControlsView.metrics.size.width,
                        height: WorkspaceWindowControlsView.metrics.size.height
                    )
                    .padding(.trailing, WorkspaceWindowControlsView.metrics.trailingGap)
                    .transition(.relayElement)
            }
            RelaySwap(hasActiveSession) { hasActiveSession in
                Image(TrayIconAsset.name(hasActiveSession: hasActiveSession), bundle: RelayRunnerResources.bundle)
                    .renderingMode(.original)
                    .frame(
                        width: BoardSurfaceLayout.navigationHeight,
                        height: BoardSurfaceLayout.navigationHeight
                    )
            }
            .accessibilityLabel(hasActiveSession ? "Relay Runner session active" : "Relay Runner session inactive")

            HStack(spacing: GraphicalTheme.spaceXXS) {
                ForEach(workspace.availableTabs) { tab in
                    WorkspaceTabButton(
                        tab: tab,
                        selected: workspace.selectedTab == tab,
                        action: { workspace.select(tab) }
                    )
                    .background {
                        if workspace.selectedTab == tab {
                            // One highlight glides between tabs; Reduce Motion
                            // gives each tab its own id so it only crossfades.
                            RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                                .fill(WorkspaceNavigationStyle.selectedFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
                                        .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                                )
                                .matchedGeometryEffect(
                                    id: reduceMotion ? AnyHashable(tab.id) : AnyHashable("selection"),
                                    in: selectionHighlight
                                )
                        }
                    }
                    .transition(.relayElement)
                }
            }
            .padding(WorkspaceNavigationStyle.listPadding)
        }
        .frame(height: BoardSurfaceLayout.navigationHeight)
        // The window buttons bring their own title-bar inset from the edge.
        .padding(.leading, workspace.isDetached ? 0 : Self.dockedLeadingInset)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.availableTabs)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.selectedTab)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: workspace.isDetached)
        .onTapGesture { }
    }

    static let dockedLeadingInset: CGFloat = 20
}

/// RR-564: the red, yellow and green buttons of the detached Workspace,
/// leading its tab row. They are the window's own buttons, moved out of its
/// hidden title bar, so close, minimise and full screen behave as in any
/// Mac window.
struct WorkspaceWindowControls: NSViewRepresentable {
    func makeNSView(context: Context) -> WorkspaceWindowControlsView {
        WorkspaceWindowControlsView()
    }

    func updateNSView(_ nsView: WorkspaceWindowControlsView, context: Context) {
        nsView.adoptWindowButtons()
    }
}

final class WorkspaceWindowControlsView: NSView {
    /// A real title bar's button area. AppKit keeps laying its window
    /// buttons out at their title-bar offsets inside whatever view holds
    /// them, so this view takes the title bar's leading size and the tab row
    /// centres it, which centres the buttons with the tabs.
    struct Metrics {
        let size: CGSize
        let buttonSize: CGSize
        let pitch: CGFloat
        /// The tray icon keeps the gap the buttons keep from each other.
        var trailingGap: CGFloat { max(0, pitch - buttonSize.width) + 4 }
    }

    /// Read from a real titled window, so the buttons keep the system's
    /// size and spacing on every macOS release.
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
            pitch: minimize.frame.minX - close.frame.minX
        )
    }()

    private static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    private var trackingArea: NSTrackingArea?
    private var mouseInside = false
    private var observer: NSObjectProtocol?

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.metrics.size))
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override var intrinsicContentSize: NSSize {
        Self.metrics.size
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let window else { return }
        observer = NotificationCenter.default.addObserver(
            forName: BoardOverlayPanel.windowButtonsDidChange,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.adoptWindowButtons()
        }
        adoptWindowButtons()
    }

    /// Moves the window's buttons here, once its title bar has them.
    func adoptWindowButtons() {
        guard let window, window.styleMask.contains(.titled) else { return }
        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            if button.superview !== self {
                button.removeFromSuperview()
                addSubview(button)
            }
            button.isHidden = false
            button.alphaValue = 1
            if type == .closeButton {
                // The Workspace decides how a close hides it.
                button.target = window
                button.action = #selector(NSWindow.performClose(_:))
            }
        }
        // Buttons from an earlier detach that AppKit has since replaced.
        for case let button as NSButton in subviews
        where !Self.buttonTypes.contains(where: { window.standardWindowButton($0) === button }) {
            button.removeFromSuperview()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        setMouseInside(true)
    }

    override func mouseExited(with event: NSEvent) {
        setMouseInside(false)
    }

    /// AppKit asks a window button's superview whether the pointer is over
    /// the group, to draw the close, minimise and zoom symbols together.
    @objc func _mouseInGroup(_ button: NSButton) -> Bool {
        mouseInside
    }

    private func setMouseInside(_ inside: Bool) {
        guard mouseInside != inside else { return }
        mouseInside = inside
        subviews.forEach { $0.needsDisplay = true }
    }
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
    let action: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        icon: LucideIcon? = nil,
        selected: Bool = false,
        accessibilityLabel: String? = nil,
        help: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.selected = selected
        self.accessibilityLabel = accessibilityLabel ?? title
        self.help = help ?? ""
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
            // Hover fills the item with the skeleton loader's shimmering
            // dots. The selected fill is drawn by the strip so it can glide
            // between tabs.
            .background {
                FluxDotsBackground(
                    cornerRadius: WorkspaceNavigationStyle.cornerRadius,
                    style: .standard,
                    isVisible: isHovered && !selected
                )
            }
            .contentShape(
                RoundedRectangle(cornerRadius: WorkspaceNavigationStyle.cornerRadius, style: .continuous)
            )
            .animation(RelayMotion.hover, value: isHovered)
            .animation(RelayMotion.hover, value: isFocused)
            .animation(RelayMotion.change(reduceMotion: reduceMotion), value: selected)
        }
        .buttonStyle(.graphicalPress)
        .focusable()
        .focusEffectDisabled(WorkspaceNavigationStyle.systemFocusEffectDisabled)
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .notchHint(help)
    }
}
