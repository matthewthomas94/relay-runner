import AVKit
import ImageIO
import Photos
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI
import UIKit

/// How the chat reaches the session's received media (RR-588). Reading
/// `item` inside a view's body subscribes it to that item's changes, since
/// `RemoteSession` is observable.
struct MediaSource {
    var item: (String) -> ReceivedMedia? = { _ in nil }
    var retry: (String) -> Void = { _ in }
    /// RR-617: a received snippet's text, read from its file.
    var text: (String) -> String? = { _ in nil }
}

extension EnvironmentValues {
    @Entry var mediaSource = MediaSource()
}

/// An image, GIF or video an agent sent, in its chat (RR-588): a sized
/// thumbnail, a GIF that animates inline (its first frame and a Play badge
/// with Reduce Motion), or a video's poster frame and duration. While chunks
/// arrive it shows a quiet progress line; a failed item offers Retry, which
/// asks the Mac to send it again. Tapping a received item opens the viewer.
struct MediaBubble: View {
    let media: ChatMedia
    let caption: String
    let meta: String
    @Environment(\.mediaSource) private var source
    @State private var viewing = false

    static let width: CGFloat = 240

    private enum Shown: Equatable {
        case receiving, failed, ready(URL), gone
    }

    var body: some View {
        let item = source.item(media.id)
        let shown = Self.shown(item)
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 8) {
                RelaySwap(shown) { state in
                    frame(state, item: item)
                }
                .frame(width: Self.width, height: Self.width / min(max(media.aspectRatio, 0.6), 2))
                .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.panelRadius - 6, style: .continuous))
                if !caption.isEmpty {
                    Text(AgentChatFeed.linked(caption))
                        .relayTextStyle(.body)
                        .foregroundStyle(RelayColor.neutral10)
                        .tint(RelayColor.neutral10)
                        .textSelection(.enabled)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 4)
                }
            }
            .padding(6)
            .frame(width: Self.width + 12, alignment: .leading)
            .modifier(FeedGlass())
            Text(meta)
                .relayTextStyle(.caption)
                .foregroundStyle(RelayColor.neutral7)
        }
        .padding(.trailing, 51)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fullScreenCover(isPresented: $viewing) {
            if case .ready(let url) = shown { MediaViewer(media: media, url: url) }
        }
    }

    private static func shown(_ item: ReceivedMedia?) -> Shown {
        switch item?.phase {
        case .ready?: return item?.fileURL.map(Shown.ready) ?? .gone
        case .receiving?: return .receiving
        case .failed?: return .failed
        case nil: return .gone
        }
    }

    @ViewBuilder
    private func frame(_ state: Shown, item: ReceivedMedia?) -> some View {
        switch state {
        case .receiving:
            placeholder {
                VStack(spacing: 10) {
                    Text(item.map { "Receiving \(media.noun) · \(Int($0.progress * 100))%" } ?? "Receiving \(media.noun)")
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral7)
                        .contentTransition(.numericText())
                    ProgressView(value: item?.progress ?? 0)
                        .progressViewStyle(.linear)
                        .tint(RelayColor.neutral7)
                        .frame(width: 120)
                        .animation(RelayMotion.change, value: item?.progress ?? 0)
                }
            }
        case .failed:
            placeholder {
                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        LucideImage(.triangleExclamationPoint, size: 14)
                        Text("Couldn’t receive this \(media.noun).").relayTextStyle(.caption)
                    }
                    .foregroundStyle(RelayColor.neutral7)
                    Button {
                        source.retry(media.id)
                    } label: {
                        HStack(spacing: 6) {
                            LucideImage(.rotateCcw, size: 14)
                            Text("Retry").relayTextStyle(.caption)
                        }
                        .foregroundStyle(RelayColor.neutral10)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .relayGlass(.control, cornerRadius: 14)
                    }
                    .buttonStyle(.relayPlain)
                }
            }
        case .gone:
            placeholder {
                Text("No longer on this phone.")
                    .relayTextStyle(.caption)
                    .foregroundStyle(RelayColor.neutral7)
            }
        case .ready(let url):
            Button {
                viewing = true
            } label: {
                ready(url)
            }
            .buttonStyle(.relayPlain)
            .accessibilityLabel(media.accessibilityName)
        }
    }

    @ViewBuilder
    private func ready(_ url: URL) -> some View {
        switch media.kind {
        case .image:
            ThumbnailView(url: url, maxPixels: Self.width * 3)
        case .gif:
            InlineGIF(url: url)
        case .snippet:
            // Shown by `SnippetBubble`, never as a picture.
            EmptyView()
        case .video:
            ZStack(alignment: .bottomTrailing) {
                VideoPoster(url: url)
                ZStack {
                    Circle().fill(.black.opacity(0.45)).frame(width: 44, height: 44)
                    LucideImage(.play, size: 20).foregroundStyle(RelayColor.neutral10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let duration = media.durationMs {
                    Text(MediaBubble.duration(duration))
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral10)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(8)
                }
            }
        }
    }

    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RelayColor.neutral3.opacity(0.6))
    }

    /// `1:05`, from milliseconds.
    static func duration(_ milliseconds: Int) -> String {
        let seconds = max(0, (milliseconds + 500) / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension ChatMedia {
    var noun: String {
        switch kind {
        case .image: return "image"
        case .gif: return "GIF"
        case .video: return "video"
        case .snippet: return "snippet"
        }
    }

    var accessibilityName: String {
        switch kind {
        case .image: return "Image \(filename)"
        case .gif: return "GIF \(filename)"
        case .video: return "Video \(filename)"
        case .snippet: return "Snippet"
        }
    }
}

// MARK: - Pictures

enum MediaImages {
    /// A downsampled image, decoded off the main thread.
    static func thumbnail(_ url: URL, maxPixels: CGFloat) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(UIImage.init(cgImage:))
        }.value
    }

    /// A GIF's frames as one animated image, and its first frame.
    static func animated(_ url: URL, maxPixels: CGFloat) async -> (animated: UIImage?, first: UIImage?) {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (nil, nil) }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            var frames: [UIImage] = []
            var total: Double = 0
            for index in 0..<CGImageSourceGetCount(source) {
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { continue }
                frames.append(UIImage(cgImage: image))
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double).flatMap { $0 > 0 ? $0 : nil }
                    ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
                // Browsers treat a delay under 20 ms as 100 ms.
                total += delay < 0.02 ? 0.1 : delay
            }
            guard let first = frames.first else { return (nil, nil) }
            return (frames.count > 1 ? UIImage.animatedImage(with: frames, duration: total) : first, first)
        }.value
    }

    /// The first frame of a video.
    static func poster(_ url: URL, maxPixels: CGFloat) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A still image filling its frame, faded in once decoded.
private struct ThumbnailView: View {
    let url: URL
    let maxPixels: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(RelayMotion.enter, value: image != nil)
        .task(id: url) { image = await MediaImages.thumbnail(url, maxPixels: maxPixels) }
    }
}

private struct VideoPoster: View {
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(RelayMotion.enter, value: image != nil)
        .task(id: url) { image = await MediaImages.poster(url, maxPixels: MediaBubble.width * 3) }
    }
}

/// A GIF in the chat. It animates inline through UIKit, so its frames run in
/// Core Animation and never redraw the chat's view graph (README, RR-560).
/// With Reduce Motion it shows its first frame and a Play badge that starts it.
private struct InlineGIF: View {
    let url: URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: (animated: UIImage?, first: UIImage?) = (nil, nil)
    @State private var playing = false

    var body: some View {
        ZStack {
            AnimatedImage(image: reduceMotion && !playing ? frames.first : frames.animated, contentMode: .scaleAspectFill)
            if reduceMotion, !playing, frames.animated !== frames.first {
                Button {
                    playing = true
                } label: {
                    ZStack {
                        Circle().fill(.black.opacity(0.45)).frame(width: 44, height: 44)
                        LucideImage(.play, size: 20).foregroundStyle(RelayColor.neutral10)
                    }
                }
                .buttonStyle(.relayPlain)
                .accessibilityLabel("Play GIF")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: url) { frames = await MediaImages.animated(url, maxPixels: MediaBubble.width * 3) }
    }
}

/// `UIImageView`, which plays an animated `UIImage` in Core Animation.
struct AnimatedImage: UIViewRepresentable {
    let image: UIImage?
    var contentMode: UIView.ContentMode = .scaleAspectFit

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.clipsToBounds = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.contentMode = contentMode
        if view.image !== image { view.image = image }
    }
}

// MARK: - Viewer

/// Full screen: an image or GIF with pinch and double-tap zoom, or a video
/// playing with the system controls; Share and Save to Photos below.
struct MediaViewer: View {
    let media: ChatMedia
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var saved: SaveState = .idle
    @State private var player: AVPlayer?

    enum SaveState: Equatable {
        case idle, saving, saved, failed(String)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch media.kind {
            case .video:
                VideoPlayer(player: player)
                    .ignoresSafeArea(edges: .horizontal)
                    .onAppear {
                        let player = AVPlayer(url: url)
                        self.player = player
                        player.play()
                    }
                    .onDisappear { player?.pause() }
            case .image, .gif:
                ZoomableImage(url: url, animated: media.kind == .gif)
            case .snippet:
                EmptyView()
            }
        }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .environment(\.colorScheme, .dark)
    }

    private var topBar: some View {
        HStack {
            Spacer()
            Button {
                dismiss()
            } label: {
                LucideImage(.x, size: 20)
                    .foregroundStyle(RelayColor.neutral10)
                    .frame(width: 44, height: 44)
                    .relayGlass(.control, cornerRadius: 22)
            }
            .buttonStyle(.relayPlain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, RelayMetrics.screenMargin)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            ShareLink(item: url) {
                label(.share, "Share")
            }
            .buttonStyle(.relayPlain)
            Button {
                Task { await save() }
            } label: {
                label(saved == .saved ? .check : .download, saveTitle)
            }
            .buttonStyle(.relayPlain)
            .disabled(saved == .saving || saved == .saved)
        }
        .padding(.horizontal, RelayMetrics.screenMargin)
        .padding(.bottom, 8)
        .animation(RelayMotion.enter, value: saved)
    }

    private var saveTitle: String {
        switch saved {
        case .idle: return "Save to Photos"
        case .saving: return "Saving…"
        case .saved: return "Saved"
        case .failed(let reason): return reason
        }
    }

    private func label(_ icon: LucideIcon, _ title: String) -> some View {
        HStack(spacing: 8) {
            LucideImage(icon, size: 18)
            Text(title).relayTextStyle(.control).lineLimit(1)
        }
        .foregroundStyle(RelayColor.neutral10)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .relayGlass(.control, cornerRadius: 22)
    }

    /// Add-only access: the app can put the item in Photos and read nothing there.
    private func save() async {
        saved = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            RelayHaptics.failure()
            saved = .failed("Allow Photos in Settings")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: media.kind == .video ? .video : .photo, fileURL: url, options: nil)
            }
            RelayHaptics.release()
            saved = .saved
        } catch {
            RelayHaptics.failure()
            saved = .failed("Couldn’t save")
        }
    }
}

/// Pinch to zoom from 1x to 5x, drag while zoomed, double tap to toggle 2.5x.
private struct ZoomableImage: View {
    let url: URL
    let animated: Bool
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            AnimatedImage(image: image, contentMode: .scaleAspectFit)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .scaleEffect(scale)
                .offset(offset)
                .gesture(MagnifyGesture()
                    .onChanged { value in scale = min(max(settledScale * value.magnification, 1), 5) }
                    .onEnded { _ in
                        settledScale = scale
                        if scale == 1 { reset() }
                    })
                .simultaneousGesture(DragGesture()
                    .onChanged { value in
                        guard scale > 1 else { return }
                        offset = CGSize(width: settledOffset.width + value.translation.width,
                                        height: settledOffset.height + value.translation.height)
                    }
                    .onEnded { _ in settledOffset = offset })
                .onTapGesture(count: 2) {
                    withAnimation(RelayMotion.move) {
                        if scale > 1 { reset() } else { scale = 2.5; settledScale = 2.5 }
                    }
                }
        }
        .task(id: url) {
            let side: CGFloat = 3000
            image = animated ? await MediaImages.animated(url, maxPixels: side).animated
                : await MediaImages.thumbnail(url, maxPixels: side)
        }
        .accessibilityLabel("Image")
    }

    private func reset() {
        scale = 1
        settledScale = 1
        offset = .zero
        settledOffset = .zero
    }
}
