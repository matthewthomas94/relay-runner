import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import UIKit

/// RR-617: reads a received snippet's text from its file, once per file.
enum SnippetFiles {
    private static let cache = NSCache<NSString, NSString>()

    static func text(of item: ReceivedMedia?) -> String? {
        guard let item, item.header.kind == .snippet, item.phase == .ready, let url = item.fileURL else { return nil }
        if let cached = cache.object(forKey: url.path as NSString) { return cached as String }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        cache.setObject(text as NSString, forKey: url.path as NSString)
        return text
    }
}

extension EnvironmentValues {
    /// Debug sample screens open snippets expanded, for screenshots.
    @Entry var snippetsStartExpanded = false
}

/// RR-617: text an agent sent to copy, never spoken: its title and language,
/// the text in monospace that scrolls sideways for long lines, collapsed past
/// `collapsedLines` with Show all, and Copy, which puts the exact text on the
/// clipboard with a haptic and a brief "Copied". Links in it get cards.
struct SnippetBubble: View {
    let media: ChatMedia
    let title: String
    let meta: String
    /// RR-668: the text the Mac's chat has, for a snippet this phone has not
    /// received or no longer keeps.
    var copy: String?
    @Environment(\.mediaSource) private var source
    @Environment(\.snippetsStartExpanded) private var startExpanded
    @State private var expanded = false
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?

    static let collapsedLines = 12
    static let codeFont = Font.system(size: 13, design: .monospaced)

    private enum Shown: Equatable {
        case receiving, failed, gone
        case ready
    }

    var body: some View {
        let item = source.item(media.id)
        let text = source.text(media.id) ?? copy
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 10) {
                header(text: text)
                RelaySwap(Self.shown(item: item, text: text)) { state in
                    content(state, text: text, item: item)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FeedGlass())
            if let text { LinkCardList(text: text) }
            Text(meta)
                .relayTextStyle(.caption)
                .foregroundStyle(RelayColor.neutral7)
        }
        .padding(.trailing, 51)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if startExpanded { expanded = true } }
    }

    private static func shown(item: ReceivedMedia?, text: String?) -> Shown {
        if text != nil { return .ready }
        switch item?.phase {
        case .receiving?: return .receiving
        case .failed?: return .failed
        case .ready?, nil: return .gone
        }
    }

    private func header(text: String?) -> some View {
        HStack(spacing: 8) {
            Text(title.isEmpty ? "Snippet" : title)
                .relayTextStyle(.section)
                .foregroundStyle(RelayColor.neutral10)
                .lineLimit(1)
                .truncationMode(.tail)
            if let language = media.language {
                Text(language)
                    .relayTextStyle(.caption)
                    .foregroundStyle(RelayColor.neutral7)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(RelayColor.neutral5.opacity(0.5), in: Capsule())
            }
            Spacer(minLength: 8)
            if let text {
                Button {
                    copy(text)
                } label: {
                    HStack(spacing: 6) {
                        RelaySwap(copied) { done in
                            LucideImage(done ? .check : .copy, size: 14)
                        }
                        RelaySwap(copied) { done in
                            Text(done ? "Copied" : "Copy").relayTextStyle(.caption)
                        }
                    }
                    .foregroundStyle(RelayColor.neutral10)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .relayGlass(.control, cornerRadius: 16)
                    .contentShape(Capsule())
                }
                .buttonStyle(.relayPlain)
                .accessibilityLabel(copied ? "Copied" : "Copy")
                .accessibilityHint("Copies the exact text")
            }
        }
    }

    @ViewBuilder
    private func content(_ state: Shown, text: String?, item: ReceivedMedia?) -> some View {
        switch state {
        case .ready:
            let preview = SnippetText.collapsed(text ?? "", lines: Self.collapsedLines)
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: expanded ? (text ?? "") : preview.shown)
                        .font(Self.codeFont)
                        .foregroundStyle(RelayColor.neutral10)
                        .lineSpacing(3)
                        .fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RelayColor.neutral1.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: RelayMetrics.panelRadius - 6, style: .continuous))
                if preview.hidden > 0 {
                    Button {
                        withAnimation(RelayMotion.move) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(Self.toggleTitle(expanded: expanded, hidden: preview.hidden))
                                .relayTextStyle(.caption)
                            LucideImage(.chevronDown, size: 12)
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .foregroundStyle(RelayColor.neutral7)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.relayPlain)
                }
            }
        case .receiving:
            HStack(spacing: 8) {
                ProgressView(value: item?.progress ?? 0)
                    .progressViewStyle(.linear)
                    .tint(RelayColor.neutral7)
                    .frame(width: 80)
                Text("Receiving snippet").relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
            }
        case .failed:
            Button {
                source.retry(media.id)
            } label: {
                HStack(spacing: 6) {
                    LucideImage(.rotateCcw, size: 14)
                    Text("Couldn’t receive this snippet. Retry").relayTextStyle(.caption)
                }
                .foregroundStyle(RelayColor.neutral7)
            }
            .buttonStyle(.relayPlain)
        case .gone:
            Text("No longer on this phone.").relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
        }
    }

    static func toggleTitle(expanded: Bool, hidden: Int) -> String {
        expanded ? "Show less" : "Show all · \(hidden) more \(hidden == 1 ? "line" : "lines")"
    }

    private func copy(_ text: String) {
        Self.copy(text)
        RelayHaptics.tap()
        copied = true
        copiedReset?.cancel()
        copiedReset = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }

    /// The exact text, byte for byte, on the clipboard.
    static func copy(_ text: String, to pasteboard: UIPasteboard = .general) {
        pasteboard.string = text
    }
}

// MARK: - Link cards

/// How the chat reaches the session's link previews (RR-617).
struct LinkPreviewSource {
    var state: (String) -> LinkPreviewState? = { _ in nil }
    var imageURL: (CachedLinkPreview) -> URL? = { _ in nil }
    var request: (URL) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var linkPreviewSource = LinkPreviewSource()
}

/// The cards for the web links in a message, at most `WebLinks.limit`.
struct LinkCardList: View {
    let text: String
    @Environment(\.linkPreviewSource) private var source

    private static let found = NSCache<NSString, NSArray>()

    /// The links in `text`, found once per text.
    static func links(in text: String) -> [URL] {
        if let cached = found.object(forKey: text as NSString) as? [URL] { return cached }
        let links = WebLinks.find(in: text)
        found.setObject(links as NSArray, forKey: text as NSString)
        return links
    }

    var body: some View {
        let links = Self.links(in: text)
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(links, id: \.self) { link in
                    LinkCard(url: link, state: source.state(link.absoluteString),
                             imageURL: Self.image(source.state(link.absoluteString), source))
                        .onAppear { source.request(link) }
                }
            }
        }
    }

    private static func image(_ state: LinkPreviewState?, _ source: LinkPreviewSource) -> URL? {
        if case .ready(let preview)? = state { return source.imageURL(preview) }
        return nil
    }
}

/// RR-617: one link: the page's preview image, title and site once the Mac
/// has fetched them, else a plain row with the address. Tapping opens it.
struct LinkCard: View {
    let url: URL
    let state: LinkPreviewState?
    var imageURL: URL?
    @Environment(\.openURL) private var openURL

    static let width: CGFloat = 280

    private enum Shape: Equatable {
        case plain
        case card(image: Bool)
    }

    private var shape: Shape {
        if case .ready? = state { return .card(image: imageURL != nil) }
        return .plain
    }

    var body: some View {
        Button {
            openURL(url)
        } label: {
            RelaySwap(shape) { shape in
                switch shape {
                case .plain: plainRow
                case .card: card
                }
            }
        }
        .buttonStyle(.relayPlain)
        .accessibilityLabel(Self.accessibilityLabel(url: url, state: state))
        .accessibilityAddTraits(.isLink)
    }

    @ViewBuilder
    private var card: some View {
        if case .ready(let preview)? = state {
            VStack(alignment: .leading, spacing: 0) {
                if let imageURL {
                    LinkPreviewImage(url: imageURL)
                        .frame(width: Self.width, height: Self.width / min(max(preview.aspectRatio, 1.2), 2.4))
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.title)
                        .relayTextStyle(.body)
                        .foregroundStyle(RelayColor.neutral10)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(preview.siteName ?? url.host ?? "")
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral7)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: Self.width, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.panelRadius, style: .continuous))
            .modifier(FeedGlass())
        }
    }

    private var plainRow: some View {
        HStack(spacing: 8) {
            LucideImage(.link, size: 14)
            Text(verbatim: Self.shortAddress(url))
                .relayTextStyle(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            LucideImage(.externalLink, size: 12)
        }
        .foregroundStyle(RelayColor.neutral7)
        .padding(.horizontal, 12)
        .frame(width: Self.width, height: 36, alignment: .leading)
        .modifier(FeedGlass())
    }

    /// `github.com/owner/repo/pull/61`: the address without its scheme.
    static func shortAddress(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    static func accessibilityLabel(url: URL, state: LinkPreviewState?) -> String {
        if case .ready(let preview)? = state { return "\(preview.title), \(preview.siteName ?? url.host ?? "link")" }
        return "Link, \(shortAddress(url))"
    }
}

/// A preview image from the cache, decoded off the main thread.
private struct LinkPreviewImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                RelayColor.neutral3
            }
        }
        .animation(RelayMotion.enter, value: image != nil)
        .task(id: url) { image = await MediaImages.thumbnail(url, maxPixels: LinkCard.width * 3) }
    }
}
