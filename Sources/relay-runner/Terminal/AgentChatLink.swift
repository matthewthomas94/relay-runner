import Darwin
import Foundation
import RelayRemoteProtocol

/// What the chat needs from the bridge: a way in for a typed turn and a
/// control, and the frames that come back.
protocol AgentChatLinking: AnyObject {
    /// Frames from the bridge, delivered on the main queue.
    var onFrame: ((Frame) -> Void)? { get set }
    /// Sends a frame, connecting first when needed; false when the bridge
    /// could not be reached.
    @discardableResult
    func send(_ frame: Frame) -> Bool
    /// Connects when a bridge is there, so replies arrive before anything is sent.
    func connectIfNeeded()
    func close()
}

/// RR-556: the chat's connection to the voice bridge, over the bridge's own
/// Relay Remote socket (`/tmp/relay_remote-<uid>.sock`, docs/specs/relay-remote.md).
///
/// A message typed in the chat is sent exactly as a Relay Remote typed
/// message is: an `utterance` frame naming its agent. The bridge gives it a
/// Relay command, puts it in the intent inbox and delivers it to that agent's
/// session, so ordering, claims, the messenger and replies behave as they do
/// for a phone turn. Stop is the phone's `interrupt` control for that agent.
///
/// The chat joins as a device with Remote mode off. It never becomes the
/// speech sink, so the Mac's microphone and voice are untouched; the bridge
/// mirrors each spoken reply to it as text.
final class AgentChatLink: AgentChatLinking {
    /// This Mac's chat as a bridge device. The app ignores its
    /// `remote_device` events, so it never reads as a paired phone.
    static let deviceID = "mac-workspace-chat"
    static let deviceName = "Workspace chat"
    /// RR-574: the per-account path the bridge listens on.
    static let socketPath = RelayRuntimePath.remoteSocket

    var onFrame: ((Frame) -> Void)?

    private let path: String
    private let queue = DispatchQueue(label: "relay-runner.agent-chat-link")
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffer = Data()

    init(path: String = AgentChatLink.socketPath) {
        self.path = path
    }

    deinit { close() }

    func connectIfNeeded() {
        queue.async { [weak self] in _ = self?.connected() }
    }

    @discardableResult
    func send(_ frame: Frame) -> Bool {
        guard let line = try? FrameCodec.encode(frame) else { return false }
        return queue.sync {
            guard connected() else { return false }
            if write(line) { return true }
            // The bridge restarted: one fresh connection, then give up.
            disconnect()
            return connected() && write(line)
        }
    }

    func close() {
        queue.sync { disconnect() }
    }

    // MARK: On the link's queue

    private func connected() -> Bool {
        if fd >= 0 { return true }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(descriptor)
            return false
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count) { destination in
                bytes.withUnsafeBufferPointer { _ = memcpy(destination, $0.baseAddress!, bytes.count) }
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(descriptor)
            return false
        }
        // A bridge that went away must fail the write, not kill the app.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        fd = descriptor
        buffer = Data()

        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        reader.setEventHandler { [weak self] in self?.readAvailable(from: descriptor) }
        reader.setCancelHandler { Darwin.close(descriptor) }
        source = reader
        reader.resume()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let hello = Hello(deviceId: Self.deviceID, deviceName: Self.deviceName, appVersion: version,
                          remoteMode: false)
        guard let line = try? FrameCodec.encode(.hello(hello)), write(line) else {
            disconnect()
            return false
        }
        return true
    }

    private func disconnect() {
        // Cancelling the source closes the descriptor.
        source?.cancel()
        source = nil
        fd = -1
        buffer = Data()
    }

    private func write(_ data: Data) -> Bool {
        guard fd >= 0 else { return false }
        return data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 {
                    sent += count
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func readAvailable(from descriptor: Int32) {
        guard descriptor == fd else { return }
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let count = Darwin.read(descriptor, &chunk, chunk.count)
        guard count > 0 else {
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            disconnect()
            return
        }
        buffer.append(chunk, count: count)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            guard let frame = try? FrameCodec.decode(line) else { continue }
            // Each spoken frame is shown, not played, so it is done at once.
            if case .speech(let speech) = frame,
               let ack = try? FrameCodec.encode(.ack(Ack(seq: speech.seq, played: true))) {
                _ = write(ack)
            }
            DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
        }
        // A line longer than any frame is not this protocol.
        if buffer.count > RelayRemoteProtocol.maxLineBytes * 2 { disconnect() }
    }
}
