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
                    "NSLocalNetworkUsageDescription", "NSCameraUsageDescription",
                    "NSBluetoothAlwaysUsageDescription"] {
            XCTAssertFalse((info[key] as? String ?? "").isEmpty, key)
        }
        XCTAssertNil(info["NSSpeechRecognitionUsageDescription"],
                     "SpeechTranscriber needs only the microphone; nothing uses SFSpeechRecognizer")
        XCTAssertEqual(info["NSBonjourServices"] as? [String], ["_ssh._tcp"])
        XCTAssertEqual(info["UIBackgroundModes"] as? [String], ["audio", "bluetooth-central", "push-to-talk"],
                       "audio keeps a reply playing with the screen locked; the session is active only while recording or playing; "
                       + "bluetooth-central (RR-616) reconnects the Relay Ring and delivers its presses in the background; "
                       + "push-to-talk (RR-616) lets a ring press record with the phone locked")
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

    /// RR-579: every reply plays under the spoken hold, in the app or away
    /// from it, except one that started while recording, which keeps that.
    @MainActor
    func testRepliesPlayUnderTheSpokenHold() {
        typealias Session = AudioSessionController
        let speaking: Set<KeepAliveReason> = [.backgroundPlayback]
        let notifying: Set<KeepAliveReason> = [.replyNotifications]
        XCTAssertNil(Session.hold(recording: false, playing: false, reasons: [], current: nil))
        XCTAssertEqual(Session.hold(recording: false, playing: false, reasons: speaking, current: nil), .silent)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking, current: .silent), .spoken)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking.union(notifying),
                                    current: .silent), .spoken)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: notifying, current: .silent), .spoken)
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: [], current: nil), .spoken,
                       "in the app a reply pauses other audio too")
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: speaking, current: .spoken), .spoken,
                       "a reply playing when the app leaves keeps its configuration")
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: [], current: .spoken), .spoken,
                       "and so does one playing when the app comes back")
        XCTAssertEqual(Session.hold(recording: false, playing: true, reasons: [], current: .voice), .voice,
                       "a reply that started while recording does not switch when the user lets go")
        XCTAssertEqual(Session.hold(recording: true, playing: true, reasons: speaking, current: .spoken), .voice)
        XCTAssertEqual(Session.hold(recording: false, playing: false, reasons: speaking, current: .spoken), .silent)
        XCTAssertNil(Session.hold(recording: false, playing: false, reasons: [], current: .spoken))
        XCTAssertEqual(Session.hold(recording: false, takingNote: true, playing: false, reasons: speaking, current: .silent),
                       .note, "a note keeps the microphone away from the app (RR-671)")
    }

    /// RR-579: a reply interrupts other audio (falling back to ducking), the
    /// keep-alive hold mixes with it, and talking interrupts it too.
    @MainActor
    func testEachHoldChoosesItsSessionOptions() {
        typealias Session = AudioSessionController
        let spoken = Session.configurations(for: .spoken)
        XCTAssertEqual(spoken.first?.category, .playback)
        XCTAssertEqual(spoken.first?.mode, .spokenAudio)
        XCTAssertEqual(spoken.first?.options, [], "neither mixes nor ducks, so other audio pauses")
        XCTAssertEqual(spoken.dropFirst().map(\.options), [[.duckOthers]],
                       "if iOS refuses to interrupt, the reply ducks instead")
        XCTAssertTrue(spoken.allSatisfy { $0.category == .playback && $0.mode == .spokenAudio })

        let silent = Session.configurations(for: .silent)
        XCTAssertEqual(silent, [Session.Configuration(category: .playback, mode: .default, options: [.mixWithOthers])],
                       "the keep-alive hold never interrupts the user's media")

        XCTAssertEqual(Session.configurations(for: .note),
                       [Session.Configuration(category: .playAndRecord, mode: .default, options: [.defaultToSpeaker])],
                       "a note is recorded on the phone's own microphone, not a headset's (RR-671)")

        let voice = Session.configurations(for: .voice)
        XCTAssertEqual(voice, [
            Session.Configuration(category: .playAndRecord, mode: .default,
                                  options: [.allowBluetoothHFP, .defaultToSpeaker]),
            Session.Configuration(category: .playAndRecord, mode: .default,
                                  options: [.duckOthers, .allowBluetoothHFP, .defaultToSpeaker]),
            Session.Configuration(category: .playAndRecord, mode: .default,
                                  options: [.mixWithOthers, .allowBluetoothHFP, .defaultToSpeaker]),
        ], "talking pauses other audio, ducks it only if iOS refuses, and mixes only if both are refused (RR-616)")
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
