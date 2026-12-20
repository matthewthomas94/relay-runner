import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import RelayRemoteProtocol
import UniformTypeIdentifiers

/// RR-588: images, GIFs and videos an agent sends the paired phone
/// (docs/specs/relay-remote.md, "Media from agents"). `relay_remote_send_media`
/// checks and prepares the file here, the outbox keeps it on disk until a
/// phone confirms it, and `RelaySessionControlServer` offers it on every
/// phone's session-control channel and sends its chunks as the phone pulls them.
enum RelayRemoteMediaFile {
    static let imageLimit = RelayRemoteProtocol.maxMediaImageBytes
    static let videoLimit = RelayRemoteProtocol.maxMediaVideoBytes
    static let captionLimit = 500
    static let supported = "PNG, JPEG, HEIC or GIF images, or MP4 or MOV videos in H.264 or HEVC"

    /// A file checked and copied into the outbox's staging folder, GPS removed.
    struct Prepared: Equatable {
        let url: URL
        let kind: MediaKind
        let mime: String
        let filename: String
        let byteSize: Int
        let sha256: String
        let width: Int?
        let height: Int?
        let durationMs: Int?
        /// RR-617: a snippet's language.
        var language: String? = nil
        /// RR-642: a snippet of a command's output, as the chat's parts.
        var report: CommandReport? = nil
    }

    struct Refusal: Error, Equatable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// The folders a file may come from: the user's home and the temporary
    /// folders, with symlinks resolved.
    static func allowedRoots(home: String = NSHomeDirectory()) -> [String] {
        [home, NSTemporaryDirectory(), "/tmp", "/private/tmp"].map(realPath)
    }

    /// Checks `path`, then copies it to `destination` with location metadata
    /// removed from images. Refuses anything but one regular, supported file
    /// inside `roots` within its size limit.
    static func prepare(path: String, to destination: URL, roots: [String] = allowedRoots()) async throws -> Prepared {
        let source = try check(path: path, roots: roots)
        let display = source.lastPathComponent
        let size = try fileSize(source)
        guard size > 0 else { throw Refusal("\(display) is empty.") }
        guard let type = sniff(source) else {
            throw Refusal("\(display) is not a supported type. Send \(supported).")
        }
        let limit = type.kind == .video ? videoLimit : imageLimit
        guard size <= limit else {
            let what = type.kind == .video ? "videos" : "images and GIFs"
            throw Refusal("\(display) is \(megabytes(size)); \(what) can be at most \(megabytes(limit)).")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var width: Int?
        var height: Int?
        var durationMs: Int?
        if type.kind == .video {
            let info = try await videoInfo(source)
            (width, height, durationMs) = (info.width, info.height, info.durationMs)
            try FileManager.default.copyItem(at: source, to: destination)
        } else {
            guard let image = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(image) > 0 else {
                throw Refusal("\(display) could not be read as an image.")
            }
            (width, height) = dimensions(image)
            if type.kind == .gif {
                try FileManager.default.copyItem(at: source, to: destination)
            } else {
                try writeWithoutLocation(image, type: type.uti, to: destination)
            }
        }
        let prepared = try fileSize(destination)
        guard prepared <= limit else {
            try? FileManager.default.removeItem(at: destination)
            throw Refusal("\(display) is over \(megabytes(limit)) once prepared.")
        }
        return Prepared(url: destination, kind: type.kind, mime: type.mime, filename: safeName(display),
                        byteSize: prepared, sha256: try sha256(of: destination),
                        width: width, height: height, durationMs: durationMs)
    }

    /// The resolved regular file `path` names, or why it cannot be sent.
    static func check(path: String, roots: [String]) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw Refusal("path must be an absolute path to one file.") }
        var link = stat()
        guard lstat(expanded, &link) == 0 else { throw Refusal("No file exists at \(expanded).") }
        let resolved = realPath(expanded)
        guard roots.contains(where: { resolved == $0 || resolved.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) else {
            throw Refusal("\(expanded) is outside your home folder and the temporary folders, so it cannot be sent.")
        }
        var info = stat()
        guard stat(resolved, &info) == 0 else { throw Refusal("No file exists at \(expanded).") }
        if info.st_mode & S_IFMT == S_IFDIR { throw Refusal("\(expanded) is a folder; send one file.") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Refusal("\(expanded) is not a regular file.") }
        return URL(fileURLWithPath: resolved)
    }

    struct FileType: Equatable {
        let kind: MediaKind
        let mime: String
        let uti: String
    }

    /// The type from the file's own bytes, never its name.
    static func sniff(_ url: URL) -> FileType? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 32)) ?? Data())
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset..<offset + bytes.count]) == bytes
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return FileType(kind: .image, mime: "image/png", uti: UTType.png.identifier)
        }
        if starts([0xFF, 0xD8, 0xFF]) { return FileType(kind: .image, mime: "image/jpeg", uti: UTType.jpeg.identifier) }
        if starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8)) {
            return FileType(kind: .gif, mime: "image/gif", uti: UTType.gif.identifier)
        }
        guard starts(Array("ftyp".utf8), at: 4), head.count >= 12 else { return nil }
        let brand = String(decoding: head[8..<12], as: UTF8.self)
        if ["heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1"].contains(brand) {
            // `mif1` is also AVIF's; ImageIO names which it is.
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetType(source) as String? == UTType.heic.identifier else { return nil }
            return FileType(kind: .image, mime: "image/heic", uti: UTType.heic.identifier)
        }
        if brand == "qt  " { return FileType(kind: .video, mime: "video/quicktime", uti: UTType.quickTimeMovie.identifier) }
        if ["isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "mmp4", "dash"].contains(brand) {
            return FileType(kind: .video, mime: "video/mp4", uti: UTType.mpeg4Movie.identifier)
        }
        return nil
    }

    /// Size and duration of a video whose first video track is H.264 or HEVC.
    static func videoInfo(_ url: URL) async throws -> (width: Int, height: Int, durationMs: Int) {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let formats = try? await track.load(.formatDescriptions) else {
            throw Refusal("\(url.lastPathComponent) has no video track it can read.")
        }
        let codecs: Set<FourCharCode> = [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC, fourCC("hev1"), fourCC("avc3")]
        guard formats.contains(where: { codecs.contains(CMFormatDescriptionGetMediaSubType($0)) }) else {
            throw Refusal("\(url.lastPathComponent) is not H.264 or HEVC video. Send \(supported).")
        }
        let natural = (try? await track.load(.naturalSize)) ?? .zero
        let transform = (try? await track.load(.preferredTransform)) ?? .identity
        let shown = natural.applying(transform)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        return (Int(abs(shown.width).rounded()), Int(abs(shown.height).rounded()),
                duration.isFinite ? Int((duration * 1000).rounded()) : 0)
    }

    private static func fourCC(_ text: String) -> FourCharCode {
        text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }

    /// Pixel size as shown, so a portrait photo stored sideways reads portrait.
    static func dimensions(_ image: CGImageSource) -> (Int?, Int?) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return (nil, nil) }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
    }

    /// Copies the image without GPS: losslessly where ImageIO can, else by
    /// re-encoding with the GPS dictionary removed.
    static func writeWithoutLocation(_ image: CGImageSource, type: String, to destination: URL) throws {
        let noGPS: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if let target = CGImageDestinationCreateWithURL(destination as CFURL, type as CFString, 1, nil),
           CGImageDestinationCopyImageSource(target, image, noGPS as CFDictionary, nil) {
            return
        }
        try? FileManager.default.removeItem(at: destination)
        let count = CGImageSourceGetCount(image)
        guard let target = CGImageDestinationCreateWithURL(destination as CFURL, type as CFString, count, nil) else {
            throw Refusal("\(destination.lastPathComponent) could not be prepared.")
        }
        for index in 0..<count {
            var properties = CGImageSourceCopyPropertiesAtIndex(image, index, nil) as? [CFString: Any] ?? [:]
            properties[kCGImagePropertyGPSDictionary] = kCFNull
            properties[kCGImageMetadataShouldExcludeGPS] = true
            CGImageDestinationAddImageFromSource(target, image, index, properties as CFDictionary)
        }
        guard CGImageDestinationFinalize(target) else {
            throw Refusal("\(destination.lastPathComponent) could not be prepared.")
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { hasher.update(data: block) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fileSize(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    /// The file's own name, with nothing that could leave its folder.
    static func safeName(_ name: String) -> String {
        var cleaned = String(name.map { $0 == "/" || $0 == ":" || $0.isNewline ? "-" : $0 }.prefix(120))
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "media" : cleaned
    }

    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return (path as NSString).standardizingPath }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// The media waiting for a phone (RR-588): one folder per item under
/// `remote-media/outbox`, holding the prepared file and its `media` header.
/// Items stay until a phone confirms them, for at least `maxAge`, and the
/// oldest go first when the total passes `maxBytes`. Thread-safe.
final class RelayRemoteMediaOutbox: @unchecked Sendable {
    struct Item: Codable, Equatable {
        var header: Media
        var createdAt: Date
    }

    static let defaultDirectory = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/relay-runner/remote-media", isDirectory: true)
    static let defaultMaxAge: TimeInterval = 24 * 60 * 60
    static let defaultMaxBytes = 500 * 1024 * 1024

    let directory: URL
    let maxAge: TimeInterval
    let maxBytes: Int
    private let now: () -> Date
    private let lock = NSLock()
    private var items: [Item] = []
    private var nextSeq = 1

    init(directory: URL = defaultDirectory, maxAge: TimeInterval = defaultMaxAge, maxBytes: Int = defaultMaxBytes,
         now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.maxAge = maxAge
        self.maxBytes = maxBytes
        self.now = now
        load()
    }

    private var outbox: URL { directory.appendingPathComponent("outbox", isDirectory: true) }
    private var staging: URL { directory.appendingPathComponent("staging", isDirectory: true) }
    private func folder(_ id: String) -> URL { outbox.appendingPathComponent(id, isDirectory: true) }
    func fileURL(_ id: String) -> URL { folder(id).appendingPathComponent("file") }

    /// Where `prepare` writes a new item before `add` takes it.
    func stagingURL(_ id: String) -> URL { staging.appendingPathComponent(id) }

    /// Takes a prepared file into the outbox, oldest items out first to make
    /// room, and returns its header.
    func add(_ prepared: RelayRemoteMediaFile.Prepared, id: String, agent: String?, caption: String?) throws -> Media {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        var total = items.reduce(0) { $0 + $1.header.byteSize }
        while !items.isEmpty, total + prepared.byteSize > maxBytes {
            let oldest = items.removeFirst()
            total -= oldest.header.byteSize
            try? FileManager.default.removeItem(at: folder(oldest.header.mediaId))
        }
        let header = Media(seq: nextSeq, mediaId: id, agent: agent, kind: prepared.kind, mime: prepared.mime,
                           filename: prepared.filename, byteSize: prepared.byteSize, sha256: prepared.sha256,
                           caption: caption, width: prepared.width, height: prepared.height,
                           durationMs: prepared.durationMs, language: prepared.language, report: prepared.report)
        let item = Item(header: header, createdAt: now())
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: prepared.url, to: fileURL(id))
        try JSONEncoder().encode(item).write(to: folder(id).appendingPathComponent("item.json"), options: .atomic)
        nextSeq += 1
        items.append(item)
        return header
    }

    /// Every item still waiting, oldest first.
    func pending() -> [Media] {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        return items.map(\.header)
    }

    func header(_ id: String) -> Media? {
        lock.lock()
        defer { lock.unlock() }
        return items.first { $0.header.mediaId == id }?.header
    }

    /// The bytes of `part`, nil when the item or part is gone.
    func chunk(_ id: String, part: Int) -> Data? {
        guard let header = header(id), (0..<header.parts).contains(part),
              let handle = try? FileHandle(forReadingFrom: fileURL(id)) else { return nil }
        defer { try? handle.close() }
        let size = RelayRemoteProtocol.mediaChunkBytes
        guard (try? handle.seek(toOffset: UInt64(part * size))) != nil else { return nil }
        return try? handle.read(upToCount: size)
    }

    func remove(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        items.removeAll { $0.header.mediaId == id }
        try? FileManager.default.removeItem(at: folder(id))
    }

    private func pruneLocked() {
        let cutoff = now().addingTimeInterval(-maxAge)
        for item in items where item.createdAt < cutoff {
            try? FileManager.default.removeItem(at: folder(item.header.mediaId))
        }
        items.removeAll { $0.createdAt < cutoff }
    }

    /// Items from earlier runs, so media sent before a restart still goes out.
    private func load() {
        try? FileManager.default.removeItem(at: staging)
        let folders = (try? FileManager.default.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("item.json")),
                  let item = try? JSONDecoder().decode(Item.self, from: data),
                  item.header.mediaId == folder.lastPathComponent,
                  FileManager.default.fileExists(atPath: fileURL(item.header.mediaId).path) else {
                try? FileManager.default.removeItem(at: folder)
                continue
            }
            items.append(item)
        }
        items.sort { ($0.createdAt, $0.header.seq) < ($1.createdAt, $1.header.seq) }
        nextSeq = (items.map(\.header.seq).max() ?? 0) + 1
        pruneLocked()
    }
}

/// One phone connection's transfers (RR-588). The phone pulls: it answers a
/// `media` header with the first part it lacks and acknowledges each chunk,
/// and the Mac keeps at most `window` chunks ahead of it. A long transfer
/// therefore never queues more than a few chunks in front of the next
/// `speech` the helper copies to the phone. Pure state, tested directly.
struct RelayRemoteMediaTransfer {
    private struct Pull {
        /// Every part before this has reached the phone.
        var acked: Int
        /// The next part this connection sends.
        var sent: Int
    }

    let window: Int
    private var pulls: [String: Pull] = [:]

    init(window: Int = RelayRemoteProtocol.mediaWindow) {
        self.window = window
    }

    enum Outcome: Equatable {
        /// Send these parts now, in order.
        case send(Range<Int>)
        /// The phone holds the whole file and its checksum matched.
        case received
        /// The phone gave up on it, with its reason.
        case failed(String)
    }

    /// The phone's `media_ack` for an item of `parts` parts.
    mutating func receive(_ ack: MediaAck, parts: Int) -> Outcome {
        if ack.received {
            pulls[ack.mediaId] = nil
            return .received
        }
        guard let asked = ack.nextPart else {
            pulls[ack.mediaId] = nil
            return .failed(ack.reason ?? "unspecified")
        }
        let next = min(asked, parts)
        var pull = pulls[ack.mediaId] ?? Pull(acked: next, sent: next)
        if next > pull.acked {
            pull.acked = next
            pull.sent = max(pull.sent, next)
        } else if next < pull.acked {
            // A retry or a resume from further back: send again from there.
            pull = Pull(acked: next, sent: next)
        }
        let end = min(parts, pull.acked + window)
        let range = pull.sent..<max(pull.sent, end)
        pull.sent = range.upperBound
        pulls[ack.mediaId] = pull
        return .send(range)
    }

    mutating func forget(_ id: String) {
        pulls[id] = nil
    }

    /// Chunks sent and not yet acknowledged, for tests.
    func inFlight(_ id: String) -> Int {
        pulls[id].map { $0.sent - $0.acked } ?? 0
    }
}

/// What `relay_remote_send_media` reports.
enum RelayRemoteMediaDelivery: String, Equatable {
    /// A phone confirmed it with a matching checksum.
    case delivered
    /// A phone is receiving it; it stays in the outbox until confirmed.
    case sending
    /// No phone took it yet; it goes out when one connects.
    case queued
}

/// The agent side of RR-588: checks and prepares a file, puts it in the
/// outbox, offers it to every connected phone and waits briefly for one to
/// confirm it. `RelaySessionControlServer` installs `offer` and reports
/// progress through `pulled` and `delivered`.
final class RelayRemoteMedia: @unchecked Sendable {
    let outbox: RelayRemoteMediaOutbox
    let roots: [String]
    /// How long `send` waits for a connected phone to confirm an item.
    var deliveryWait: TimeInterval
    /// Offers a new item to every phone connected now; returns how many.
    var offer: (Media) -> Int = { _ in 0 }
    /// RR-635: called with each item's header and its prepared file the moment
    /// it enters the outbox, before any phone can confirm and remove it, so
    /// the Mac's own chat can keep a copy. Runs on the sending task's thread.
    var stored: (Media, URL) -> Void = { _, _ in }

    private let lock = NSLock()
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    /// Items a `send` is waiting on, and what the phones did with them.
    private var watching: Set<String> = []
    private var delivered: Set<String> = []
    private var pulled: Set<String> = []

    init(outbox: RelayRemoteMediaOutbox = RelayRemoteMediaOutbox(), roots: [String] = RelayRemoteMediaFile.allowedRoots(),
         deliveryWait: TimeInterval = 15) {
        self.outbox = outbox
        self.roots = roots
        self.deliveryWait = deliveryWait
    }

    struct Sent: Equatable {
        let delivery: RelayRemoteMediaDelivery
        let header: Media
    }

    func send(path: String, caption: String?, agent: String?) async throws -> Sent {
        let caption = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let caption, caption.count > RelayRemoteMediaFile.captionLimit {
            throw RelayRemoteMediaFile.Refusal("caption is \(caption.count) characters; keep it to \(RelayRemoteMediaFile.captionLimit).")
        }
        let id = UUID().uuidString.lowercased()
        let staged = outbox.stagingURL(id)
        let prepared: RelayRemoteMediaFile.Prepared
        do {
            prepared = try await RelayRemoteMediaFile.prepare(path: path, to: staged, roots: roots)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let header = try outbox.add(prepared, id: id, agent: agent, caption: caption?.isEmpty == false ? caption : nil)
        stored(header, outbox.fileURL(id))
        return await deliver(header)
    }

    /// RR-617: text the user can copy, sent as a `snippet` item through the
    /// same outbox, offer and confirmation as an image. `text` goes exactly as
    /// given, never trimmed, so what the phone copies is byte-identical.
    func send(_ snippet: RelayRemoteSnippet, agent: String?) async throws -> Sent {
        let id = UUID().uuidString.lowercased()
        let staged = outbox.stagingURL(id)
        let prepared: RelayRemoteMediaFile.Prepared
        do {
            prepared = try snippet.prepare(to: staged)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let header = try outbox.add(prepared, id: id, agent: agent, caption: snippet.title)
        stored(header, outbox.fileURL(id))
        return await deliver(header)
    }

    /// Offers a new item to the phones and waits briefly for one to confirm it.
    private func deliver(_ header: Media) async -> Sent {
        let id = header.mediaId
        NSLog("[RelayRemoteMedia] queued %@ (%@, %d bytes)", id, header.kind.rawValue, header.byteSize)
        _ = lock.withLock { watching.insert(id) }
        if offer(header) > 0 { await waitForDelivery(id) }
        let delivery: RelayRemoteMediaDelivery = lock.withLock {
            defer {
                watching.remove(id)
                delivered.remove(id)
                pulled.remove(id)
            }
            return delivered.contains(id) ? .delivered : pulled.contains(id) ? .sending : .queued
        }
        return Sent(delivery: delivery, header: header)
    }

    private func waitForDelivery(_ id: String) async {
        let wait = deliveryWait
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if delivered.contains(id) {
                lock.unlock()
                return continuation.resume()
            }
            waiters[id] = continuation
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in self?.wake(id) }
        }
    }

    private func wake(_ id: String) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: id)
        lock.unlock()
        waiter?.resume()
    }

    /// A phone asked for part of `id`.
    func pulled(_ id: String) {
        lock.lock()
        if watching.contains(id) { pulled.insert(id) }
        lock.unlock()
    }

    /// A phone confirmed `id`; it has left the outbox.
    func delivered(_ id: String) {
        lock.lock()
        if watching.contains(id) { delivered.insert(id) }
        lock.unlock()
        wake(id)
    }
}

/// RR-617: a snippet `send_snippet` checked and ready for the outbox: the
/// text exactly as the agent gave it, a short title and a language.
struct RelayRemoteSnippet: Equatable {
    static let maxBytes = RelayRemoteProtocol.maxSnippetBytes
    static let titleLimit = 80
    static let languageLimit = 32
    static let mime = "text/plain; charset=utf-8"
    static let filename = "snippet.txt"

    let text: String
    let title: String?
    let language: String?
    /// RR-642: what a command printed, as the chat's parts; sent only when
    /// it leaves the `media` frame room to spare.
    var report: CommandReport?
    static let reportLimit = 32 * 1024

    /// Refuses empty or oversized text, a long title, or a language that is
    /// not a short name such as `bash`. Title and language are trimmed and
    /// dropped when empty; the text is kept exactly.
    init(text: String, title: String?, language: String?) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RelayRemoteMediaFile.Refusal("text is empty. Send the command, code or text the user should copy.")
        }
        let bytes = text.utf8.count
        guard bytes <= Self.maxBytes else {
            throw RelayRemoteMediaFile.Refusal(
                "text is \(bytes) bytes; a snippet can be at most \(Self.maxBytes) bytes (64 KB). Split it into several snippets.")
        }
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, title.count > Self.titleLimit {
            throw RelayRemoteMediaFile.Refusal("title is \(title.count) characters; keep it to \(Self.titleLimit), such as \"Uninstall command\".")
        }
        if let title, title.contains(where: \.isNewline) {
            throw RelayRemoteMediaFile.Refusal("title must be one line.")
        }
        let language = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let language, !language.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+#-_."))
            guard language.count <= Self.languageLimit, language.unicodeScalars.allSatisfy(allowed.contains) else {
                throw RelayRemoteMediaFile.Refusal("language must be a short name such as bash, swift or json.")
            }
        }
        self.text = text
        self.title = title?.isEmpty == false ? title : nil
        self.language = language?.isEmpty == false ? language : nil
    }

    /// Writes the text as UTF-8 to `destination`, the outbox's staging file.
    func prepare(to destination: URL) throws -> RelayRemoteMediaFile.Prepared {
        let data = Data(text.utf8)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return RelayRemoteMediaFile.Prepared(
            url: destination, kind: .snippet, mime: Self.mime, filename: Self.filename, byteSize: data.count,
            sha256: try RelayRemoteMediaFile.sha256(of: destination), width: nil, height: nil, durationMs: nil,
            language: language,
            report: report.flatMap { (try? JSONEncoder().encode($0).count).map { $0 <= Self.reportLimit } == true ? $0 : nil })
    }
}
