import CryptoKit
import Foundation
import RelayRemoteProtocol

/// An image, GIF or video an agent sent (RR-588), as the phone holds it.
public struct ReceivedMedia: Codable, Equatable, Sendable, Identifiable {
    public enum Phase: Codable, Equatable, Sendable {
        /// Chunks are arriving: `parts` of `of` held.
        case receiving(parts: Int, of: Int)
        /// The whole file is in the cache and its SHA-256 matched.
        case ready
        /// The phone gave up on it; Retry asks the Mac to send it again.
        case failed(String)
    }

    public var id: String { header.mediaId }
    public let header: Media
    public var phase: Phase
    public var receivedAt: Date
    /// Where the file is once `ready`.
    public var fileURL: URL?

    /// 0 to 1 while receiving.
    public var progress: Double {
        switch phase {
        case .receiving(let parts, let of): return of > 0 ? Double(parts) / Double(of) : 0
        case .ready: return 1
        case .failed: return 0
        }
    }
}

/// Receives media from the Mac into the app's caches (RR-588). It answers
/// each `media` header with the first part it lacks (`media_ack` with
/// `next_part`), acknowledges every chunk so the Mac's window slides,
/// checks the SHA-256 when the last part arrives and confirms with
/// `received: true`, or reports `checksum_mismatch` and waits for Retry.
/// A partial file survives a reconnect and a relaunch, so a transfer resumes
/// where it stopped. Finished files are kept up to `maxBytes`, oldest
/// removed first. Main-actor use only, like `RemoteSession`.
public final class MediaInbox {
    public static let defaultMaxBytes = 500 * 1024 * 1024

    public let directory: URL
    public let maxBytes: Int
    private let now: () -> Date
    public private(set) var items: [String: ReceivedMedia] = [:]
    /// Running hashes of the files being received, so the check at the end
    /// does not read a 100 MB video again on the main thread.
    private var hashers: [String: SHA256] = [:]

    public init(directory: URL, maxBytes: Int = defaultMaxBytes, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.now = now
        load()
    }

    public static var standard: MediaInbox {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return MediaInbox(directory: caches.appendingPathComponent("RelayRemoteMedia", isDirectory: true))
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private func partURL(_ id: String) -> URL { directory.appendingPathComponent("\(id).part") }

    func finalURL(_ header: Media) -> URL {
        let ext = (header.filename as NSString).pathExtension
        return directory.appendingPathComponent(ext.isEmpty ? header.mediaId : "\(header.mediaId).\(ext)")
    }

    /// A `media` header: the answer the Mac needs, or nil while the item
    /// waits for Retry.
    public func receive(_ header: Media) -> MediaAck? {
        let id = header.mediaId
        if let item = items[id] {
            switch item.phase {
            case .ready:
                if let url = item.fileURL, FileManager.default.fileExists(atPath: url.path) {
                    return MediaAck(mediaId: id, received: true)
                }
            case .failed:
                return nil
            case .receiving:
                break
            }
        }
        let held = heldParts(header)
        items[id] = ReceivedMedia(header: header, phase: .receiving(parts: held, of: header.parts),
                                  receivedAt: items[id]?.receivedAt ?? now())
        save()
        return MediaAck(mediaId: id, received: false, nextPart: held)
    }

    /// One chunk: the ack that follows it, nil for one the phone did not ask for.
    public func receive(_ chunk: MediaChunk) -> MediaAck? {
        let id = chunk.mediaId
        guard let item = items[id], case .receiving(let held, let parts) = item.phase,
              parts == chunk.parts else { return nil }
        // A chunk from before a resume or retry: ask again from where the file is.
        guard chunk.part == held else {
            return chunk.part > held ? MediaAck(mediaId: id, received: false, nextPart: held) : nil
        }
        guard let data = Data(base64Encoded: chunk.data),
              data.count == expectedSize(of: chunk.part, in: item.header),
              append(data, to: id) else {
            return fail(id, reason: "write_failed")
        }
        var hasher = hashers[id] ?? SHA256()
        hasher.update(data: data)
        hashers[id] = hasher
        let next = held + 1
        guard next == parts else {
            items[id]?.phase = .receiving(parts: next, of: parts)
            return MediaAck(mediaId: id, received: false, nextPart: next)
        }
        let digest = hashers.removeValue(forKey: id)?.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == item.header.sha256 else { return fail(id, reason: "checksum_mismatch") }
        let url = finalURL(item.header)
        try? FileManager.default.removeItem(at: url)
        guard (try? FileManager.default.moveItem(at: partURL(id), to: url)) != nil else {
            return fail(id, reason: "write_failed")
        }
        items[id]?.phase = .ready
        items[id]?.fileURL = url
        items[id]?.receivedAt = now()
        trim(keeping: id)
        save()
        return MediaAck(mediaId: id, received: true)
    }

    /// Retry on a failed item: start again from the first part.
    public func retry(_ id: String) -> MediaAck? {
        guard let item = items[id] else { return nil }
        if case .ready = item.phase { return nil }
        try? FileManager.default.removeItem(at: partURL(id))
        hashers[id] = nil
        items[id]?.phase = .receiving(parts: 0, of: item.header.parts)
        save()
        return MediaAck(mediaId: id, received: false, nextPart: 0)
    }

    private func fail(_ id: String, reason: String) -> MediaAck {
        try? FileManager.default.removeItem(at: partURL(id))
        hashers[id] = nil
        items[id]?.phase = .failed(reason)
        save()
        return MediaAck(mediaId: id, received: false, reason: reason)
    }

    /// Whole parts already in the partial file; a torn last write is cut off.
    private func heldParts(_ header: Media) -> Int {
        let url = partURL(header.mediaId)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let chunk = RelayRemoteProtocol.mediaChunkBytes
        let held = min(size / chunk, header.parts - 1)
        if size != held * chunk {
            if let handle = try? FileHandle(forWritingTo: url) {
                try? handle.truncate(atOffset: UInt64(held * chunk))
                try? handle.close()
            }
        }
        if hashers[header.mediaId] == nil || size != held * chunk {
            hashers[header.mediaId] = Self.hash(url, bytes: held * chunk)
        }
        return held
    }

    private func expectedSize(of part: Int, in header: Media) -> Int {
        let chunk = RelayRemoteProtocol.mediaChunkBytes
        return part == header.parts - 1 ? header.byteSize - part * chunk : chunk
    }

    private func append(_ data: Data, to id: String) -> Bool {
        let url = partURL(id)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return false }
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.seekToEnd()) != nil && (try? handle.write(contentsOf: data)) != nil
    }

    private static func hash(_ url: URL, bytes: Int) -> SHA256 {
        var hasher = SHA256()
        guard bytes > 0, let handle = try? FileHandle(forReadingFrom: url) else { return hasher }
        defer { try? handle.close() }
        var remaining = bytes
        while remaining > 0, let block = try? handle.read(upToCount: min(remaining, 1 << 20)), !block.isEmpty {
            hasher.update(data: block)
            remaining -= block.count
        }
        return hasher
    }

    /// Finished files over `maxBytes` go, oldest first; the newest stays.
    private func trim(keeping newest: String) {
        var ready = items.values.filter { $0.phase == .ready }.sorted { $0.receivedAt < $1.receivedAt }
        var total = ready.reduce(0) { $0 + $1.header.byteSize }
        while total > maxBytes, let oldest = ready.first, oldest.id != newest {
            ready.removeFirst()
            total -= oldest.header.byteSize
            if let url = oldest.fileURL { try? FileManager.default.removeItem(at: url) }
            items[oldest.id] = nil
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(Array(items.values)) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let saved = try? JSONDecoder().decode([ReceivedMedia].self, from: data) else { return }
        for var item in saved {
            if item.phase == .ready {
                // The file is named by the item, so a moved container still finds it.
                let url = finalURL(item.header)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                item.fileURL = url
            }
            items[item.id] = item
        }
    }
}
