import Darwin
import XCTest
@testable import relay_runner

/// The voice services send state updates without retrying: a full socket
/// drops them, and a lost "idle" left the speaking overlay up (user, 2026-12-16).
final class StateEventBusBufferTests: XCTestCase {
    func testABurstOfStateUpdatesFitsWhileTheAppIsBusy() throws {
        let path = NSTemporaryDirectory() + "seb-\(getpid()).sock"
        unlink(path)
        defer { unlink(path) }
        let receiver = socket(AF_UNIX, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(receiver, 0)
        defer { close(receiver) }
        var address = Self.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(receiver, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertTrue(StateEventBus.enlargeReceiveBuffer(receiver))

        // Nothing reads meanwhile, as when the main thread is busy.
        let update = Data(#"{"source":"tts","state":"preparing","text":"\#(String(repeating: "w", count: 1_800))"}"#.utf8)
        var sent = 0
        for _ in 0..<100 {
            let sender = socket(AF_UNIX, SOCK_DGRAM, 0)
            let result = update.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(sender, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
            }
            close(sender)
            if result == update.count { sent += 1 }
        }
        XCTAssertEqual(sent, 100, "every update is queued; the default 4 KB held two of these")
    }

    private static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            path.withCString { _ = memcpy(pointer, $0, strlen($0) + 1) }
        }
        return address
    }
}
