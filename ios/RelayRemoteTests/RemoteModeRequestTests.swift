import Foundation
import Network
import RelayRemoteKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// A scripted Mac link: the test delivers frames and reads what the phone sent.
private final class ScriptedLink: RemoteConnection, RemoteTransport, @unchecked Sendable {
    let lines: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let lock = NSLock()
    private var sent: [Data] = []

    init() {
        (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    }

    func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection { self }
    func send(_ line: Data) { lock.withLock { sent.append(line) } }
    func close() { continuation.finish() }
    func deliver(_ frame: Frame) { continuation.yield(try! FrameCodec.encode(frame).dropLast()) }
    var sentFrames: [Frame] { lock.withLock { sent }.compactMap { try? FrameCodec.decode($0) } }
}

/// RR-645: the Mac's session wheel turns the phone's Remote mode on or off.
@MainActor
final class RemoteModeRequestTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var keychain: KeychainStore!

    override func setUp() async throws {
        suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        keychain = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? keychain.delete("device-key.ed25519")
        try? keychain.delete("device-key.secure-enclave-p256")
    }

    func testTheAppObeysTheMacKeepsThePreferenceAndAnswers() async throws {
        let model = AppModel(remoteModePreference: RemoteModePreference(defaults: defaults))
        XCTAssertTrue(model.remoteMode)
        let key = try DeviceKeyStore.loadOrCreate(in: keychain)
        let configuration = SessionConfiguration(
            deviceID: "phone-1", deviceName: "iPhone", appVersion: "0.1",
            credentials: SSHCredentials(user: "me", privateKey: key.privateKey,
                                        pinnedHostKeys: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"]),
            remoteMode: model.remoteMode)
        let link = ScriptedLink()
        let environment = SessionEnvironment(
            now: { 0 }, sleep: { _, _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            random: { $0.upperBound }, wallClock: { 0 })
        let session = RemoteSession(configuration: configuration, transport: link,
                                    endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]),
                                    environment: environment, log: .silent)
        model.obeyRemoteModeRequests(from: session)
        session.start()
        defer { session.stop() }
        await eventually { link.sentFrames.contains { if case .hello = $0 { true } else { false } } }
        link.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, resumedFrom: nil, dropped: false)))
        await eventually { session.state == .connected }

        func answers() -> [Bool] {
            link.sentFrames.compactMap { if case .remoteMode(let mode) = $0 { mode.enabled } else { nil } }
        }
        link.deliver(.remoteModeRequest(RemoteModeRequest(enabled: false)))
        await eventually { answers() == [false] }
        XCTAssertFalse(model.remoteMode, "The switch follows the Mac")
        XCTAssertFalse(session.remoteMode)
        XCTAssertFalse(AppModel(remoteModePreference: RemoteModePreference(defaults: defaults)).remoteMode,
                       "The choice is kept")

        link.deliver(.remoteModeRequest(RemoteModeRequest(enabled: true)))
        await eventually { answers() == [false, true] }
        XCTAssertTrue(model.remoteMode)
        XCTAssertTrue(AppModel(remoteModePreference: RemoteModePreference(defaults: defaults)).remoteMode)
        XCTAssertNotNil(link.sentFrames.lazy.compactMap { if case .remoteMode(let mode) = $0 { mode } else { nil } }
            .first.flatMap { UUID(uuidString: $0.clientId) }, "A normal remote_mode frame")
    }

    private func eventually(timeout: Double = 3, file: StaticString = #filePath, line: UInt = #line,
                            _ condition: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("condition not met in \(timeout)s", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}
