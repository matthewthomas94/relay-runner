import Foundation
import TrueWhisper

/// The connection to one running lip-reading service. Production talks to
/// `relay-lipread`; tests inject a stand-in.
///
/// Set the handlers before `start()`. They are called on another thread than
/// the one calling in, in the order the service sent the events.
protocol LipReadingTransport: AnyObject {
    /// One event of docs/specs/lipread-service-protocol.md.
    var onEvent: (([String: Any]) -> Void)? { get set }
    /// The service is gone or never came up. Not called after `stop()`.
    var onClose: (() -> Void)? { get set }
    func start() throws
    func send(request: [String: Any])
    func send(frame: SentenceFrame)
    func stop()
}

/// The sentence model's files, as `rust/relay-lipread/src/files.rs` checks them.
enum LipReadingModel {
    static let files: [(name: String, bytes: Int)] = [
        ("encoder.safetensors", 686_293_816),
        ("decoder.safetensors", 114_976_376),
        ("manifest.json", 1_030),
        ("dict.wrd.txt", 9_801),
    ]

    static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["RELAY_LIPREAD_MODEL_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/relay-runner/models/lipread", isDirectory: true)
    }

    /// Every file is there in full. A partial download is not installed.
    static func isInstalled(in directory: URL = directory()) -> Bool {
        files.allSatisfy { file in
            let path = directory.appendingPathComponent(file.name).resolvingSymlinksInPath().path
            let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int
            return size == file.bytes
        }
    }
}

/// Client messages of docs/specs/lipread-service-protocol.md.
enum LipReadingWire {
    static func request(_ request: [String: Any]) -> Data {
        let payload = (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
        return header(type: 0, length: payload.count) + payload
    }

    /// Everything of a frame message but the pixels, which follow it.
    static func frameHeader(_ frame: SentenceFrame) -> Data {
        var data = header(type: 1, length: 64 + frame.luma.count)
        append(UInt64(max(0, frame.time * 1_000_000)), to: &data)
        append(UInt32(frame.width), to: &data)
        append(UInt32(frame.height), to: &data)
        append(UInt32(frame.anchors == nil ? 0 : 1), to: &data)
        var face = [Double](repeating: 0, count: 11)
        if let anchors = frame.anchors {
            face = [anchors.rightEye, anchors.leftEye, anchors.noseBase, anchors.mouth]
                .flatMap { point -> [Double] in [point.x, point.y] }
            face += [anchors.lipOpening, anchors.mouthWidth, anchors.eyeDistance]
        }
        for value in face { append(Float(value).bitPattern, to: &data) }
        return data
    }

    private static func header(type: UInt8, length: Int) -> Data {
        var data = Data()
        append(UInt32(length), to: &data)
        data.append(type)
        return data
    }

    private static func append<Value: FixedWidthInteger>(_ value: Value, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

/// Runs `relay-lipread serve` and holds its one connection. The service exits
/// when that connection closes, so it never outlives the app.
final class LipReadingProcess: LipReadingTransport {
    static let binaryName = "relay-lipread"
    /// A service that takes no data for this long is given up on.
    private static let sendTimeoutSeconds = 5

    struct MissingBinary: Error {}

    var onEvent: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?

    private let binary: URL?
    private let environment: [String: String]
    private let process = Process()
    private let socketPath = NSTemporaryDirectory() + "relay-lipread-\(UUID().uuidString.prefix(8)).sock"
    /// Held while a message is written, so messages never mix.
    private let writeLock = NSLock()
    /// Requests made before the service listened. Frames are dropped until then.
    private var queued: [Data] = []
    /// Guards `descriptor` and `stopped`; never held during I/O.
    private let stateLock = NSLock()
    private var descriptor: Int32 = -1
    private var stopped = false

    init(binary: URL? = LipReadingProcess.binaryURL(), environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.binary = binary
        self.environment = environment
    }

    /// The bundled service beside the app's executable, else in development
    /// the one in `RELAY_RUST_BIN_DIR`.
    static func binaryURL(
        bundled: String = ProcessManager.bundledBinary(binaryName),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        var candidates = [bundled]
        if let folder = environment["RELAY_RUST_BIN_DIR"], !folder.isEmpty {
            candidates.append(URL(fileURLWithPath: folder).appendingPathComponent(binaryName).path)
        }
        return candidates.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    func start() throws {
        guard let binary else { throw MissingBinary() }
        process.executableURL = binary
        process.arguments = ["serve", "--socket", socketPath]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        try process.run()
        Thread.detachNewThread { [self] in run() }
    }

    func send(request: [String: Any]) {
        let message = LipReadingWire.request(request)
        writeLock.lock()
        defer { writeLock.unlock() }
        let fd = currentDescriptor
        if fd >= 0 { write([message], to: fd) } else { queued.append(message) }
    }

    func send(frame: SentenceFrame) {
        let header = LipReadingWire.frameHeader(frame)
        writeLock.lock()
        defer { writeLock.unlock() }
        let fd = currentDescriptor
        if fd >= 0 { write([header, frame.luma], to: fd) }
    }

    func stop() {
        stateLock.lock()
        let first = !stopped
        stopped = true
        // Ends the reader and any write in progress; `run` closes it.
        if descriptor >= 0 { shutdown(descriptor, SHUT_RDWR) }
        stateLock.unlock()
        guard first, process.isRunning else { return }
        process.terminate()
        // A model stuck in the GPU driver must not keep its memory.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    // MARK: - The connection's own thread

    private func run() {
        if let fd = connect() {
            writeLock.lock()
            let requests = queued
            queued = []
            stateLock.lock()
            descriptor = stopped ? -1 : fd
            stateLock.unlock()
            write(requests, to: fd)
            writeLock.unlock()
            if !isStopped { readEvents(from: fd) }
            stateLock.lock()
            descriptor = -1
            stateLock.unlock()
            // No writer may still be using the number when it is freed.
            writeLock.lock()
            close(fd)
            writeLock.unlock()
        }
        unlink(socketPath)
        if !isStopped { onClose?() }
    }

    /// Waits until the service listens. Nil when it exits or is stopped first.
    private func connect() -> Int32? {
        while !isStopped, process.isRunning {
            if let fd = openSocket() { return fd }
            usleep(10_000)
        }
        return nil
    }

    private func openSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // Another child of the app must not hold the connection open.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Self.sendTimeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            target.copyBytes(from: socketPath.utf8.prefix(target.count - 1))
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private func readEvents(from fd: Int32) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            pending.append(contentsOf: chunk[..<count])
            while let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = pending[pending.startIndex..<end]
                pending = Data(pending[pending.index(after: end)...])
                if let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], !isStopped {
                    onEvent?(event)
                }
            }
        }
    }

    /// Writes whole messages. A failure ends the connection, which the reader
    /// notices. The caller holds `writeLock`.
    private func write(_ parts: [Data], to fd: Int32) {
        for part in parts {
            let complete = part.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let count = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            guard complete else {
                shutdown(fd, SHUT_RDWR)
                return
            }
        }
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private var currentDescriptor: Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return descriptor
    }
}
