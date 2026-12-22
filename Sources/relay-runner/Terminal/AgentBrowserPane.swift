import AppKit
import SwiftUI
import WebKit

/// The Agents page's browser (user, 2026-12-15): beside the chat in place of
/// the terminal, for artifacts, links and pages an agent made. Each agent has
/// its own (user, 2026-12-20), made the first time its pane shows, so a page
/// stays with its agent across tabs and switches. All keep the default
/// website data store, so a sign-in lasts.
///
/// RR-651: with no page, the pane shows its agent's orb. In the web view's
/// history the orb is `about:blank`: the first entry when nothing is
/// restored, and the entry a cleared address adds, so back and forward
/// treat it as the starting page.
@MainActor
@Observable
final class AgentBrowser: NSObject {
    nonisolated static let lastURLKey = "agentBrowserLastURL"
    private static var browsers: [SessionAgent: AgentBrowser] = [:]

    /// `agent`'s browser, made on first use; its web view waits until its pane shows.
    static func of(_ agent: SessionAgent) -> AgentBrowser {
        if let browser = browsers[agent] { return browser }
        let browser = AgentBrowser(lastURLKey: pageKey(agent))
        browsers[agent] = browser
        return browser
    }

    /// Where `agent`'s last page is kept for the next launch.
    nonisolated static func pageKey(_ agent: SessionAgent) -> String { "\(lastURLKey).\(agent.slug)" }
    /// RR-651: the history entry that stands for the agent's orb.
    nonisolated static let agentPage = URL(string: "about:blank")!

    private(set) var url: URL?
    private(set) var title = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lastURLKey: String

    init(defaults: UserDefaults = .standard, lastURLKey: String = AgentBrowser.lastURLKey) {
        self.defaults = defaults
        self.lastURLKey = lastURLKey
        super.init()
    }

    /// Made on first use, so the app pays for WebKit only once the pane shows.
    @ObservationIgnored lazy var webView: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.allowsBackForwardNavigationGestures = true
        view.uiDelegate = self
        view.underPageBackgroundColor = GraphicalTheme.neutral1NSColor
        observations = [
            view.observe(\.url) { [weak self] view, _ in MainActor.assumeIsolated { self?.sync(view) } },
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.sync(view) } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.sync(view) } },
            view.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.sync(view) } },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.sync(view) } },
        ]
        // RR-651: a page open before stays; otherwise the orb is the first
        // entry, so back from the first page returns to it. A page being
        // opened skips the restore: WebKit keeps a file it is still
        // loading over a web address loaded straight after it.
        let restored = openingPage ? nil : defaults.string(forKey: lastURLKey).flatMap(URL.init(string:))
        load(restored ?? Self.agentPage, in: view)
        return view
    }()

    /// `open` is making the web view for its page.
    @ObservationIgnored private var openingPage = false

    /// Web pages and HTML files open here; anything else is the system's.
    nonisolated static func opensHere(_ url: URL) -> Bool {
        if url.isFileURL { return ["html", "htm"].contains(url.pathExtension.lowercased()) }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// RR-651: whether the pane shows the agent's orb: no page has opened,
    /// or the history is on the orb's entry.
    var showsAgent: Bool { Self.showsAgent(url) }

    nonisolated static func showsAgent(_ url: URL?) -> Bool {
        guard let url else { return true }
        return url == agentPage
    }

    /// What the address field reads: a web address as typed, a file by path,
    /// and nothing while the orb shows.
    var address: String { Self.address(url) }

    nonisolated static func address(_ url: URL?) -> String {
        guard let url, !showsAgent(url) else { return "" }
        return url.isFileURL ? url.path : url.absoluteString
    }

    func open(_ url: URL) {
        openingPage = true
        let view = webView
        openingPage = false
        load(url, in: view)
    }

    /// Typed text: an address, with https added when it has no scheme, or a
    /// file path. RR-651: an empty address brings the agent back.
    func open(typed text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return showAgent() }
        guard let url = Self.url(typed: trimmed) else { return }
        open(url)
    }

    /// RR-651: the orb in place of the page, as a new history entry, so back
    /// returns to the page. The page itself unloads.
    func showAgent() {
        guard !showsAgent else { return }
        open(Self.agentPage)
    }

    nonisolated static func url(typed text: String) -> URL? {
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
        }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) {
            return url
        }
        guard !text.contains(" ") else { return nil }
        return URL(string: "https://" + text)
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() {
        if isLoading { webView.stopLoading() } else { webView.reload() }
    }

    func openInDefaultBrowser() {
        guard let url, !showsAgent else { return }
        NSWorkspace.shared.open(url)
    }

    private func load(_ url: URL, in view: WKWebView) {
        if url.isFileURL {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            view.load(URLRequest(url: url))
        }
    }

    private func sync(_ view: WKWebView) {
        url = view.url
        title = view.title ?? ""
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
        isLoading = view.isLoading
        // RR-651: only a page is restored; the orb is where a launch starts.
        if Self.showsAgent(view.url) {
            if view.url != nil { defaults.removeObject(forKey: lastURLKey) }
        } else if let url = view.url {
            defaults.set(url.absoluteString, forKey: lastURLKey)
        }
    }
}

extension AgentBrowser: WKUIDelegate {
    /// A link that asks for a new window opens in the pane instead.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }
}

/// The browser tab's measures (RR-650). The controls sit in a raised tab in
/// the agent tab strip, from the pane divider to the panel's end, so the page
/// takes the whole pane. The address fills the tab and goes before any
/// button does. Since 2026-12-20 (user) the controls are a size smaller and
/// the Browser | Terminal toggle ends the bar.
enum AgentBrowserTabLayout {
    /// The page's rounded frame, as before the tab.
    static let pageCornerRadius: CGFloat = 12
    static let buttonSize: CGFloat = 24
    static let iconSize: CGFloat = 12
    static let controlCornerRadius: CGFloat = 6
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 6
    static let minAddressWidth: CGFloat = 96
    /// Room the toggle takes until it has been measured.
    static let toggleWidth: CGFloat = 140
    /// Back, forward, reload, open-in-browser and the toggle, inside the tab's padding.
    static func buttonsWidth(toggleWidth: CGFloat = 0) -> CGFloat {
        2 * padding + 4 * buttonSize + 3 * spacing + (toggleWidth > 0 ? toggleWidth + 2 * spacing : 0)
    }

    /// Whether a tab this wide has room for the address beside the buttons.
    static func showsAddress(tabWidth: CGFloat, toggleWidth: CGFloat = 0) -> Bool {
        tabWidth - buttonsWidth(toggleWidth: toggleWidth) - spacing >= minAddressWidth
    }

    /// The tab with the terminal on the right: just the toggle.
    static func compactWidth(toggleWidth: CGFloat) -> CGFloat { toggleWidth + 2 * padding }
}

/// The pane: the page, or with no page the agent's live orb on black
/// (RR-651). Its controls are a raised tab in the agent tab strip over it
/// (user, 2026-12-19).
struct AgentBrowserPane: View {
    /// RR-651: the agent whose pane this is, and whose orb shows without a page.
    let agent: SessionAgent
    @Bindable var browser: AgentBrowser
    /// The agent's session is starting: it powers up here, over any page.
    var isStarting = false
    /// What it is doing and loading while it starts, under its orb.
    var startStatus: String?
    /// RR-651: what the agent is doing, read as its Settings card reads it.
    var orbActivity: (Date) -> ParticleFieldRenderer.OrbActivity = { _ in .standingBy }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `browser` is the agent's own unless one is given.
    init(browser: AgentBrowser? = nil, agent: SessionAgent, isStarting: Bool = false,
         startStatus: String? = nil,
         orbActivity: @escaping (Date) -> ParticleFieldRenderer.OrbActivity = { _ in .standingBy }) {
        self.agent = agent
        self.browser = browser ?? .of(agent)
        self.isStarting = isStarting
        self.startStatus = startStatus
        self.orbActivity = orbActivity
    }

    var body: some View {
        page
            .overlay {
                RoundedRectangle(cornerRadius: AgentBrowserTabLayout.pageCornerRadius)
                    .gradientStroke(BoardDarkSurfaceStyle.glassRim)
                    .allowsHitTesting(false)
            }
            .environment(\.colorScheme, .dark)
    }

    /// Just under the orb, which stays in the pane's centre throughout.
    private func startLine(_ status: String) -> some View {
        GeometryReader { proxy in
            AgentStartStatusLabel(status: status)
                .padding(.horizontal, 16)
                .frame(width: proxy.size.width)
                .padding(.top, proxy.size.height / 2 + ParticleFieldRenderer.OrbFit.pane.side(in: proxy.size) / 2 + 8)
        }
        .allowsHitTesting(false)
    }

    private var showsOrb: Bool { isStarting || browser.showsAgent }
    /// Making a web view holds the main thread, so while the agent starts it
    /// waits under the orb until the panel's entrance is over.
    @State private var entranceIsOver = false
    private static let entrance: Duration = .seconds(1)

    private var page: some View {
        ZStack {
            if !isStarting || entranceIsOver {
                AgentBrowserWebView(browser: browser)
                    .opacity(showsOrb ? 0 : 1)
                    .allowsHitTesting(!showsOrb)
            }
            if showsOrb {
                // RR-651: mounted only while it shows, so a page stops it;
                // the orb pauses itself in a hidden or covered window.
                ZStack {
                    Color.black
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        AgentBrowserOrb(agent: agent, activity: orbActivity(context.date), reduceMotion: reduceMotion)
                    }
                    .id(agent)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    if isStarting, let startStatus {
                        startLine(startStatus).transition(.relayReplacing(.text))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: isStarting)
        .task {
            try? await Task.sleep(for: Self.entrance)
            entranceIsOver = true
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AgentBrowserTabLayout.pageCornerRadius))
    }
}

/// What the right pane shows, for the tab in the strip above it: the
/// browser's bar from the divider, or with the terminal on the right just the
/// Browser | Terminal toggle at the panel's end (user, 2026-12-20).
struct AgentRightPane: Equatable {
    /// The agent whose panel shows; the tab drives its browser and toggle.
    var agent: SessionAgent = .puck
    /// The pane divider's x in the agent panel; the browser's bar rises from it.
    var dividerX: CGFloat
    /// The terminal, not the browser, is on the right.
    var showsTerminal: Bool
    /// The bar ends in the toggle: false while the terminal takes the chat's
    /// place and the browser is the only right pane.
    var toggles: Bool
    /// The agent waits on its terminal, which stays until that is answered.
    var terminalNeeded: Bool

    init?(_ arrangement: AgentPanelLayout.Arrangement, dividerX: CGFloat, terminalNeeded: Bool,
          agent: SessionAgent = .puck) {
        self.agent = agent
        switch arrangement {
        case .split(let mode):
            self.dividerX = dividerX
            showsTerminal = mode == .terminal
            toggles = true
            self.terminalNeeded = terminalNeeded
        case .terminalBeside:
            self.dividerX = dividerX
            showsTerminal = false
            toggles = false
            self.terminalNeeded = false
        case .chatOnly, .terminalOnly:
            return nil
        }
    }
}

/// The right pane in the agent panel; the tab in the strip follows it.
struct AgentBrowserDividerX: PreferenceKey {
    static let defaultValue: AgentRightPane? = nil

    static func reduce(value: inout AgentRightPane?, nextValue: () -> AgentRightPane?) {
        value = nextValue() ?? value
    }
}

/// Back, forward, reload, the address and open-in-browser: the browser's
/// raised tab in the agent tab strip, from the pane divider to the panel's
/// end, drawn as an agent's tab is (user, 2026-12-19). The address fills the
/// tab and goes before any button does. The Browser | Terminal toggle ends
/// it; with the terminal on the right the controls go and the tab is just
/// the toggle (user, 2026-12-20).
struct AgentBrowserTab: View {
    /// The agent whose panel shows; the bar drives its browser and its toggle.
    let agent: SessionAgent
    @Bindable var browser: AgentBrowser
    /// The tab's width, which the split divider sets.
    let width: CGFloat
    var pane: AgentRightPane?
    /// The toggle's measured width, for the strip to size the tab.
    var toggleWidth: Binding<CGFloat>? = nil
    @State private var typed = ""
    @FocusState private var addressFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(width: CGFloat, pane: AgentRightPane, toggleWidth: Binding<CGFloat>? = nil) {
        agent = pane.agent
        browser = .of(pane.agent)
        self.width = width
        self.pane = pane
        self.toggleWidth = toggleWidth
    }

    private var showsControls: Bool { !(pane?.showsTerminal ?? false) }
    private var measuredToggle: CGFloat {
        pane?.toggles == true ? (toggleWidth?.wrappedValue ?? AgentBrowserTabLayout.toggleWidth) : 0
    }

    var body: some View {
        HStack(spacing: AgentBrowserTabLayout.spacing) {
            if showsControls {
                controls
                    .transition(.opacity)
            } else {
                Spacer(minLength: 0)
            }
            if let pane, pane.toggles {
                AgentPaneToggle(
                    showsTerminal: pane.showsTerminal,
                    browserUnavailableReason: pane.terminalNeeded ? "\(agent.name) is waiting on its terminal" : nil
                ) { AgentPaneChoices.shared.choose(agent, terminal: $0) }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { toggleWidth?.wrappedValue = $0 }
                .padding(.leading, showsControls ? AgentBrowserTabLayout.spacing * 2 : 0)
            }
        }
        .padding(.horizontal, AgentBrowserTabLayout.padding)
        .frame(width: width, height: WorkspaceTerminalLayout.tabHeight)
        .clipped()
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: showsControls)
        .onAppear { typed = browser.address }
        .onChange(of: agent) { _, _ in
            addressFocused = false
            typed = browser.address
        }
        .onChange(of: browser.url) { _, _ in
            if !addressFocused { typed = browser.address }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser")
    }

    @ViewBuilder private var controls: some View {
        AgentBrowserButton(icon: .arrowRight, mirrored: true, hint: "Back", enabled: browser.canGoBack) { browser.goBack() }
        AgentBrowserButton(icon: .arrowRight, hint: "Forward", enabled: browser.canGoForward) { browser.goForward() }
        AgentBrowserButton(icon: browser.isLoading ? .x : .rotateCw,
                           hint: browser.isLoading ? "Stop loading" : "Reload",
                           enabled: !browser.showsAgent) { browser.reload() }
        if AgentBrowserTabLayout.showsAddress(tabWidth: width, toggleWidth: measuredToggle) {
            TextField("Address or file path", text: $typed)
                .textFieldStyle(.plain)
                .font(AppTypography.font(.menuTab, size: 12))
                .foregroundStyle(ProgramBoardStyle.primaryText)
                .focused($addressFocused)
                .onSubmit {
                    browser.open(typed: typed)
                    addressFocused = false
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .frame(height: AgentBrowserTabLayout.buttonSize)
                .background(BoardDarkSurfaceBackground(cornerRadius: AgentBrowserTabLayout.controlCornerRadius,
                                                       fill: BoardDarkSurfaceStyle.contentFill))
                .accessibilityLabel("Address")
        } else {
            Spacer(minLength: 0)
        }
        AgentBrowserButton(icon: .externalLink, hint: "Open in browser", enabled: !browser.showsAgent) {
            browser.openInDefaultBrowser()
        }
    }
}

/// Browser | Terminal at the end of the browser bar (user, 2026-12-20), in
/// the Figma frames' glass: a neutral-2 track and a neutral-4 selection that
/// glides between the two.
struct AgentPaneToggle: View {
    let showsTerminal: Bool
    /// Why Browser cannot be picked now, such as the agent waiting on its terminal.
    var browserUnavailableReason: String?
    let choose: (Bool) -> Void
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let trackFill = GraphicalTheme.neutral2.opacity(0.6)
    static let selectedFill = GraphicalTheme.neutral4.opacity(0.9)
    static let trackRadius: CGFloat = 8
    static let segmentRadius: CGFloat = 6
    static let inset: CGFloat = 2

    var body: some View {
        HStack(spacing: Self.inset) {
            segment("Browser", selected: !showsTerminal, unavailable: browserUnavailableReason) { choose(false) }
            segment("Terminal", selected: showsTerminal, unavailable: nil) { choose(true) }
        }
        .padding(Self.inset)
        .background(RoundedRectangle(cornerRadius: Self.trackRadius, style: .continuous).fill(Self.trackFill))
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: showsTerminal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Right pane")
    }

    private func segment(_ title: String, selected: Bool, unavailable: String?, action: @escaping () -> Void) -> some View {
        AgentPaneToggleSegment(title: title, selected: selected, enabled: unavailable == nil,
                               hint: unavailable ?? (selected ? title : "Show the \(title.lowercased())"),
                               action: action)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: Self.segmentRadius, style: .continuous)
                        .fill(Self.selectedFill)
                        .matchedGeometryEffect(id: reduceMotion ? AnyHashable(title) : AnyHashable("selection"),
                                               in: selection)
                }
            }
    }
}

private struct AgentPaneToggleSegment: View {
    let title: String
    let selected: Bool
    let enabled: Bool
    let hint: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTypography.font(.menuTab, size: 12))
                .foregroundStyle(selected || (isHovered && enabled)
                                 ? ProgramBoardStyle.primaryText : ProgramBoardStyle.primaryText.opacity(0.6))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background {
                    // Hover lifts an unselected segment a step, as the agent tabs do.
                    RoundedRectangle(cornerRadius: AgentPaneToggle.segmentRadius, style: .continuous)
                        .fill(BoardDarkSurfaceStyle.tabActionHoverFill)
                        .opacity(isHovered && enabled && !selected ? 1 : 0)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!enabled || selected)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint(hint)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A control in the browser tab, drawn as the agent tab's close button.
private struct AgentBrowserButton: View {
    let icon: LucideIcon
    /// Back is the forward arrow turned round; the icon set has no left arrow.
    var mirrored = false
    let hint: String
    let enabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            LucideImage(icon, size: AgentBrowserTabLayout.iconSize)
                .scaleEffect(x: mirrored ? -1 : 1)
                .frame(width: AgentBrowserTabLayout.buttonSize, height: AgentBrowserTabLayout.buttonSize)
                .background(isHovered && enabled ? BoardDarkSurfaceStyle.cardActiveFill : .clear,
                            in: RoundedRectangle(cornerRadius: AgentBrowserTabLayout.controlCornerRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.graphicalPress)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .animation(RelayMotion.hover, value: isHovered)
        .notchHint(hint)
        .accessibilityLabel(hint)
    }
}

/// RR-651: the agent's card orb, large: the same renderer, cues and cursor
/// tracking, fitted as the draft's large orb.
struct AgentBrowserOrb: NSViewRepresentable {
    let agent: SessionAgent
    let activity: ParticleFieldRenderer.OrbActivity
    let reduceMotion: Bool

    func makeNSView(context: Context) -> SettingsAgentParticleHostView {
        SettingsAgentParticleHostView(phase: Double(agent.order) * 2.3, fit: .pane, agent: agent, tracksCursor: true)
    }

    func updateNSView(_ nsView: SettingsAgentParticleHostView, context: Context) {
        nsView.update(theme: .idle, activity: activity, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ nsView: SettingsAgentParticleHostView, coordinator: ()) {
        nsView.stop()
    }
}

private struct AgentBrowserWebView: NSViewRepresentable {
    let browser: AgentBrowser

    func makeNSView(context: Context) -> WKWebView { browser.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
