import AppKit
import AVFoundation
import AVKit
import ImageIO
import RelayRemoteProtocol
import SwiftUI

// RR-635: what agents send besides text, in the Agents chat: images, GIFs and
// videos (`relay_remote_send_media`), snippets to copy (`send_snippet`) and a
// card per web link. The Mac counterparts of the iPhone's `MediaBubble`,
// `SnippetBubble` and `LinkCardList`.

// MARK: - Link previews

/// The previews of the links in chat replies and snippets, fetched once each
/// by the same `RelayLinkPreviews` the phone's requests use.
@MainActor
@Observable
final class AgentChatLinkPreviews {
    static let shared = AgentChatLinkPreviews()

    private(set) var states: [String: NotchCardModel.LinkState] = [:]
    @ObservationIgnored private var requested: Set<String> = []
    @ObservationIgnored private let previews: RelayLinkPreviews

    init(previews: RelayLinkPreviews = .shared) {
        self.previews = previews
    }

    /// Fixes `url`'s preview, for renders and tests that must not reach the network.
    func preload(_ state: NotchCardModel.LinkState, for url: URL) {
        requested.insert(url.absoluteString)
        states[url.absoluteString] = state
    }

    /// Starts the fetch for `url` unless it already started. A link that is
    /// not previewable (localhost, a private address) stays a plain row.
    func request(_ url: URL) {
        let key = url.absoluteString
        guard requested.insert(key).inserted else { return }
        guard WebLinks.isPreviewable(url) else {
            states[key] = .plain
            return
        }
        Task { [previews, weak self] in
            let preview = await previews.preview(for: key)
            self?.states[key] = NotchCardModel.state(preview)
        }
    }
}

/// The cards for the web links in `text`, at most `WebLinks.limit`.
struct AgentChatLinkCards: View {
    let text: String

    var body: some View {
        let links = WebLinks.find(in: text)
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(links, id: \.self) { AgentChatLinkCard(url: $0) }
            }
        }
    }
}

/// One link: the page's title, its site and its preview image once fetched,
/// else a plain row with the address. Clicking opens it.
struct AgentChatLinkCard: View {
    let url: URL
    static let maxWidth: CGFloat = 520
    private static let tile: CGFloat = 36
    /// The chat's, so the card opens in the browser beside it.
    @Environment(\.openURL) private var openURL

    var body: some View {
        let state = AgentChatLinkPreviews.shared.states[url.absoluteString]
        Button { openURL(url) } label: {
            HStack(spacing: 10) {
                icon(state)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Self.title(url: url, state: state))
                        .font(AppTypography.font(.label))
                        .foregroundStyle(ProgramBoardStyle.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let site = Self.site(url: url, state: state) {
                        Text(site)
                            .font(AppTypography.font(.caption))
                            .foregroundStyle(ProgramBoardStyle.mutedText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .background(BoardDarkSurfaceBackground(cornerRadius: AgentChatLayout.bubbleCornerRadius,
                                                   fill: BoardDarkSurfaceStyle.contentFill))
            .contentShape(RoundedRectangle(cornerRadius: AgentChatLayout.bubbleCornerRadius))
        }
        .buttonStyle(.plain)
        .notchHint("Open link")
        .onAppear { AgentChatLinkPreviews.shared.request(url) }
        .accessibilityLabel(Self.accessibilityLabel(url: url, state: state))
        .accessibilityAddTraits(.isLink)
    }

    @ViewBuilder
    private func icon(_ state: NotchCardModel.LinkState?) -> some View {
        Group {
            if case .ready(_, _, let data?)? = state, let picture = NSImage(data: data) {
                Image(nsImage: picture).resizable().scaledToFill()
            } else {
                LucideImage(.link, size: 16).foregroundStyle(ProgramBoardStyle.secondaryText)
            }
        }
        .frame(width: Self.tile, height: Self.tile)
        .background(GraphicalTheme.neutral3)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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

    static func title(url: URL, state: NotchCardModel.LinkState?) -> String {
        if case .ready(let title, _, _)? = state { return title }
        return shortAddress(url)
    }

    /// The site's name, or its domain; none for a plain row, whose title is the address.
    static func site(url: URL, state: NotchCardModel.LinkState?) -> String? {
        guard case .ready(_, let site, _)? = state else { return nil }
        return site ?? url.host
    }

    static func accessibilityLabel(url: URL, state: NotchCardModel.LinkState?) -> String {
        if let site = site(url: url, state: state) { return "\(title(url: url, state: state)), \(site)" }
        return "Link, \(shortAddress(url))"
    }
}

// MARK: - Snippets

/// Text an agent sent to copy, never spoken: its title and language, the text
/// in monospace (collapsed past `collapsedLines` with Show all), and Copy,
/// which puts the exact text on the pasteboard and confirms "Copied" briefly.
struct AgentChatSnippetBubble: View {
    let title: String?
    let language: String?
    let text: String
    @State private var expanded = false
    @State private var copied = false

    static let collapsedLines = 12
    static let maxWidth: CGFloat = 560

    var body: some View {
        // The trailing newline of a command is not drawn as an empty line; Copy
        // still copies the text exactly.
        let shown = Self.displayed(text)
        let preview = SnippetText.collapsed(shown, lines: Self.collapsedLines)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title ?? "Snippet")
                    .font(AppTypography.font(.label))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let language {
                    Text(language)
                        .font(AppTypography.font(.metadata))
                        .foregroundStyle(ProgramBoardStyle.mutedText)
                }
                Spacer(minLength: 8)
                copyButton
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(verbatim: expanded ? shown : preview.shown)
                    .font(AppTypography.monospacedFont(size: 13))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: true)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: GraphicalTheme.radiusXS).fill(GraphicalTheme.neutral1))
            if preview.hidden > 0 {
                Button {
                    withAnimation(RelayMotion.change) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show all · \(preview.hidden) more \(preview.hidden == 1 ? "line" : "lines")")
                            .font(AppTypography.font(.metadata))
                        LucideImage(.chevronDown, size: 12).rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .background(BoardDarkSurfaceBackground(cornerRadius: AgentChatLayout.bubbleCornerRadius,
                                               fill: BoardDarkSurfaceStyle.contentFill))
    }

    private var copyButton: some View {
        Button {
            Self.copy(text)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
        } label: {
            HStack(spacing: 6) {
                RelaySwap(copied) { done in LucideImage(done ? .check : .copy, size: 14) }
                RelaySwap(copied, style: .text) { done in Text(done ? "Copied" : "Copy").font(AppTypography.font(.label)) }
            }
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(GraphicalTheme.neutral10.opacity(copied ? 0.16 : 0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .accessibilityHint("Copies the exact text")
    }

    /// `text` without the line breaks that end it, for drawing.
    static func displayed(_ text: String) -> String {
        var shown = Substring(text)
        while let last = shown.last, last.isNewline { shown = shown.dropLast() }
        return String(shown)
    }

    /// The exact text, byte for byte, on the pasteboard.
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) {
        NotchCardModel.copyToPasteboard(text, pasteboard: pasteboard)
    }
}

// MARK: - Images, GIFs and videos

enum AgentChatMediaThumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    /// The thumbnail already made for `media`, so a row that scrolls back into
    /// view does not flash empty while it loads again.
    static func cached(_ media: AgentChatMedia) -> NSImage? {
        cache.object(forKey: media.id as NSString)
    }

    /// A downscaled image of the file's first frame, off the main thread; for
    /// a video its poster frame.
    static func image(for media: AgentChatMedia, maxPixels: Int) async -> NSImage? {
        if let cached = cached(media) { return cached }
        guard let url = media.fileURL, FileManager.default.fileExists(atPath: url.path),
              let made = await make(media, url: url, maxPixels: maxPixels) else { return nil }
        cache.setObject(made, forKey: media.id as NSString)
        return made
    }

    private static func make(_ media: AgentChatMedia, url: URL, maxPixels: Int) async -> NSImage? {
        if media.kind == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: CGFloat(maxPixels), height: CGFloat(maxPixels))
            guard let frame = try? await generator.image(at: .zero).image else { return nil }
            return NSImage(cgImage: frame, size: .zero)
        }
        return await Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: thumbnail, size: .zero)
        }.value
    }
}

/// An image, GIF or video as a sized thumbnail: a GIF animates inline (its
/// first frame with a Play badge under Reduce Motion), a video shows its
/// poster frame and duration. Clicking opens the viewer. A file that is no
/// longer on this Mac says so.
struct AgentChatMediaBubble: View {
    let media: AgentChatMedia
    @State private var image: NSImage?
    @State private var viewing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 360
    static let maxHeight: CGFloat = 320

    /// The thumbnail's size: 360 wide at the file's own proportions, between
    /// 5:3 tall and 2.4:1 wide, and never taller than `maxHeight`.
    static func size(aspectRatio: CGFloat) -> CGSize {
        let height = width / min(max(aspectRatio, 0.6), 2.4)
        guard height > maxHeight else { return CGSize(width: width, height: height.rounded()) }
        return CGSize(width: (width * maxHeight / height).rounded(), height: maxHeight)
    }

    static func exists(_ media: AgentChatMedia) -> Bool {
        media.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    var body: some View {
        let size = Self.size(aspectRatio: media.aspectRatio)
        let present = Self.exists(media)
        Button { viewing = true } label: {
            ZStack {
                GraphicalTheme.neutral2
                if present {
                    if media.kind == .gif, !reduceMotion, let url = media.fileURL {
                        AgentChatAnimatedImage(url: url)
                    } else if let image = image ?? AgentChatMediaThumbnails.cached(media) {
                        Image(nsImage: image).resizable().scaledToFill()
                    }
                    if media.kind == .video || (media.kind == .gif && reduceMotion) { playBadge }
                    if media.kind == .video, let duration = media.durationMs {
                        Text(Self.duration(milliseconds: duration))
                            .font(AppTypography.font(.metadata))
                            .foregroundStyle(ProgramBoardStyle.primaryText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    }
                } else {
                    VStack(spacing: 6) {
                        LucideImage(.image, size: 20)
                        Text("No longer on this Mac").font(AppTypography.font(.caption))
                    }
                    .foregroundStyle(ProgramBoardStyle.mutedText)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: AgentChatLayout.bubbleCornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: AgentChatLayout.bubbleCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!present)
        .task(id: media.id) { image = await AgentChatMediaThumbnails.image(for: media, maxPixels: Int(Self.width) * 2) }
        .sheet(isPresented: $viewing) { AgentChatMediaViewer(media: media) }
        .accessibilityLabel(Self.accessibilityLabel(media, present: present))
    }

    private var playBadge: some View {
        LucideImage(.play, size: 18)
            .foregroundStyle(Color.white)
            .frame(width: 44, height: 44)
            .background(Circle().fill(Color.black.opacity(0.55)))
    }

    /// `0:07` or `1:02:03`.
    static func duration(milliseconds: Int) -> String {
        let total = max(0, milliseconds / 1000)
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    static func accessibilityLabel(_ media: AgentChatMedia, present: Bool) -> String {
        let what = media.kind == .video ? "Video" : media.kind == .gif ? "GIF" : "Image"
        guard present else { return "\(what), no longer on this Mac" }
        return [what, media.caption].compactMap { $0 }.joined(separator: ", ")
    }
}

/// A GIF that plays in place.
struct AgentChatAnimatedImage: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.image = NSImage(contentsOf: url)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {}
}

/// The viewer a click on an image, GIF or video opens: the whole file, with
/// Save and Reveal in Finder.
struct AgentChatMediaViewer: View {
    let media: AgentChatMedia
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(media.filename)
                    .font(AppTypography.font(.label))
                    .foregroundStyle(ProgramBoardStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                action("Save…", .download, help: "Save a copy") { save() }
                action("Reveal in Finder", .folderOpen, help: "Show in Finder") { reveal() }
                Button { dismiss() } label: {
                    LucideImage(.x, size: 14)
                        .foregroundStyle(ProgramBoardStyle.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }
            .padding(12)
            content
        }
        .frame(minWidth: 560, idealWidth: 820, minHeight: 420, idealHeight: 620)
        .background(GraphicalTheme.neutral1)
        .onDisappear { player?.pause() }
    }

    @ViewBuilder
    private var content: some View {
        if let url = media.fileURL, AgentChatMediaBubble.exists(media) {
            switch media.kind {
            case .video:
                VideoPlayer(player: player ?? AVPlayer(url: url))
                    .onAppear {
                        let created = player ?? AVPlayer(url: url)
                        player = created
                        created.play()
                    }
            case .gif:
                AgentChatAnimatedImage(url: url)
            default:
                if let picture = NSImage(contentsOf: url) {
                    Image(nsImage: picture).resizable().scaledToFit().padding(12)
                }
            }
        } else {
            Text("No longer on this Mac")
                .font(AppTypography.font(.body))
                .foregroundStyle(ProgramBoardStyle.mutedText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func action(_ title: String, _ icon: LucideIcon, help: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 6) {
                LucideImage(icon, size: 14)
                Text(title).font(AppTypography.font(.label))
            }
            .foregroundStyle(ProgramBoardStyle.primaryText)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(GraphicalTheme.neutral10.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .notchHint(help)
        .disabled(media.fileURL == nil || !AgentChatMediaBubble.exists(media))
    }

    private func save() {
        guard let source = media.fileURL else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = media.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.copyItem(at: source, to: destination)
    }

    private func reveal() {
        guard let url = media.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
