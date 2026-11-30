import CryptoKit
import RelayRemoteKit
import XCTest
@testable import RelayRemote

/// Runs hosted in the app on the simulator, so the Info.plist and Keychain
/// are the app's own.
final class AppTests: XCTestCase {
    func testInfoPlistDeclaresUsageStringsAndBonjourServices() {
        let info = Bundle.main.infoDictionary ?? [:]
        for key in ["NSMicrophoneUsageDescription",
                    "NSLocalNetworkUsageDescription", "NSCameraUsageDescription"] {
            XCTAssertFalse((info[key] as? String ?? "").isEmpty, key)
        }
        XCTAssertNil(info["NSSpeechRecognitionUsageDescription"],
                     "SpeechTranscriber needs only the microphone; nothing uses SFSpeechRecognizer")
        XCTAssertEqual(info["NSBonjourServices"] as? [String], ["_ssh._tcp"])
        XCTAssertEqual(info["UIBackgroundModes"] as? [String], ["audio"],
                       "audio keeps a reply playing with the screen locked; the session is active only while recording or playing")
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Relay Remote")
    }

    func testDeviceKeyAndPairingLiveInTheKeychain() throws {
        let store = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
        defer {
            for account in ["device-key.ed25519", "device-key.secure-enclave-p256", "paired-mac"] {
                try? store.delete(account)
            }
        }
        let key = try DeviceKeyStore.loadOrCreate(in: store)
        let reloaded = try DeviceKeyStore.loadOrCreate(in: store)
        XCTAssertEqual(reloaded.openSSHPublicKey, key.openSSHPublicKey)
        XCTAssertEqual(key.kind, SecureEnclave.isAvailable ? .secureEnclaveP256 : .ed25519)

        let pairing = PairingStore(store: store)
        let mac = PairedMac(deviceID: "phone-1", deviceName: "iPhone", user: "me", hosts: ["Mac.local"], port: 22,
                            hostKeyFingerprints: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"])
        try pairing.save(mac)
        XCTAssertEqual(pairing.load(), mac)
    }

    @MainActor
    func testRemoteModeSwitchDefaultsOnAndPersists() throws {
        let suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(remoteModePreference: RemoteModePreference(defaults: defaults))
        XCTAssertTrue(model.remoteMode)
        model.remoteMode = false
        XCTAssertFalse(AppModel(remoteModePreference: RemoteModePreference(defaults: defaults)).remoteMode)
    }

    @MainActor
    func testPlaybackModeDefaultsToAutoPlayAndPersists() throws {
        let suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preference = PlaybackModePreference(defaults: defaults)
        let model = AppModel(remoteModePreference: RemoteModePreference(defaults: defaults),
                             playbackModePreference: preference)
        XCTAssertEqual(model.playbackMode, .autoPlay)
        model.playbackMode = .onDemand
        XCTAssertEqual(AppModel(remoteModePreference: RemoteModePreference(defaults: defaults),
                                playbackModePreference: preference).playbackMode, .onDemand)
    }

    /// RR-568: Background playback is off by default, turning it on forces
    /// Auto-play, and choosing Queue turns it off.
    @MainActor
    func testBackgroundPlaybackDefaultsOffAndIsCoupledToAutoPlay() throws {
        let suite = "com.relayrunner.remote.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func make() -> AppModel {
            AppModel(remoteModePreference: RemoteModePreference(defaults: defaults),
                     playbackModePreference: PlaybackModePreference(defaults: defaults),
                     backgroundPlaybackPreference: BackgroundPlaybackPreference(defaults: defaults))
        }
        let model = make()
        XCTAssertFalse(model.backgroundPlayback)

        model.playbackMode = .onDemand
        model.backgroundPlayback = true
        XCTAssertEqual(model.playbackMode, .autoPlay, "turning it on forces Auto-play")
        XCTAssertTrue(make().backgroundPlayback, "persisted")
        XCTAssertEqual(make().playbackMode, .autoPlay)

        model.playbackMode = .onDemand
        XCTAssertFalse(model.backgroundPlayback, "choosing Queue turns it off")
        XCTAssertFalse(make().backgroundPlayback)
        XCTAssertEqual(make().playbackMode, .onDemand)

        model.playbackMode = .autoPlay
        XCTAssertFalse(model.backgroundPlayback, "choosing Auto-play leaves it as it was")

        // Stored values that disagree resolve to off.
        BackgroundPlaybackPreference(defaults: defaults).isOn = true
        PlaybackModePreference(defaults: defaults).mode = .onDemand
        XCTAssertFalse(make().backgroundPlayback)
    }

    /// RR-568: replies keep the configuration they started in, and one that
    /// starts while Background playback holds the session ducks under `playback`.
    @MainActor
    func testAReplyAwayFromTheAppPlaysUnderTheSpokenHold() {
        typealias Session = AudioSessionController
        let speaking: Set<KeepAliveReason> = [.backgroundPlayback]
        let notifying: Set<KeepAliveReason> = [.replyNotifications]
        XCTAssertNil(Session.hold(recording: false, playing: false, reasons: [], current: nil))
        XCTAssertEqual(Session.hold(recording: false, playing: false, reasons: speaking, current: nil), .silent)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking, current: .silent), .spoken)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking.union(notifying),
                                    current: .silent), .spoken)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: notifying, current: .silent), .voice)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: [], current: nil), .voice,
                       "in the app a reply plays as before")
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking, current: .voice), .voice,
                       "a reply playing when the app leaves keeps its configuration")
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: [], current: .spoken), .spoken,
                       "and so does one playing when the app comes back")
        XCTAssertEqual(Session.hold(recording: true, playing: true, reasons: speaking, current: .spoken), .voice)
        XCTAssertEqual(Session.hold(recording: false, playing: false, reasons: speaking, current: .spoken), .silent)
    }

    @MainActor
    func testMicrophoneDoesNotOpenWhileRemoteModeIsOff() throws {
        let store = KeychainStore(service: "com.relayrunner.remote.tests.\(UUID().uuidString)")
        defer { try? store.delete("device-key.ed25519"); try? store.delete("device-key.secure-enclave-p256") }
        let key = try DeviceKeyStore.loadOrCreate(in: store)
        let mac = PairedMac(deviceID: "phone-1", deviceName: "iPhone", user: "me", hosts: ["Mac.local"], port: 22,
                            hostKeyFingerprints: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"])
        let configuration = SessionConfiguration(
            deviceID: mac.deviceID, deviceName: mac.deviceName, appVersion: "0.1",
            credentials: SSHCredentials(user: mac.user, privateKey: key.privateKey,
                                        pinnedHostKeys: Set(mac.hostKeyFingerprints)),
            remoteMode: false
        )
        let session = RemoteSession(configuration: configuration, transport: SSHTransport(),
                                    endpoints: MacEndpointResolver(mac: mac))
        let voice = VoiceController(session: session)
        voice.remoteMode = false
        voice.pressToTalkBegan(agent: "george")
        XCTAssertFalse(voice.isListening)
        XCTAssertFalse(voice.isAudioActive)
    }
}
