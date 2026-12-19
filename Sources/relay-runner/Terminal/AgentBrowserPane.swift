import AppKit
import SwiftUI
import WebKit

/// The Agents page's browser (user, 2026-12-15): beside the chat in place of
/// the terminal, for artifacts, links and pages an agent made. One web view
/// serves every agent, so a page stays open across tabs and switches, and it
/// keeps the default website data store, so a sign-in lasts.
@MainActor
@Observable
final class AgentBrowser: NSObject {
    static let shared = AgentBrowser()
    static let lastURLKey = "agentBrowserLastURL"

    private(set) var url: URL?
    private(set) var title = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var defaults: UserDefaults = .standard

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
        if let last = defaults.string(forKey: Self.lastURLKey).flatMap(URL.init(string:)) {
            load(last, in: view)
        }
        return view
    }()

    /// Web pages and HTML files open here; anything else is the system's.
    nonisolated static func opensHere(_ url: URL) -> Bool {
        if url.isFileURL { return ["html", "htm"].contains(url.pathExtension.lowercased()) }
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// What the address field reads: a web address as typed, a file by path.
    var address: String {
        guard let url else { return "" }
        return url.isFileURL ? url.path : url.absoluteString
    }

    func open(_ url: URL) {
        load(url, in: webView)
    }

    /// Typed text: an address, with https added when it has no scheme, or a
    /// file path.
    func open(typed text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.url(typed: trimmed) else { return }
        open(url)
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
        guard let url else { return }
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
        if let url = view.url { defaults.set(url.absoluteString, forKey: Self.lastURLKey) }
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

/// The browser tab's measures (RR-650). The controls sit in a raised tab like
/// the agent name tabs, so the page takes the whole pane under it. The tab is
/// laid out from the pane's width, so it follows the split divider; the
/// address narrows first and goes before any button does.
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
    static var contentTop: CGFloat { WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap }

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

/// The pane: a raised tab holding back, forward, reload, the address and
/// open-in-browser, over the page, which fills the rest (RR-650).
struct AgentBrowserPane: View {
    @Bindable var browser: AgentBrowser = .shared
    @State private var typed = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            let addressWidth = AgentBrowserTabLayout.addressWidth(paneWidth: proxy.size.width)
            let tabFrame = CGRect(x: AgentBrowserTabLayout.sideInset, y: 0,
                                  width: AgentBrowserTabLayout.tabWidth(paneWidth: proxy.size.width),
                                  height: WorkspaceTerminalLayout.tabHeight)
            let outline = WorkspaceTerminalOutline(tabFrame: tabFrame, contentTop: AgentBrowserTabLayout.contentTop,
                                                   cornerRadius: AgentBrowserTabLayout.pageCornerRadius)
            VStack(alignment: .leading, spacing: 0) {
                controls(addressWidth: addressWidth)
                    .frame(width: tabFrame.width, height: tabFrame.height)
                    .padding(.leading, tabFrame.minX)
                    .padding(.bottom, WorkspaceTerminalLayout.tabGap)
                page
            }
            .overlay {
                // The tab and the page's frame share one outline, as an agent
                // tab and its panel do.
                outline.stroke(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { typed = browser.address }
        .onChange(of: browser.url) { _, _ in
            if !addressFocused { typed = browser.address }
        }
        .environment(\.colorScheme, .dark)
    }

    private func controls(addressWidth: CGFloat?) -> some View {
        HStack(spacing: AgentBrowserTabLayout.spacing) {
            AgentBrowserButton(icon: .arrowRight, mirrored: true, hint: "Back", enabled: browser.canGoBack) { browser.goBack() }
            AgentBrowserButton(icon: .arrowRight, hint: "Forward", enabled: browser.canGoForward) { browser.goForward() }
            AgentBrowserButton(icon: browser.isLoading ? .x : .rotateCw,
                               hint: browser.isLoading ? "Stop loading" : "Reload",
                               enabled: browser.url != nil) { browser.reload() }
            if let addressWidth {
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
                    .frame(width: addressWidth, height: AgentBrowserTabLayout.buttonSize)
                    .background(BoardDarkSurfaceBackground(cornerRadius: 8, fill: BoardDarkSurfaceStyle.contentFill))
                    .accessibilityLabel("Address")
            }
            AgentBrowserButton(icon: .externalLink, hint: "Open in browser", enabled: browser.url != nil) {
                browser.openInDefaultBrowser()
            }
        }
        .padding(.horizontal, AgentBrowserTabLayout.padding)
        .foregroundStyle(ProgramBoardStyle.primaryText)
    }

    private var page: some View {
        ZStack {
            AgentBrowserWebView(browser: browser)
                .opacity(browser.url == nil ? 0 : 1)
            if browser.url == nil {
                Text("Links you open in the chat show here.")
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(ProgramBoardStyle.mutedText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: AgentBrowserTabLayout.pageCornerRadius))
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

private struct AgentBrowserWebView: NSViewRepresentable {
    let browser: AgentBrowser

    func makeNSView(context: Context) -> WKWebView { browser.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
