import AppKit
import RelayRemoteProtocol
import SwiftUI

/// RR-617: the card under the notch that holds what an agent sent to copy (a
/// snippet, never spoken) and the web links in its replies. It stays until
/// the user closes it or a new card replaces it.
@MainActor
@Observable
final class NotchCardModel {
    struct Snippet: Equatable {
        let text: String
        let title: String?
        let language: String?
    }

    struct Card: Equatable, Identifiable {
        let id = UUID()
        /// The sending agent's name.
        var agent: String?
        var snippet: Snippet?
        var links: [URL]
    }

    /// One link card's state: nil while its preview is on its way.
    enum LinkState: Equatable {
        case plain
        case ready(title: String, site: String?, image: Data?)
    }

    private(set) var card: Card?
    private(set) var previews: [String: LinkState] = [:]
    var expanded = false
    private(set) var copied = false
    @ObservationIgnored private var copiedReset: DispatchWorkItem?

    func show(_ card: Card) {
        self.card = card
        expanded = false
        copied = false
    }

    /// Reply links join a snippet's card rather than replacing it, so a
    /// command not yet copied stays on screen.
    func addLinks(_ links: [URL]) {
        guard var card else { return }
        for link in links where !card.links.contains(link) { card.links.append(link) }
        card.links = Array(card.links.suffix(WebLinks.limit))
        self.card = card
    }

    func clear() {
        card = nil
        expanded = false
        copied = false
    }

    func setPreview(_ preview: LinkPreview) {
        previews[preview.url] = Self.state(preview)
    }

    static func state(_ preview: LinkPreview) -> LinkState {
        guard let title = preview.title else { return .plain }
        return .ready(title: title, site: preview.siteName, image: preview.image.flatMap { Data(base64Encoded: $0) })
    }

    /// Puts the snippet's exact text on the clipboard and shows "Copied" briefly.
    func copy() {
        guard let text = card?.snippet?.text else { return }
        NotchCardModel.copyToPasteboard(text)
        copied = true
        copiedReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.copied = false }
        copiedReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: reset)
    }

    nonisolated static func copyToPasteboard(_ text: String, pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

/// Shows `NotchCardModel`'s card in a panel under the notch.
@MainActor
final class NotchCardController {
    let model = NotchCardModel()
    private let previews: RelayLinkPreviews
    private var panel: NotchCardPanel?
    private var hosting: NSHostingView<NotchCardRoot>?
    private var contentSize = CGSize(width: NotchCardView.width, height: 120)

    init(previews: RelayLinkPreviews = .shared) {
        self.previews = previews
    }

    /// A snippet replaces whatever the card held.
    func showSnippet(_ snippet: RelayRemoteSnippet, agent: SessionAgent?) {
        let card = NotchCardModel.Card(
            agent: agent?.name,
            snippet: .init(text: snippet.text, title: snippet.title, language: snippet.language),
            links: WebLinks.find(in: snippet.text))
        model.show(card)
        loadPreviews(card.links)
        present()
    }

    /// The web links in an agent's reply. They join a snippet's card or
    /// replace a card of links; a reply without links changes nothing.
    func showReplyLinks(in text: String) {
        let links = WebLinks.find(in: text)
        guard !links.isEmpty else { return }
        if let card = model.card {
            if Set(links).isSubset(of: Set(card.links)) { return }
            if card.snippet != nil {
                model.addLinks(links)
            } else {
                model.show(.init(agent: nil, snippet: nil, links: links))
            }
        } else {
            model.show(.init(agent: nil, snippet: nil, links: links))
        }
        loadPreviews(links)
        present()
    }

    func dismiss() {
        guard let panel else { return model.clear() }
        RelayWindowMotion.dismiss(panel, origin: .top) { [weak self] in
            panel.orderOut(nil)
            self?.model.clear()
        }
    }

    private func loadPreviews(_ links: [URL]) {
        for link in links where model.previews[link.absoluteString] == nil {
            let key = link.absoluteString
            guard WebLinks.isPreviewable(link) else {
                // localhost, private addresses: a plain row, and no fetch.
                model.setPreview(LinkPreview(url: key))
                continue
            }
            Task { [previews, weak self] in
                let preview = await previews.preview(for: key)
                self?.model.setPreview(preview)
            }
        }
    }

    private func present() {
        let panel = self.panel ?? makePanel()
        place(panel)
        RelayWindowMotion.present(panel, makeKey: false, origin: .top)
    }

    private func makePanel() -> NotchCardPanel {
        let panel = NotchCardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let root = NotchCardRoot(model: model, close: { [weak self] in self?.dismiss() }) { [weak self] size in
            self?.resize(to: size)
        }
        let hosting = NSHostingView(rootView: root)
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    private func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        if let panel { place(panel) }
    }

    /// Centred under the notch (or the menu bar) of the display with the
    /// notch, else the main display, its top edge fixed as the card grows.
    private func place(_ panel: NSPanel) {
        guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }) ?? NSScreen.main else { return }
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        let size = CGSize(width: contentSize.width + NotchCardRoot.margin * 2,
                          height: contentSize.height + NotchCardRoot.margin * 2)
        let frame = CGRect(x: (screen.frame.midX - size.width / 2).rounded(), y: (top - size.height).rounded(),
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

final class NotchCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The panel's content: the card with room for its shadow, reporting its size.
struct NotchCardRoot: View {
    static let margin: CGFloat = 20
    let model: NotchCardModel
    let close: () -> Void
    let sized: (CGSize) -> Void

    var body: some View {
        ZStack {
            if let card = model.card {
                NotchCardView(card: card, previews: model.previews, expanded: model.expanded, copied: model.copied,
                              toggleExpanded: { model.expanded.toggle() }, copy: { model.copy() }, close: close,
                              open: { NSWorkspace.shared.open($0) })
                    .id(card.id)
                    .transition(.relayReplacing(.surface))
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sized($0) }
        .padding(Self.margin)
        .animation(RelayMotion.change, value: model.card?.id)
        .environment(\.colorScheme, .dark)
    }
}

/// The card itself: who sent it and its title, the snippet's first lines in
/// monospace with Copy, the full text once clicked, and a card per link.
struct NotchCardView: View {
    static let width: CGFloat = 440
    static let collapsedLines = 6
    static let expandedHeight: CGFloat = 320

    let card: NotchCardModel.Card
    let previews: [String: NotchCardModel.LinkState]
    let expanded: Bool
    let copied: Bool
    let toggleExpanded: () -> Void
    let copy: () -> Void
    let close: () -> Void
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GraphicalTheme.spaceS) {
            header
            if let snippet = card.snippet { snippetBlock(snippet) }
            ForEach(card.links, id: \.self) { link in
                NotchLinkCard(url: link, state: previews[link.absoluteString], open: open)
            }
        }
        .padding(GraphicalTheme.spaceM)
        .frame(width: Self.width, alignment: .leading)
        .background(BoardDarkSurfaceBackground(cornerRadius: GraphicalTheme.radiusM, floating: true)
            .graphicalShadow(.l))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(headerText)
    }

    private var headerText: String {
        let what = card.snippet.map { $0.title ?? "Snippet" } ?? (card.links.count == 1 ? "Link" : "Links")
        return [card.agent, what].compactMap { $0 }.joined(separator: " · ")
    }

    private var header: some View {
        HStack(spacing: GraphicalTheme.spaceXS) {
            LucideImage(card.snippet == nil ? .link : .copy, size: 14)
                .foregroundStyle(GraphicalTheme.neutral7)
            Text(headerText)
                .font(AppTypography.font(.label))
                .foregroundStyle(GraphicalTheme.neutral9)
                .lineLimit(1)
                .truncationMode(.tail)
            if let language = card.snippet?.language {
                Text(language)
                    .font(AppTypography.font(.metadata))
                    .foregroundStyle(GraphicalTheme.neutral7)
            }
            Spacer(minLength: GraphicalTheme.spaceXS)
            if card.snippet != nil {
                Button(action: copy) {
                    HStack(spacing: 6) {
                        RelaySwap(copied) { done in
                            LucideImage(done ? .check : .copy, size: 14)
                        }
                        RelaySwap(copied, style: .text) { done in
                            Text(done ? "Copied" : "Copy").font(AppTypography.font(.label))
                        }
                    }
                    .foregroundStyle(GraphicalTheme.neutral10)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(GraphicalTheme.neutral10.opacity(copied ? 0.16 : 0.1)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "Copied" : "Copy")
            }
            Button(action: close) {
                LucideImage(.x, size: 14)
                    .foregroundStyle(GraphicalTheme.neutral7)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .notchHint("Dismiss")
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private func snippetBlock(_ snippet: NotchCardModel.Snippet) -> some View {
        let preview = SnippetText.collapsed(snippet.text, lines: Self.collapsedLines)
        VStack(alignment: .leading, spacing: GraphicalTheme.spaceXS) {
            Group {
                if expanded {
                    ScrollView([.vertical, .horizontal]) {
                        code(snippet.text).textSelection(.enabled)
                    }
                    .frame(height: min(Self.expandedHeight, Self.height(of: snippet.text)))
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        code(preview.shown)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleExpanded)
                }
            }
            .padding(GraphicalTheme.spaceS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS).fill(GraphicalTheme.neutral1.opacity(0.55)))
            if preview.hidden > 0 || expanded {
                Button(action: toggleExpanded) {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show all · \(preview.hidden) more \(preview.hidden == 1 ? "line" : "lines")")
                            .font(AppTypography.font(.metadata))
                        LucideImage(.chevronDown, size: 12)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .foregroundStyle(GraphicalTheme.neutral7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .animation(RelayMotion.change, value: expanded)
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(GraphicalTheme.neutral10)
            .lineSpacing(3)
            .fixedSize(horizontal: true, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The full text's height in the 12 pt monospaced face, for the expanded view.
    static func height(of text: String) -> CGFloat {
        CGFloat(text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count) * 17 + 4
    }
}

/// A link's card: the preview image, the page title and the site, or a plain
/// row when there is no preview (yet, or ever). Clicking opens the link.
struct NotchLinkCard: View {
    let url: URL
    let state: NotchCardModel.LinkState?
    let open: (URL) -> Void

    var body: some View {
        Button { open(url) } label: {
            RelaySwap(Self.shape(state), alignment: .leading) { _ in content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: GraphicalTheme.radiusS).fill(GraphicalTheme.neutral3.opacity(0.7)))
                .clipShape(RoundedRectangle(cornerRadius: GraphicalTheme.radiusS))
                .contentShape(RoundedRectangle(cornerRadius: GraphicalTheme.radiusS))
        }
        .buttonStyle(.plain)
        .notchHint("Open link")
        .accessibilityLabel(Self.accessibilityLabel(url: url, state: state))
    }

    /// Changes only when the card's layout does.
    private static func shape(_ state: NotchCardModel.LinkState?) -> Int {
        if case .ready(_, _, let image) = state { return image == nil ? 1 : 2 }
        return 0
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .ready(let title, let site, let image):
            HStack(alignment: .top, spacing: GraphicalTheme.spaceS) {
                if let image, let picture = NSImage(data: image) {
                    Image(nsImage: picture)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AppTypography.font(.label))
                        .foregroundStyle(GraphicalTheme.neutral10)
                        .lineLimit(2)
                    Text(site ?? url.host ?? url.absoluteString)
                        .font(AppTypography.font(.metadata))
                        .foregroundStyle(GraphicalTheme.neutral7)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(GraphicalTheme.spaceXS)
        default:
            HStack(spacing: GraphicalTheme.spaceXS) {
                LucideImage(.link, size: 14).foregroundStyle(GraphicalTheme.neutral7)
                Text(url.absoluteString)
                    .font(AppTypography.font(.metadata))
                    .foregroundStyle(GraphicalTheme.neutral9)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                LucideImage(.externalLink, size: 12).foregroundStyle(GraphicalTheme.neutral7)
            }
            .padding(.horizontal, GraphicalTheme.spaceS)
            .padding(.vertical, 10)
        }
    }

    static func accessibilityLabel(url: URL, state: NotchCardModel.LinkState?) -> String {
        if case .ready(let title, let site, _) = state { return "\(title), \(site ?? url.host ?? "link")" }
        return url.absoluteString
    }
}
