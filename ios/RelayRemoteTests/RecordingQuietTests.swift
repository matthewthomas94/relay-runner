import Foundation
import Network
import RelayRemoteKit
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// RR-673: nothing speaks on the phone, and Play is refused, while a note is
/// recorded here or on the Mac. No reply here is given audio, so nothing sounds.
@MainActor
final class RecordingQuietTests: XCTestCase {
    private var keychain: KeychainStore!
    private var link: ScriptedLink!
    private var session: RemoteSession!
    private var voice: VoiceController!

    override func setUp() async throws {
        keychain = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
        let key = try DeviceKeyStore.loadOrCreate(in: keychain)
        link = ScriptedLink()
        let environment = SessionEnvironment(
            now: { 0 }, sleep: { _, _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) },
            random: { $0.upperBound }, wallClock: { 0 })
        session = RemoteSession(
            configuration: SessionConfiguration(
                deviceID: "phone-1", deviceName: "iPhone", appVersion: "0.1",
                credentials: SSHCredentials(user: "me", privateKey: key.privateKey,
                                            pinnedHostKeys: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"])),
            transport: link, endpoints: StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)]),
            environment: environment, log: .silent)
        voice = VoiceController(session: session)
        session.onInbound = { [voice] in voice!.receive($0) }
    }

    override func tearDown() async throws {
        voice.shutdown()
        session.stop()
        try? keychain.delete("device-key.ed25519")
        try? keychain.delete("device-key.secure-enclave-p256")
    }

    private func reply(_ seq: Int) -> Frame {
        .speech(Speech(seq: seq, kind: .final, source: .orchestrator, text: "Reply \(seq)", spokenBy: .phone,
                       audio: true))
    }

    func testPlayAndReplayAreRefusedWhileThisPhoneRecords() {
        session.setRecording(startedAt: .now)
        voice.syncQuiet()
        voice.receive(reply(1))
        XCTAssertFalse(voice.isSpeaking)
        XCTAssertEqual(voice.waitingSeqs, [1])

        voice.play(seq: 1, skipping: [])
        XCTAssertTrue(voice.isPlayRefused, "the dock says Taking notes")
        XCTAssertFalse(voice.play())
        XCTAssertFalse(voice.replay(agent: "puck"))
        XCTAssertFalse(voice.isSpeaking)
        XCTAssertFalse(voice.isPreparing)

        // Saved: the reply waits for Play, and the next one starts by itself.
        session.setRecording(startedAt: nil)
        voice.syncQuiet()
        XCTAssertFalse(voice.isPlayRefused)
        XCTAssertFalse(voice.isSpeaking)
        XCTAssertEqual(voice.waitingSeqs, [1])
        voice.receive(reply(2))
        XCTAssertEqual(voice.currentSeq, 2)
        voice.stop()
        XCTAssertEqual(voice.waitingSeqs, [1])
    }

    func testTheMacsRecordingKeepsThePhoneSilentToo() async {
        session.start()
        await eventually { link.sentFrames.contains { if case .hello = $0 { true } else { false } } }
        link.deliver(.welcome(Welcome(sessionState: "running", serverSeq: 0, resumedFrom: nil, dropped: false)))
        link.deliver(.sessionState(SessionState(appRunning: true, session: .ready, recording: true)))
        link.deliver(reply(1))
        await eventually { voice.waitingSeqs == [1] }
        XCTAssertFalse(voice.isSpeaking)
        XCTAssertFalse(voice.replay(agent: "puck"))
        XCTAssertFalse(link.sentFrames.contains { if case .control = $0 { true } else { false } },
                       "a refused Replay does not reach the Mac")

        link.deliver(.sessionState(SessionState(appRunning: true, session: .ready)))
        await eventually { !voice.isPlayRefused }
        link.deliver(reply(2))
        await eventually { voice.currentSeq == 2 }
        voice.stop()
    }

    /// Another phone records, which only the Mac knows.
    func testTheMacsRefusalIsShown() {
        XCTAssertTrue(voice.replay(agent: "puck"))
        XCTAssertTrue(voice.isPreparing)
        voice.receive(.error(ErrorFrame(code: "taking_notes", message: "Taking notes")))
        XCTAssertTrue(voice.isPlayRefused)
        XCTAssertFalse(voice.isPreparing)
    }

    func testTheLaunchFlagStandsInForTheRecorder() {
        XCTAssertTrue(LaunchOptions(arguments: ["RelayRemote", "--recording-note"]).recordsNote)
        XCTAssertFalse(LaunchOptions(arguments: ["RelayRemote"]).recordsNote)
    }

    private func eventually(timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line,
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
