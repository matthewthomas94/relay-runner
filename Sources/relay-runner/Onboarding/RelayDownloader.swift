import CryptoKit
import Foundation

/// RR-570: one file Relay Runner fetches during setup, pinned by size and
/// SHA-256 so nothing unverified is ever placed.
struct RelayDownloadFile: Equatable, Sendable {
    let name: String
    let url: URL
    let destination: URL
    let size: Int64
    let sha256: String

    /// Bytes land here and are renamed into place only once they verify.
    var partial: URL {
        destination.deletingLastPathComponent().appendingPathComponent(destination.lastPathComponent + ".download")
    }
}

enum RelayDownloadError: LocalizedError, Equatable {
    case insufficientDisk(needed: Int64, available: Int64)
    case checksumMismatch(String)
    case server(String, status: Int)
    /// RR-571: `reason` is the cause setup reports, from the error underneath.
    case network(String, detail: String, reason: SetupFailureReason = .noNetwork)

    var errorDescription: String? {
        switch self {
        case .insufficientDisk(let needed, let available):
            return "This download needs \(RelayDownloadError.size(needed)) of free space, and this Mac has "
                + "\(RelayDownloadError.size(available)) free. Free up some space, then retry."
        case .checksumMismatch(let name):
            return "\(name) didn't match its expected checksum after downloading twice. Retry."
        case .server(let name, let status):
            return "The server refused \(name) (HTTP \(status)). Retry."
        case .network(let name, let detail, _):
            return "\(name) couldn't be downloaded: \(detail) Check the internet connection, then retry; "
                + "the download continues from where it stopped."
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

/// Downloads setup files in the app: the system proxy, resume with HTTP
/// ranges, connect and stall timeouts, a free-space check before any byte,
/// a SHA-256 check and an atomic rename into place.
final class RelayDownloader: @unchecked Sendable {
    struct Policy: Sendable {
        /// No response within this long cancels the attempt.
        var connectTimeout: TimeInterval = 30
        /// No bytes for this long cancels the attempt (URLSession's idle timeout).
        var stallTimeout: TimeInterval = 60
        /// Attempts in a row that fail without adding a byte before giving up.
        var maxFailuresWithoutProgress = 8
        /// Waits between attempts; the last repeats.
        var retryDelays: [TimeInterval] = [1, 2, 4, 8, 15, 30]
        /// A file that fails its checksum is fetched again from the start this many times.
        var checksumRetries = 1
    }

    private let configuration: URLSessionConfiguration
    private let policy: Policy
    private let availableCapacity: @Sendable (URL) -> Int64?
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    init(
        configuration: URLSessionConfiguration = RelayDownloader.sessionConfiguration(),
        policy: Policy = Policy(),
        availableCapacity: @escaping @Sendable (URL) -> Int64? = RelayDownloader.availableCapacity,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
            try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
        }
    ) {
        self.configuration = configuration
        self.policy = policy
        self.availableCapacity = availableCapacity
        self.sleep = sleep
    }

    /// The default configuration leaves `connectionProxyDictionary` nil, so
    /// requests use the proxy set in System Settings (including PAC files),
    /// which curl ignored. Nothing is cached: the files are hundreds of MB.
    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = 7 * 24 * 60 * 60
        return configuration
    }

    static let availableCapacity: @Sendable (URL) -> Int64? = { directory in
        var url = directory
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Bytes already on disk for `files`: verified files count in full,
    /// partial ones by their size. Without `countingPlaced`, only partial
    /// bytes count, as when every file is fetched again.
    static func bytesOnDisk(_ files: [RelayDownloadFile], countingPlaced: Bool = true) -> Int64 {
        files.reduce(0) { sum, file in
            if countingPlaced, let size = fileSize(file.destination), size == file.size { return sum + file.size }
            return sum + min(file.size, fileSize(file.partial) ?? 0)
        }
    }

    /// Ensures every file is in place and verified. `progress` receives the
    /// bytes on disk across all files, from any thread. RR-620: `redownload`
    /// fetches every file again; one in place stays until its new copy
    /// verifies and replaces it.
    func download(
        _ files: [RelayDownloadFile],
        redownload: Bool = false,
        progress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) async throws {
        var pending: [RelayDownloadFile] = []
        for file in files {
            try Task.checkCancellation()
            if redownload {
                pending.append(file)
                continue
            }
            if Self.fileSize(file.destination) == file.size, Self.sha256(of: file.destination) == file.sha256 {
                continue
            }
            // A file in place that fails the check is fetched again.
            try? FileManager.default.removeItem(at: file.destination)
            pending.append(file)
        }
        guard !pending.isEmpty else {
            progress(Self.bytesOnDisk(files))
            return
        }

        let needed = pending.reduce(Int64(0)) { sum, file in
            sum + file.size - min(file.size, Self.fileSize(file.partial) ?? 0)
        }
        if let directory = pending.first?.destination.deletingLastPathComponent(),
           let available = availableCapacity(directory), available < needed {
            throw RelayDownloadError.insufficientDisk(needed: needed, available: available)
        }

        let done = files.filter { !pending.contains($0) }.reduce(Int64(0)) { $0 + $1.size }
        var completed = done
        progress(done + Self.bytesOnDisk(pending, countingPlaced: false))
        for file in pending {
            let base = completed
            try await fetch(file) { onDisk in progress(base + onDisk) }
            completed += file.size
        }
        progress(completed)
    }

    // MARK: - One file

    private func fetch(_ file: RelayDownloadFile, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let folder = file.destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // RR-571: a folder macOS won't let us write is reported as such, not
        // retried as a network failure.
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: folder.path])
        }
        var failures = 0
        var checksumFailures = 0
        while true {
            try Task.checkCancellation()
            var offset = Self.fileSize(file.partial) ?? 0
            if offset > file.size {
                try? FileManager.default.removeItem(at: file.partial)
                offset = 0
            }
            if offset < file.size {
                do {
                    try await attempt(file, offset: offset, progress: progress)
                } catch let error as RelayDownloadError {
                    throw error
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
                    throw CancellationError()
                } catch {
                    if (Self.fileSize(file.partial) ?? 0) > offset { failures = 0 }
                    failures += 1
                    let reason = SetupFailureReason(downloadError: error)
                    // RR-571: waiting doesn't free disk space or grant access.
                    let local = reason == .diskFull || reason == .permissionDenied
                    guard failures < policy.maxFailuresWithoutProgress, !local else {
                        throw RelayDownloadError.network(file.name, detail: Self.describe(error), reason: reason)
                    }
                    try await sleep(retryDelay(failures))
                    continue
                }
            }
            let size = Self.fileSize(file.partial) ?? 0
            guard size == file.size else {
                // The server ended early without an error; resume from here.
                if size > offset { failures = 0 }
                failures += 1
                guard failures < policy.maxFailuresWithoutProgress else {
                    throw RelayDownloadError.network(file.name, detail: "The download ended early.")
                }
                try await sleep(retryDelay(failures))
                continue
            }
            guard Self.sha256(of: file.partial) == file.sha256 else {
                try? FileManager.default.removeItem(at: file.partial)
                checksumFailures += 1
                guard checksumFailures <= policy.checksumRetries else {
                    throw RelayDownloadError.checksumMismatch(file.name)
                }
                progress(0)
                continue
            }
            // rename(2) replaces the destination atomically on the same volume.
            guard rename(file.partial.path, file.destination.path) == 0 else {
                let code = errno
                throw RelayDownloadError.network(
                    file.name,
                    detail: String(cString: strerror(code)),
                    reason: SetupFailureReason(downloadError: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO))
                )
            }
            progress(file.size)
            return
        }
    }

    private func retryDelay(_ failures: Int) -> TimeInterval {
        guard let last = policy.retryDelays.last else { return 0 }
        return failures - 1 < policy.retryDelays.count ? policy.retryDelays[failures - 1] : last
    }

    /// One request: a range from `offset` when bytes are already on disk.
    private func attempt(
        _ file: RelayDownloadFile,
        offset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var request = URLRequest(url: file.url)
        request.timeoutInterval = policy.stallTimeout
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        let configuration = configuration.copy() as! URLSessionConfiguration
        configuration.timeoutIntervalForRequest = policy.stallTimeout
        let delegate = AttemptDelegate(file: file, offset: offset, progress: progress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.begin(task: task, connectTimeout: policy.connectTimeout, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func describe(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "The connection timed out."
            case .notConnectedToInternet, .networkConnectionLost: return "The internet connection was lost."
            case .cannotFindHost, .dnsLookupFailed: return "The server couldn't be found."
            default: break
            }
        }
        return error.localizedDescription
    }

    // MARK: - Files

    static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Streams one response to the partial file. A 206 whose range starts at
/// the bytes on disk appends; a 200 starts the file again.
private final class AttemptDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: RelayDownloadFile
    private let offset: Int64
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var completed = false
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var reported: Int64 = 0
    private var responded = false
    private var failure: Error?

    init(file: RelayDownloadFile, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.offset = offset
        self.progress = progress
        // An attempt that never gets a response still reports the bytes on disk.
        written = offset
        reported = offset
    }

    func begin(task: URLSessionDataTask, connectTimeout: TimeInterval, continuation: CheckedContinuation<Void, Error>) {
        // A request cancelled before it began has completed already, and
        // nothing else would answer.
        let alreadyCompleted = lock.withLock {
            if !completed { self.continuation = continuation }
            return completed
        }
        guard !alreadyCompleted else {
            continuation.resume(throwing: URLError(.cancelled))
            return
        }
        task.resume()
        DispatchQueue.global().asyncAfter(deadline: .now() + connectTimeout) { [weak self, weak task] in
            guard let self, !self.lock.withLock({ self.responded }) else { return }
            self.lock.withLock { self.failure = self.failure ?? URLError(.timedOut) }
            task?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        responded = true
        lock.unlock()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let start: Int64
        switch status {
        case 206 where Self.rangeStart(response) == offset:
            start = offset
        case 200:
            // The server sent the whole file: start it again.
            start = 0
        case 206, 416:
            // A range other than the one asked for, or none the server can
            // satisfy: the partial file is no use, so the next attempt starts again.
            try? FileManager.default.removeItem(at: file.partial)
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        case 408, 429, 500...599:
            fail(URLError(.badServerResponse))
            completionHandler(.cancel)
            return
        default:
            fail(RelayDownloadError.server(file.name, status: status))
            completionHandler(.cancel)
            return
        }
        do {
            if !FileManager.default.fileExists(atPath: file.partial.path) {
                FileManager.default.createFile(atPath: file.partial.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: file.partial)
            try handle.truncate(atOffset: UInt64(start))
            try handle.seek(toOffset: UInt64(start))
            lock.withLock {
                self.handle = handle
                self.written = start
            }
            progress(start)
            completionHandler(.allow)
        } catch {
            fail(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard let handle else {
            lock.unlock()
            return
        }
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            failure = failure ?? error
            lock.unlock()
            dataTask.cancel()
            return
        }
        let current = written
        let report = current - reported >= 1 << 20
        if report { reported = current }
        lock.unlock()
        if report { progress(current) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil
        completed = true
        let current = written
        let result = failure ?? error
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        progress(current)
        if let result {
            continuation?.resume(throwing: result)
        } else {
            continuation?.resume()
        }
    }

    private func fail(_ error: Error) {
        lock.withLock { failure = failure ?? error }
    }

    /// The first byte of `Content-Range: bytes <start>-<end>/<total>`.
    static func rangeStart(_ response: URLResponse) -> Int64? {
        guard let value = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
              value.hasPrefix("bytes ") else { return nil }
        return value.dropFirst(6).split(separator: "-").first.flatMap { Int64($0) }
    }
}
