import Foundation
import XCTest
@testable import relay_runner

@MainActor
final class TrueWhisperSettingsModelTests: XCTestCase {
    private func model(permission: FakeCameraPermission) -> TrueWhisperSettingsModel {
        TrueWhisperSettingsModel(permission: permission, voiceInput: voiceInput(permission))
    }

    /// No files to get; `LipReadingModelInstallTests` covers those.
    private func voiceInput(_ permission: FakeCameraPermission) -> VoiceInputSwitch {
        let suite = "tw-model-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return VoiceInputSwitch(
            model: LipReadingModelInstall(
                environment: .init(currentConfig: { SttConfig() }, apply: { _ in }, stopService: {},
                                   canTurnOn: { permission.camera == .granted }, defaults: defaults),
                download: VoiceModelDownload(files: [])),
            environment: .init(
                currentConfig: { SttConfig() }, apply: { _ in }, camera: { permission.camera },
                requestCamera: { permission.requestCameraPrompt(completion: $0) }))
    }

    func testChoosingTheLipsWithAnUndeterminedCameraRequestsAccess() throws {
        let permission = FakeCameraPermission(.notDetermined)
        let model = model(permission: permission)
        var config = SttConfig()
        model.setInput(.voice, in: &config)
        XCTAssertEqual(permission.requests, 0)
        model.setInput(.both, in: &config)
        XCTAssertEqual(permission.requests, 1)
        XCTAssertEqual(config.voiceInput, .voice, "voice input stays the microphone until the camera is allowed")
        XCTAssertEqual(model.shownInput(config), .both)
        XCTAssertTrue(model.waitsForCameraPrompt)

        permission.respond(granted: false)
        XCTAssertFalse(model.waitsForCameraPrompt)
        XCTAssertTrue(model.showsPermissionNote(enabled: true))
        XCTAssertEqual(model.shownInput(config), .both, "the picker keeps what the user chose")
    }

    func testDeniedCameraShowsNoteOnlyWhenRelevant() throws {
        let denied = FakeCameraPermission(.denied)
        let model = model(permission: denied)
        XCTAssertFalse(model.showsPermissionNote(enabled: false))
        XCTAssertTrue(model.showsPermissionNote(enabled: true))

        let granted = self.model(permission: FakeCameraPermission(.granted))
        XCTAssertFalse(granted.showsPermissionNote(enabled: true))
    }

    func testAGrantedCameraIsNotAskedForAgain() throws {
        let permission = FakeCameraPermission(.granted)
        let model = model(permission: permission)
        var config = SttConfig()
        for input in [VoiceInput.trueWhisper, .both] {
            model.setInput(input, in: &config)
            XCTAssertEqual(config.voiceInput, input)
        }
        XCTAssertEqual(permission.requests, 0)
    }

    func testDescriptions() {
        func text(_ input: VoiceInput, gigabytes: UInt64 = 16) -> String {
            TrueWhisperSettingsModel.inputDescription(input, memory: gigabytes << 30)
        }
        XCTAssertTrue(text(.trueWhisper).contains("without making a sound"))
        XCTAssertTrue(text(.voice).contains("camera stays off"))
        XCTAssertTrue(text(.both).hasPrefix("Speak, or mouth"))
        XCTAssertFalse(text(.both).contains("2.5 GB"))
        XCTAssertTrue(text(.both, gigabytes: 8).contains("2.5 GB"))
    }
}

final class TrueWhisperConfigTests: XCTestCase {
    func testTrueWhisperDefaultsOffAndRoundTrips() throws {
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-config-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: configDir) }
        let manager = ConfigManager(configDir: configDir)

        XCTAssertFalse(SttConfig().true_whisper)
        var config = manager.load()
        XCTAssertFalse(config.stt.true_whisper)

        config.stt.true_whisper = true
        try manager.save(config)
        XCTAssertTrue(try String(contentsOf: manager.configPath, encoding: .utf8).contains("true_whisper = true"))
        XCTAssertTrue(manager.load().stt.true_whisper)

        config.stt.true_whisper = false
        try manager.save(config)
        XCTAssertFalse(manager.load().stt.true_whisper)

        // Missing key in an existing [stt] table keeps the default.
        try "[stt]\nmodel = \"parakeet-tdt-v2\"\n".write(to: manager.configPath, atomically: true, encoding: .utf8)
        XCTAssertFalse(manager.load().stt.true_whisper)
    }

    func testModeDefaultsToSentencesAndRoundTrips() throws {
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-mode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: configDir) }
        let manager = ConfigManager(configDir: configDir)
        var config = manager.load()
        XCTAssertEqual(config.stt.true_whisper_mode, .sentences)

        config.stt.true_whisper_mode = .both
        try manager.save(config)
        XCTAssertTrue(try String(contentsOf: manager.configPath, encoding: .utf8).contains("true_whisper_mode = \"both\""))
        XCTAssertEqual(manager.load().stt.true_whisper_mode, .both)
    }

    /// The four-word mode is gone. Whoever used it is back on the microphone,
    /// and nothing is downloaded until they choose Lip reading.
    func testTheRemovedCommandsModeLoadsAsVoice() throws {
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-commands-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: configDir) }
        let manager = ConfigManager(configDir: configDir)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        // The oldest saves have no mode.
        for mode in ["", "true_whisper_mode = \"commands\"", "true_whisper_mode = \"poems\""] {
            try "[stt]\ntrue_whisper = true\n\(mode)\n".write(to: manager.configPath, atomically: true, encoding: .utf8)
            XCTAssertEqual(manager.load().stt.voiceInput, .voice, mode)
            XCTAssertEqual(manager.load().stt.true_whisper_mode, .sentences, mode)
        }
    }

    /// Saves from before the three choices, and Both.
    func testTheThreeChoicesReadWhatIsSaved() throws {
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-input-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: configDir) }
        let manager = ConfigManager(configDir: configDir)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        for (text, input) in [
            ("model = \"parakeet-tdt-v2\"", VoiceInput.voice),
            ("true_whisper = false\ntrue_whisper_mode = \"sentences\"", .voice),
            ("true_whisper = true\ntrue_whisper_mode = \"sentences\"", .trueWhisper),
            ("true_whisper = true\ntrue_whisper_mode = \"commands\"", .voice),
            ("true_whisper = false\ntrue_whisper_mode = \"both\"", .voice),
            ("true_whisper = true\ntrue_whisper_mode = \"both\"", .both),
        ] {
            try "[stt]\n\(text)\n".write(to: manager.configPath, atomically: true, encoding: .utf8)
            let config = manager.load()
            XCTAssertEqual(config.stt.voiceInput, input, text)
            try manager.save(config)
            XCTAssertEqual(manager.load().stt, config.stt, text)
        }
    }

    func testRelayAppSetsBothOnlyWithItsModel() throws {
        let both: [String: Any] = ["stt": ["true_whisper": true, "true_whisper_mode": "both"]]
        XCTAssertEqual(try RelayAppSettings.applying(both, to: AppConfig(), isSentenceModelInstalled: { true }).config.stt.voiceInput, .both)
        XCTAssertThrowsError(try RelayAppSettings.applying(both, to: AppConfig(), isSentenceModelInstalled: { false }))
    }

    func testRelayAppTurnsLipReadingOnOnlyWithItsModel() throws {
        let on: [String: Any] = ["stt": ["true_whisper": true]]
        let (next, changed) = try RelayAppSettings.applying(on, to: AppConfig(), isSentenceModelInstalled: { true })
        XCTAssertEqual(next.stt.voiceInput, .trueWhisper)
        XCTAssertEqual(changed, ["stt.true_whisper"])
        XCTAssertThrowsError(try RelayAppSettings.applying(on, to: AppConfig(), isSentenceModelInstalled: { false }))
        XCTAssertThrowsError(try RelayAppSettings.applying(["stt": ["true_whisper_mode": "both"]], to: next, isSentenceModelInstalled: { false }))
        XCTAssertNoThrow(try RelayAppSettings.applying(["stt": ["vad_sensitivity": "low"]], to: next, isSentenceModelInstalled: { false }))
        XCTAssertThrowsError(try RelayAppSettings.applying(["stt": ["true_whisper_mode": "commands"]], to: AppConfig()))
    }

    func testTrueWhisperParticipatesInSettingsDraftChanges() {
        let saved = AppConfig()
        var draft = saved
        draft.stt.true_whisper = true
        XCTAssertNotEqual(draft, saved)
        draft.stt.true_whisper = false
        XCTAssertEqual(draft, saved)
    }
}

private final class FakeCameraPermission: TrueWhisperCameraPermission {
    var camera: PermissionStatus
    private(set) var requests = 0
    private(set) var opened: [PermissionKind] = []
    private var pending: [(Bool) -> Void] = []

    init(_ status: PermissionStatus) { camera = status }

    func requestCameraPrompt(completion: @escaping (Bool) -> Void) {
        requests += 1
        pending.append(completion)
    }

    func respond(granted: Bool) {
        camera = granted ? .granted : .denied
        pending.forEach { $0(granted) }
        pending = []
    }

    func openSettings(for kind: PermissionKind) { opened.append(kind) }
}
