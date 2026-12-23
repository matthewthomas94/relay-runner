import Foundation
import XCTest
@testable import relay_runner
@testable import TrueWhisper

@MainActor
final class TrueWhisperEnrollmentTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-settings-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func store() -> TemplateStore { TemplateStore(url: dir.appendingPathComponent("templates.json")) }

    private static let timing = TrueWhisperEnrollment.Timing(
        takeSeconds: 1.5, countdownStepSeconds: 0.7, facePollSeconds: 0.1, faceTimeoutSeconds: 1)

    /// The take window pushes `framesPerTake[k]` frames for the k-th take.
    private func makeEnrollment(
        source: PushFrameSource,
        framesPerTake: [Int],
        onTake: ((Int) -> Void)? = nil
    ) -> (TrueWhisperEnrollment, () -> [String]) {
        var takeIndex = 0
        var cues: [String] = []
        let enrollment = TrueWhisperEnrollment(
            store: store(),
            timing: Self.timing,
            makeSource: { source },
            speak: { cues.append($0) },
            sleep: { seconds in
                try Task.checkCancellation()
                guard seconds == Self.timing.takeSeconds else { return }
                let count = takeIndex < framesPerTake.count ? framesPerTake[takeIndex] : 30
                source.push(count)
                takeIndex += 1
                onTake?(takeIndex)
            })
        return (enrollment, { cues })
    }

    func testRecordsTenTakesDiscardsShortOnesAndReleasesSource() async throws {
        let source = PushFrameSource(framesOnStart: 1)
        // Takes 2 and 5 are short (fewer than 6 frames) and are retried.
        let (enrollment, cues) = makeEnrollment(source: source, framesPerTake: [30, 5, 30, 30, 0, 30])
        enrollment.record("stop")
        XCTAssertTrue(enrollment.isRecording)
        await enrollment.waitUntilIdle()

        let stored = store().load()
        XCTAssertEqual(stored.count, 10)
        XCTAssertTrue(stored.allSatisfy { $0.label == "stop" && $0.frames.count == 30 })
        XCTAssertEqual(enrollment.counts["stop"], 10)
        XCTAssertEqual(enrollment.discardedTakes, 2)
        XCTAssertNil(enrollment.failure)
        XCTAssertFalse(enrollment.isRecording)
        XCTAssertEqual(enrollment.phase, .idle)
        XCTAssertFalse(source.isRunning)
        XCTAssertEqual(source.startCount, 1)
        XCTAssertGreaterThanOrEqual(source.stopCount, 1)
        // Each of the 12 attempts: the word, then 3, 2, 1.
        XCTAssertEqual(Array(cues().prefix(4)), ["stop", "3", "2", "1"])
        XCTAssertEqual(cues().count, 12 * 4)
    }

    func testStopKeepsPartialTakesAndReleasesSource() async throws {
        let source = PushFrameSource(framesOnStart: 1)
        var enrollmentRef: TrueWhisperEnrollment?
        let (enrollment, _) = makeEnrollment(source: source, framesPerTake: [], onTake: { take in
            if take == 3 { enrollmentRef?.stop() }
        })
        enrollmentRef = enrollment
        enrollment.record("cancel")
        await enrollment.waitUntilIdle()

        // The third take's window completed before Stop was noticed, so it is kept.
        XCTAssertEqual(store().load().count, 3)
        XCTAssertEqual(enrollment.counts["cancel"], 3)
        XCTAssertNil(enrollment.failure)
        XCTAssertFalse(enrollment.isRecording)
        XCTAssertFalse(source.isRunning)
        XCTAssertGreaterThanOrEqual(source.stopCount, 1)
    }

    func testNoFaceFailsAndReleasesSource() async {
        let source = PushFrameSource(framesOnStart: 0)
        let (enrollment, _) = makeEnrollment(source: source, framesPerTake: [])
        enrollment.record("play")
        await enrollment.waitUntilIdle()
        XCTAssertEqual(enrollment.failure, .noFace)
        XCTAssertEqual(store().load(), [])
        XCTAssertFalse(source.isRunning)
    }

    func testSourceStartFailureReportsCamera() async {
        let source = PushFrameSource(framesOnStart: 1, startError: LipCaptureError.notAuthorized)
        let (enrollment, _) = makeEnrollment(source: source, framesPerTake: [])
        enrollment.record("play")
        await enrollment.waitUntilIdle()
        XCTAssertEqual(enrollment.failure, .camera)
        XCTAssertFalse(source.isRunning)
    }

    func testClearAllEmptiesStore() throws {
        try store().save(TrueWhisperFixtures.templates(perLabel: 2))
        let enrollment = TrueWhisperEnrollment(store: store())
        enrollment.reloadCounts()
        XCTAssertEqual(enrollment.counts, ["stop": 2, "cancel": 2])
        try enrollment.clearAll()
        XCTAssertEqual(store().load(), [])
        XCTAssertEqual(enrollment.counts, [:])
    }
}

@MainActor
final class TrueWhisperSettingsModelTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-model-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func model(
        permission: FakeCameraPermission = FakeCameraPermission(.granted),
        templates: [Template] = [],
        evaluate: @escaping @Sendable ([Template]) -> Evaluation? = { Evaluation.run(templates: $0, permutations: 100) }
    ) throws -> TrueWhisperSettingsModel {
        let store = TemplateStore(url: dir.appendingPathComponent("templates.json"))
        try store.save(templates)
        return TrueWhisperSettingsModel(
            permission: permission, voiceInput: voiceInput(permission), enrollment: TrueWhisperEnrollment(store: store), evaluate: evaluate)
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
                requestCamera: { permission.requestCameraPrompt(completion: $0) }, hasEnrolledWords: { false }))
    }

    func testReadoutNeedsTwoWordsWithThreeTakesAndRunsOffMain() async throws {
        let mainFlags = MainThreadFlags()
        let evaluate: @Sendable ([Template]) -> Evaluation? = { templates in
            mainFlags.record(Thread.isMainThread)
            return Evaluation.run(templates: templates, permutations: 100)
        }

        // stop x3, cancel x2: only one word is enrolled.
        let three = TrueWhisperFixtures.templates(perLabel: 3)
        var notReady = three
        notReady.remove(at: notReady.lastIndex { $0.label == "cancel" }!)
        let early = try model(templates: notReady, evaluate: evaluate)
        early.onAppear()
        await early.waitForReadout()
        XCTAssertEqual(early.readout, .needsEnrollment)
        XCTAssertEqual(early.readout.description, "Enrol at least two words to test")
        XCTAssertFalse(early.enrollment.isReady)
        XCTAssertTrue(mainFlags.values.isEmpty)

        // stop x6, cancel x6, plus one play take that is left out of the test.
        let six = TrueWhisperFixtures.templates(perLabel: 6)
        let ready = try model(templates: six + [Template(label: "play", frames: six[0].frames)], evaluate: evaluate)
        ready.onAppear()
        XCTAssertEqual(ready.readout, .testing)
        await ready.waitForReadout()
        XCTAssertEqual(ready.readout, .result(accuracy: 100, chance: 50, aboveChance: true))
        XCTAssertEqual(ready.readout.status, "Above chance")
        XCTAssertEqual(ready.readout.description, "Accuracy 100%, chance 50%")
        XCTAssertEqual(mainFlags.values, [false])
    }

    func testChoosingTheLipsWithAnUndeterminedCameraRequestsAccess() throws {
        let permission = FakeCameraPermission(.notDetermined)
        let model = try model(permission: permission)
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
        let model = try model(permission: denied)
        XCTAssertFalse(model.showsPermissionNote(enabled: false))
        XCTAssertTrue(model.showsPermissionNote(enabled: true))

        let granted = try self.model(permission: FakeCameraPermission(.granted))
        XCTAssertFalse(granted.showsPermissionNote(enabled: true))
    }

    func testAGrantedCameraIsNotAskedForAgain() throws {
        let permission = FakeCameraPermission(.granted)
        let model = try model(permission: permission)
        var config = SttConfig()
        for input in [VoiceInput.trueWhisper, .both] {
            model.setInput(input, in: &config)
            XCTAssertEqual(config.voiceInput, input)
        }
        XCTAssertEqual(permission.requests, 0)
    }

    func testRecordWithoutCameraRequestsAndDoesNotStart() throws {
        let permission = FakeCameraPermission(.notDetermined)
        let model = try model(permission: permission)
        model.record("stop")
        XCTAssertEqual(permission.requests, 1)
        XCTAssertFalse(model.enrollment.isRecording)
        permission.respond(granted: false)
        XCTAssertFalse(model.enrollment.isRecording)
        XCTAssertTrue(model.showsPermissionNote(enabled: false))
    }

    func testFinishedRecordingAndClearNotifyTheEngineOfNewTemplates() async throws {
        let store = TemplateStore(url: dir.appendingPathComponent("templates.json"))
        try store.save(TrueWhisperFixtures.templates(perLabel: 3))
        var changes = 0
        let enrollment = TrueWhisperEnrollment(
            store: store,
            makeSource: { PushFrameSource(framesOnStart: 1, startError: LipCaptureError.notAuthorized) },
            speak: { _ in }
        )
        let model = TrueWhisperSettingsModel(
            permission: FakeCameraPermission(.granted), voiceInput: voiceInput(FakeCameraPermission(.granted)), enrollment: enrollment, onTemplatesChanged: { changes += 1 })

        model.record("stop")
        for _ in 0..<200 where changes == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(changes, 1)

        model.clearAll()
        XCTAssertEqual(changes, 2)
    }

    func testDescriptions() {
        func text(_ input: VoiceInput, _ mode: SttConfig.TrueWhisperMode = .sentences, isReady: Bool = false, gigabytes: UInt64 = 16) -> String {
            TrueWhisperSettingsModel.inputDescription(input, mode: mode, isReady: isReady, memory: gigabytes << 30)
        }
        XCTAssertTrue(text(.trueWhisper).contains("without making a sound"))
        XCTAssertFalse(text(.trueWhisper).contains("enrolled"))
        XCTAssertTrue(text(.trueWhisper, .commands).hasSuffix("at least two words are enrolled below."))
        XCTAssertTrue(text(.trueWhisper, .commands, isReady: true).hasSuffix("no video is stored."))
        XCTAssertTrue(text(.voice).contains("camera stays off"))
        XCTAssertTrue(text(.both).hasPrefix("Speak, or mouth"))
        XCTAssertFalse(text(.both).contains("2.5 GB"))
        XCTAssertTrue(text(.both, gigabytes: 8).contains("2.5 GB"))
        XCTAssertTrue(TrueWhisperEnrollment.isReady(["stop": 3, "cancel": 10]))
        XCTAssertFalse(TrueWhisperEnrollment.isReady(["stop": 3, "cancel": 2, "play": 2]))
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

    func testModeDefaultsToCommandsAndRoundTrips() throws {
        let configDir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-mode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: configDir) }
        let manager = ConfigManager(configDir: configDir)
        var config = manager.load()
        XCTAssertEqual(config.stt.true_whisper_mode, .commands)

        config.stt.true_whisper_mode = .sentences
        try manager.save(config)
        XCTAssertTrue(try String(contentsOf: manager.configPath, encoding: .utf8).contains("true_whisper_mode = \"sentences\""))
        XCTAssertEqual(manager.load().stt.true_whisper_mode, .sentences)

        for text in ["true_whisper = true", "true_whisper = true\ntrue_whisper_mode = \"poems\""] {
            try "[stt]\n\(text)\n".write(to: manager.configPath, atomically: true, encoding: .utf8)
            XCTAssertTrue(manager.load().stt.true_whisper)
            XCTAssertEqual(manager.load().stt.true_whisper_mode, .commands)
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
            ("true_whisper = true", .trueWhisper),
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

    func testRelayAppSetsTheModeOnlyWithItsModel() throws {
        let sentences: [String: Any] = ["stt": ["true_whisper_mode": "sentences"]]
        let (next, changed) = try RelayAppSettings.applying(sentences, to: AppConfig(), isSentenceModelInstalled: { true })
        XCTAssertEqual(next.stt.true_whisper_mode, .sentences)
        XCTAssertEqual(changed, ["stt.true_whisper_mode"])
        XCTAssertThrowsError(try RelayAppSettings.applying(sentences, to: AppConfig(), isSentenceModelInstalled: { false }))
        XCTAssertThrowsError(try RelayAppSettings.applying(["stt": ["true_whisper": true]], to: next, isSentenceModelInstalled: { false }))
        XCTAssertNoThrow(try RelayAppSettings.applying(["stt": ["vad_sensitivity": "low"]], to: next, isSentenceModelInstalled: { false }))
        XCTAssertThrowsError(try RelayAppSettings.applying(["stt": ["true_whisper_mode": "poems"]], to: AppConfig()))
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

/// Stands in for the camera: emits frames only when the test pushes them.
private final class PushFrameSource: FrameSource {
    var onFrame: LipGeometryHandler?
    private(set) var isRunning = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private let framesOnStart: Int
    private let startError: Error?
    private var t = 0.0

    init(framesOnStart: Int, startError: Error? = nil) {
        self.framesOnStart = framesOnStart
        self.startError = startError
    }

    func start() throws {
        startCount += 1
        if let startError { throw startError }
        isRunning = true
        push(framesOnStart)
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }

    func push(_ count: Int) {
        guard isRunning else { return }
        for _ in 0..<count {
            t += 1.0 / 30
            onFrame?(t, TrueWhisperFixtures.rest)
        }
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

private final class MainThreadFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []
    func record(_ isMain: Bool) { lock.lock(); flags.append(isMain); lock.unlock() }
    var values: [Bool] { lock.lock(); defer { lock.unlock() }; return flags }
}
