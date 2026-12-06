import CryptoKit
import Foundation
import RelayRemoteProtocol

/// RR-617: a link preview the Mac fetched, as the phone keeps it.
public struct CachedLinkPreview: Codable, Equatable, Sendable {
    public let url: String
    public let title: String
    public let siteName: String?
    /// The JPEG's file name in the cache folder.
    public let imageFile: String?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public var savedAt: Date

    public init(url: String, title: String, siteName: String? = nil, imageFile: String? = nil, imageWidth: Int? = nil,
                imageHeight: Int? = nil, savedAt: Date = Date()) {
        self.url = url
        self.title = title
        self.siteName = siteName
        self.imageFile = imageFile
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.savedAt = savedAt
    }

    /// Width over height, 1.91:1 (the Open Graph shape) when the Mac did not say.
    public var aspectRatio: Double {
        guard let imageWidth, let imageHeight, imageWidth > 0, imageHeight > 0 else { return 1.91 }
        return Double(imageWidth) / Double(imageHeight)
    }
}

/// What a link card shows (RR-617).
public enum LinkPreviewState: Equatable, Sendable {
    /// Asked for; the card shows the plain row until it arrives.
    case loading
    /// No preview: a private address, a timeout, or a page without one.
    case plain
    case ready(CachedLinkPreview)
}

/// RR-617: the Mac's link previews, kept in the app's caches by URL so a
/// relaunch shows the same cards without asking again. Only previews with
/// something to show are kept; the newest `limit` stay, oldest out first.
/// Main-actor use only, like `RemoteSession`.
public final class LinkPreviewCache {
    public static let limit = 200

    public let directory: URL
    private let now: () -> Date
    public private(set) var entries: [String: CachedLinkPreview] = [:]

    public init(directory: URL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        load()
    }

    public static var standard: LinkPreviewCache {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return LinkPreviewCache(directory: caches.appendingPathComponent("RelayRemoteLinkPreviews", isDirectory: true))
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    public func imageURL(_ entry: CachedLinkPreview) -> URL? {
        entry.imageFile.map { directory.appendingPathComponent($0) }
    }

    /// Takes the Mac's answer and returns what the card shows. A preview
    /// with a title is kept, its image as a file beside the index.
    @discardableResult
    public func store(_ preview: LinkPreview) -> LinkPreviewState {
        guard let title = preview.title, !title.isEmpty else { return .plain }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var imageFile: String?
        if let encoded = preview.image, let data = Data(base64Encoded: encoded), !data.isEmpty {
            let name = Self.fileName(for: preview.url)
            if (try? data.write(to: directory.appendingPathComponent(name), options: .atomic)) != nil { imageFile = name }
        }
        let entry = CachedLinkPreview(url: preview.url, title: title, siteName: preview.siteName, imageFile: imageFile,
                                      imageWidth: imageFile == nil ? nil : preview.imageWidth,
                                      imageHeight: imageFile == nil ? nil : preview.imageHeight, savedAt: now())
        entries[preview.url] = entry
        trim()
        save()
        return .ready(entry)
    }

    /// A stable file name for a URL's image.
    static func fileName(for url: String) -> String {
        SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    private func trim() {
        guard entries.count > Self.limit else { return }
        for entry in entries.values.sorted(by: { $0.savedAt < $1.savedAt }).prefix(entries.count - Self.limit) {
            if let url = imageURL(entry) { try? FileManager.default.removeItem(at: url) }
            entries[entry.url] = nil
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Array(entries.values)) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let saved = try? JSONDecoder().decode([CachedLinkPreview].self, from: data) else { return }
        for entry in saved {
            // An image the system cleared from the caches drops the entry, so it is asked for again.
            if let url = imageURL(entry), !FileManager.default.fileExists(atPath: url.path) { continue }
            entries[entry.url] = entry
        }
    }
}
