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

/// The pane: back, forward, reload, the address, and the page.
struct AgentBrowserPane: View {
    @Bindable var browser: AgentBrowser = .shared
    @State private var typed = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                AgentBrowserButton(icon: .arrowRight, mirrored: true, hint: "Back", enabled: browser.canGoBack) { browser.goBack() }
                AgentBrowserButton(icon: .arrowRight, hint: "Forward", enabled: browser.canGoForward) { browser.goForward() }
                AgentBrowserButton(icon: browser.isLoading ? .x : .rotateCw,
                                   hint: browser.isLoading ? "Stop loading" : "Reload",
                                   enabled: browser.url != nil) { browser.reload() }
                TextField("Address or file path", text: $typed)
                    .textFieldStyle(.plain)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .focused($addressFocused)
                    .onSubmit {
                        browser.open(typed: typed)
                        addressFocused = false
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(BoardDarkSurfaceBackground(cornerRadius: 8, fill: BoardDarkSurfaceStyle.contentFill))
                    .accessibilityLabel("Address")
                AgentBrowserButton(icon: .externalLink, hint: "Open in browser", enabled: browser.url != nil) {
                    browser.openInDefaultBrowser()
                }
            }
            ZStack {
                AgentBrowserWebView(browser: browser)
                    .opacity(browser.url == nil ? 0 : 1)
                if browser.url == nil {
                    Text("Links you open in the chat show here.")
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(BoardDarkSurfaceStyle.glassRim, lineWidth: 1)
            }
        }
        .onAppear { typed = browser.address }
        .onChange(of: browser.url) { _, _ in
            if !addressFocused { typed = browser.address }
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct AgentBrowserButton: View {
    let icon: LucideIcon
    /// Back is the forward arrow turned round; the icon set has no left arrow.
    var mirrored = false
    let hint: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { LucideImage(icon, size: 14).scaleEffect(x: mirrored ? -1 : 1) }
            .buttonStyle(.secondaryIcon)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .notchHint(hint)
            .accessibilityLabel(hint)
    }
}

private struct AgentBrowserWebView: NSViewRepresentable {
    let browser: AgentBrowser

    func makeNSView(context: Context) -> WKWebView { browser.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
