import AppKit
import SwiftUI
import WebKit

/// The Agents page's browser (user, 2026-12-15): beside the chat in place of
/// the terminal, for artifacts, links and pages an agent made. One web view
/// serves every agent, so a page stays open across tabs and switches, and it
/// keeps the default website data store, so a sign-in lasts.
///
/// RR-651: with no page, the pane shows its agent's orb. In the web view's
/// history the orb is `about:blank`: the first entry when nothing is
/// restored, and the entry a cleared address adds, so back and forward
/// treat it as the starting page.
@MainActor
@Observable
final class AgentBrowser: NSObject {
    static let shared = AgentBrowser()
    static let lastURLKey = "agentBrowserLastURL"
    /// RR-651: the history entry that stands for the agent's orb.
    nonisolated static let agentPage = URL(string: "about:blank")!

    private(set) var url: URL?
    private(set) var title = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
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
        // entry, so back from the first page returns to it.
        load(defaults.string(forKey: Self.lastURLKey).flatMap(URL.init(string:)) ?? Self.agentPage, in: view)
        return view
    }()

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
        load(url, in: webView)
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
            if view.url != nil { defaults.removeObject(forKey: Self.lastURLKey) }
        } else if let url = view.url {
            defaults.set(url.absoluteString, forKey: Self.lastURLKey)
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
/// the agent tab strip, so the page takes the whole pane. The tab is laid out
/// from the pane's width, so it follows the split divider and stays over the
/// pane; the address narrows first and goes before any button does.
enum AgentBrowserTabLayout {
    /// The page's rounded frame, as before the tab.
    static let pageCornerRadius: CGFloat = 12
    /// The agent tab's close button: a 28-point square, 6 points inside the tab.
    static let buttonSize: CGFloat = 28
    static let spacing: CGFloat = 4
    static let padding: CGFloat = 6
    static let minAddressWidth: CGFloat = 96
    static let maxAddressWidth: CGFloat = 360
    /// The tab's distance from each side of the pane: clear of the page's
    /// corner and of the shoulder that flows the tab into it.
    static var sideInset: CGFloat { pageCornerRadius + WorkspaceTerminalLayout.shoulderRadius }
    /// Back, forward, reload and open-in-browser, inside the tab's padding.
    static var buttonsWidth: CGFloat { 2 * padding + 4 * buttonSize + 3 * spacing }

    /// The address field's width in a pane this wide, or nil when only the
    /// buttons fit.
    static func addressWidth(paneWidth: CGFloat) -> CGFloat? {
        let room = paneWidth - 2 * sideInset - buttonsWidth - spacing
        guard room >= minAddressWidth else { return nil }
        return min(room, maxAddressWidth)
    }

    static func tabWidth(paneWidth: CGFloat) -> CGFloat {
        buttonsWidth + (addressWidth(paneWidth: paneWidth).map { $0 + spacing } ?? 0)
    }
}

/// The pane: the page, or with no page the agent's live orb on black
/// (RR-651). Its controls are a raised tab in the agent tab strip over it
/// (user, 2026-12-19), so the pane reports its width for that tab.
struct AgentBrowserPane: View {
    @Bindable var browser: AgentBrowser = .shared
    /// RR-651: the agent whose pane this is, and whose orb shows without a page.
    let agent: SessionAgent
    /// RR-651: what the agent is doing, read as its Settings card reads it.
    var orbActivity: (Date) -> ParticleFieldRenderer.OrbActivity = { _ in .standingBy }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        page
            .overlay {
                RoundedRectangle(cornerRadius: AgentBrowserTabLayout.pageCornerRadius)
                    .stroke(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: AgentBrowserPaneWidth.self, value: proxy.size.width)
                }
            }
            .environment(\.colorScheme, .dark)
    }

    private var page: some View {
        ZStack {
            AgentBrowserWebView(browser: browser)
                .opacity(browser.showsAgent ? 0 : 1)
                .allowsHitTesting(!browser.showsAgent)
            if browser.showsAgent {
                // RR-651: mounted only while it shows, so a page stops it;
                // the orb pauses itself in a hidden or covered window.
                Color.black
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    AgentBrowserOrb(agent: agent, activity: orbActivity(context.date), reduceMotion: reduceMotion)
                }
                .id(agent)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AgentBrowserTabLayout.pageCornerRadius))
    }
}

/// The browser pane's width while it shows; nil while it does not, so the
/// tab strip shows the browser's tab only beside a browser.
struct AgentBrowserPaneWidth: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// The pane divider's x in the agent panel while the browser shows beside
/// the chat; the browser's tab in the strip rises from it.
struct AgentBrowserDividerX: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

/// Back, forward, reload, the address and open-in-browser: the browser's
/// raised tab in the agent tab strip, from the pane divider, drawn as an agent's tab is
/// (user, 2026-12-19). The address narrows first, with the pane's width and
/// when the strip is short of room, and goes before any button does.
struct AgentBrowserTab: View {
    @Bindable var browser: AgentBrowser = .shared
    /// The browser pane's width, which the split divider sets.
    let paneWidth: CGFloat
    @State private var typed = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        HStack(spacing: AgentBrowserTabLayout.spacing) {
            AgentBrowserButton(icon: .arrowRight, mirrored: true, hint: "Back", enabled: browser.canGoBack) { browser.goBack() }
            AgentBrowserButton(icon: .arrowRight, hint: "Forward", enabled: browser.canGoForward) { browser.goForward() }
            AgentBrowserButton(icon: browser.isLoading ? .x : .rotateCw,
                               hint: browser.isLoading ? "Stop loading" : "Reload",
                               enabled: !browser.showsAgent) { browser.reload() }
            if let addressWidth = AgentBrowserTabLayout.addressWidth(paneWidth: paneWidth) {
                TextField("Address or file path", text: $typed)
                    .textFieldStyle(.plain)
                    .font(AppTypography.font(.menuTab))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .focused($addressFocused)
                    .onSubmit {
                        browser.open(typed: typed)
                        addressFocused = false
                    }
                    .padding(.horizontal, 10)
                    .frame(minWidth: 0, idealWidth: addressWidth, maxWidth: addressWidth)
                    .frame(height: AgentBrowserTabLayout.buttonSize)
                    .background(BoardDarkSurfaceBackground(cornerRadius: 8, fill: BoardDarkSurfaceStyle.contentFill))
                    .accessibilityLabel("Address")
            }
            AgentBrowserButton(icon: .externalLink, hint: "Open in browser", enabled: !browser.showsAgent) {
                browser.openInDefaultBrowser()
            }
        }
        .padding(.horizontal, AgentBrowserTabLayout.padding)
        .frame(height: WorkspaceTerminalLayout.tabHeight)
        .foregroundStyle(ProgramBoardStyle.primaryText)
        .onAppear { typed = browser.address }
        .onChange(of: browser.url) { _, _ in
            if !addressFocused { typed = browser.address }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser")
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
            LucideImage(icon, size: 14)
                .scaleEffect(x: mirrored ? -1 : 1)
                .frame(width: AgentBrowserTabLayout.buttonSize, height: AgentBrowserTabLayout.buttonSize)
                .background(isHovered && enabled ? BoardDarkSurfaceStyle.cardActiveFill : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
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
