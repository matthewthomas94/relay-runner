import CryptoKit
import Foundation
import XCTest
@testable import relay_runner

/// RR-659: the lip-reading model's download, from choosing sentences mode to
/// removal, against the downloader's local HTTP server.
@MainActor
final class LipReadingModelInstallTests: XCTestCase {
    private var server: LocalDownloadServer!
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var config = SttConfig()
    private var serviceStops = 0
    private var canTurnOn = true
    private let body = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    private var half: Int { body.count / 2 }

    override func setUp() async throws {
        server = try LocalDownloadServer(body: body)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("rr659-\(UUID().uuidString)")
        suite = "rr659-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        config = SttConfig()
        serviceStops = 0
        canTurnOn = true
    }

    override func tearDown() async throws {
        server.stop()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    private var files: [RelayDownloadFile] {
        ["encoder", "decoder"].map { name in
            RelayDownloadFile(
                name: name,
                url: server.url(path: "/\(name)"),
                destination: directory.appendingPathComponent(name),
                size: Int64(body.count),
                sha256: SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
            )
        }
    }

    /// A launch of the app: its state is the config, the defaults and the disk.
    private func launch() -> LipReadingModelInstall {
        var policy = RelayDownloader.Policy()
        policy.maxFailuresWithoutProgress = 1
        policy.stallTimeout = 30
        return LipReadingModelInstall(
            environment: .init(
                currentConfig: { self.config },
                apply: { self.config = $0 },
                stopService: { self.serviceStops += 1 },
                canTurnOn: { self.canTurnOn },
                defaults: defaults
            ),
            download: VoiceModelDownload(files: files, downloader: RelayDownloader(
                policy: policy, availableCapacity: { _ in nil }, sleep: { _ in }))
        )
    }

    private func settings(
        _ install: LipReadingModelInstall, camera: PermissionStatus = .granted
    ) -> TrueWhisperSettingsModel {
        TrueWhisperSettingsModel(
            permission: FixedCamera(camera: camera),
            voiceInput: VoiceInputSwitch(model: install, environment: .init(
                currentConfig: { self.config }, apply: { self.config = $0 }, camera: { camera },
                requestCamera: { _ in }, hasEnrolledWords: { false })))
    }

    private func waitUntil(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached: \(what)", line: line)
    }

    private func hasFailed(_ install: LipReadingModelInstall) -> Bool {
        if case .failed = install.download.state { return true }
        return false
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func placeFiles() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in files { try body.write(to: file.destination) }
    }

    // MARK: - The pinned files

    func testFilesArePinnedToTheirRevisions() {
        let files = LipReadingModel.files(in: directory)
        let model = "https://huggingface.co/hidmat/relay-lipread/resolve/f7a1b3bc9e8ab3f31bd005cdb85cd580ea4e2a96/"
        let punctuation = "https://huggingface.co/1-800-BAD-CODE/punctuation_fullstop_truecase_english"
            + "/resolve/b26fd1c40e88678859048898218ea4edcc24c84a/"
        XCTAssertEqual(files.map(\.url.absoluteString), [
            model + "encoder.safetensors", model + "decoder.safetensors", model + "manifest.json", model + "dict.wrd.txt",
            punctuation + "punct_cap_seg_en.onnx", punctuation + "spe_32k_lc_en.model",
        ])
        XCTAssertEqual(files.map(\.destination.lastPathComponent), [
            "encoder.safetensors", "decoder.safetensors", "manifest.json", "dict.wrd.txt", "english.onnx", "english.model",
        ])
        XCTAssertEqual(files.reduce(0) { $0 + $1.size }, 1_011_401_853)
        XCTAssertTrue(files.allSatisfy { $0.sha256.count == 64 })
        XCTAssertEqual(LipReadingModel.directory(environment: ["RELAY_LIPREAD_MODEL_DIR": "/m"]).path, "/m")
    }

    func testInstalledNeedsEveryFileInFull() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertFalse(LipReadingModel.isInstalled(in: directory))
        let files = LipReadingModel.files(in: directory)
        for file in files {
            XCTAssertFalse(LipReadingModel.isInstalled(in: directory))
            // Sparse, so the sizes cost no disk space.
            XCTAssertTrue(FileManager.default.createFile(atPath: file.destination.path, contents: nil))
            let handle = try FileHandle(forWritingTo: file.destination)
            try handle.truncate(atOffset: UInt64(file.size))
            try handle.close()
        }
        XCTAssertTrue(LipReadingModel.isInstalled(in: directory))
        try Data("half".utf8).write(to: files[4].destination)
        XCTAssertFalse(LipReadingModel.isInstalled(in: directory))
    }

    // MARK: - Choosing the mode

    func testChoosingTrueWhisperOrBothDownloadsAndThenTurnsItOn() async throws {
        let install = launch()
        let settings = settings(install)
        XCTAssertEqual(settings.sentenceModelState, .missing)

        settings.setInput(.trueWhisper, in: &config)

        XCTAssertEqual(config.voiceInput, .voice, "voice input stays as it was")
        XCTAssertEqual(settings.shownInput(config), .trueWhisper)
        XCTAssertEqual(settings.shownMode(config), .sentences)
        XCTAssertEqual(settings.sentenceModelState, .downloading)
        // Changing the choice meanwhile goes on with the same download.
        settings.setInput(.both, in: &config)
        XCTAssertEqual(settings.shownInput(config), .both)
        try await waitUntil("the change") { config.voiceInput == .both }
        XCTAssertNil(install.choice)
        XCTAssertEqual(settings.sentenceModelState, .installed)
        for file in files {
            XCTAssertEqual(try Data(contentsOf: file.destination), body)
            XCTAssertFalse(exists(file.partial))
        }
        XCTAssertEqual(server.requests.map(\.target), ["/encoder", "/decoder"])
    }

    /// Saved by a version from before the three choices.
    func testAChoiceOfTheModeAloneLeavesTrueWhisperOff() async throws {
        defaults.set("sentences", forKey: LipReadingModelInstall.choiceKey)
        let install = launch()
        install.resumeIfChosen()
        try await waitUntil("the mode") { config.true_whisper_mode == .sentences }
        XCTAssertEqual(config.voiceInput, .voice)
    }

    func testInstalledModelTurnsTheChoiceOnAtOnce() throws {
        try placeFiles()
        let settings = settings(launch())
        settings.setInput(.trueWhisper, in: &config)
        XCTAssertEqual(config.true_whisper_mode, .sentences)
        XCTAssertTrue(config.true_whisper)
        settings.setInput(.both, in: &config)
        XCTAssertEqual(config.voiceInput, .both)
        settings.setInput(.trueWhisper, in: &config)
        XCTAssertEqual(config.true_whisper_mode, .sentences)
        settings.setMode(.commands, in: &config)
        XCTAssertEqual(config.true_whisper_mode, .commands)
        XCTAssertEqual(config.voiceInput, .trueWhisper)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testGoingBackToCommandsStopsTheDownloadAndKeepsItsBytes() async throws {
        server.plan = [.stallAfter(half)]
        let install = launch()
        let settings = settings(install)
        settings.setInput(.trueWhisper, in: &config)
        try await waitUntil("half a file") { RelayDownloader.fileSize(files[0].partial) == Int64(half) }

        settings.setMode(.commands, in: &config)

        XCTAssertNil(install.choice)
        XCTAssertEqual(settings.shownMode(config), .commands)
        XCTAssertEqual(settings.shownInput(config), .trueWhisper, "the choice stays as it was shown")
        XCTAssertEqual(settings.sentenceModelState, .partial)
        XCTAssertEqual(install.bytesOnDisk, Int64(half))

        // Choosing the mode again waits for the stopped download and goes on.
        settings.setMode(.sentences, in: &config)
        try await waitUntil("the mode") { config.true_whisper_mode == .sentences }
        XCTAssertEqual(server.requests.map(\.range), [nil, "bytes=\(half)-", nil])
        XCTAssertEqual(server.bodyBytesSent, 2 * body.count, "no byte is fetched twice")
    }

    // MARK: - Failure, retry and relaunch

    func testAFailedDownloadGivesItsReasonAndRetryResumesIt() async throws {
        server.plan = [.cutAfter(half)]
        let install = launch()
        let settings = settings(install)
        settings.setInput(.trueWhisper, in: &config)
        try await waitUntil("the failure") { hasFailed(install) }

        guard case .failed(let reason) = settings.sentenceModelState else { return XCTFail("not failed") }
        XCTAssertTrue(reason.contains("encoder"), reason)
        XCTAssertEqual(settings.shownMode(config), .sentences)
        XCTAssertEqual(config.true_whisper_mode, .commands)
        XCTAssertFalse(exists(files[0].destination), "no partial file stands in for a finished one")
        // Opening Settings again leaves the failure to read.
        settings.onAppear()
        XCTAssertTrue(hasFailed(install))

        install.retry()
        try await waitUntil("the mode") { config.true_whisper_mode == .sentences }
        XCTAssertEqual(server.requests.map(\.range), [nil, "bytes=\(half)-", nil])
    }

    func testGoingBackPutsAwayAFailure() async throws {
        server.plan = [.status(404)]
        let install = launch()
        let settings = settings(install)
        settings.setInput(.both, in: &config)
        try await waitUntil("the failure") { hasFailed(install) }
        settings.setInput(.voice, in: &config)
        XCTAssertNil(install.choice)
        XCTAssertEqual(settings.sentenceModelState, .missing)
    }

    func testADownloadCutShortByQuittingResumesAtTheNextLaunch() async throws {
        server.plan = [.stallAfter(half)]
        let quit = launch()
        quit.choose(.sentencesOn)
        try await waitUntil("half a file") { RelayDownloader.fileSize(files[0].partial) == Int64(half) }
        // Quitting ends the request without telling the install.
        quit.download.cancel()
        XCTAssertEqual(quit.choice, .sentencesOn)
        try await Task.sleep(for: .milliseconds(200))

        let next = launch()
        XCTAssertEqual(next.choice, .sentencesOn)
        next.resumeIfChosen()
        try await waitUntil("the mode") { config.true_whisper_mode == .sentences }
        XCTAssertTrue(config.true_whisper)
        XCTAssertEqual(server.requests.map(\.range), [nil, "bytes=\(half)-", nil])
        XCTAssertNil(launch().choice, "nothing is left to do at the launch after")
    }

    func testLaunchDownloadsNothingUnlessTheModeWasChosen() async throws {
        let never = launch()
        never.resumeIfChosen()
        settings(never).onAppear()
        XCTAssertEqual(never.download.state, .idle)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertFalse(exists(directory))

        // The mode is on and its files went missing.
        config.true_whisper_mode = .sentences
        let missing = launch()
        missing.resumeIfChosen()
        try await waitUntil("the files") { missing.isInstalled }
        XCTAssertEqual(config.true_whisper_mode, .sentences)
    }

    // MARK: - Chosen in onboarding (RR-661)

    func testVoiceInputStaysTheMicrophoneUntilTheModeMayTurnOn() async throws {
        canTurnOn = false
        let install = launch()
        install.choose(.sentencesOn)
        try await waitUntil("the files") { install.isInstalled }
        XCTAssertEqual(config, SttConfig(), "onboarding or a missing camera holds the mode back")
        XCTAssertEqual(launch().choice, .sentencesOn, "the choice is kept, also across a relaunch")
        let requests = server.requests.count

        canTurnOn = true
        install.resumeIfChosen()
        XCTAssertTrue(config.true_whisper)
        XCTAssertEqual(config.true_whisper_mode, .sentences)
        XCTAssertNil(install.choice)
        XCTAssertEqual(server.requests.count, requests, "nothing is fetched again")
    }

    func testChoosingFetchesOnlyFilesMissingOrTheWrongSize() async throws {
        try placeFiles()
        try body.prefix(half).write(to: files[1].destination)
        let install = launch()
        install.choose(.sentencesOn)
        try await waitUntil("the mode") { config.true_whisper }
        XCTAssertEqual(server.requests.map(\.target), ["/decoder"])

        config = SttConfig()
        launch().choose(.sentencesOn)
        XCTAssertTrue(config.true_whisper, "with every file in place it turns on at once")
        XCTAssertEqual(server.requests.count, 1)
    }

    func testNotNowTurnsTrueWhisperOffAndFetchesNothingLater() async throws {
        server.plan = [.stallAfter(half)]
        config.true_whisper = true
        config.true_whisper_mode = .sentences
        let install = launch()
        install.choose(.sentencesOn)
        try await waitUntil("the request") { server.requests.count == 1 }

        install.turnOff()

        XCTAssertEqual(config, SttConfig())
        XCTAssertNil(install.choice)
        XCTAssertEqual(install.download.state, .idle)
        launch().resumeIfChosen()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests.count, 1)
    }

    func testSettingsOffersTheCameraToADownloadedChoiceThatWaitsForIt() throws {
        try placeFiles()
        canTurnOn = false
        let install = launch()
        install.choose(.sentencesOn)
        let asked = settings(install, camera: .notDetermined)
        XCTAssertTrue(asked.waitsForCameraPrompt)
        XCTAssertTrue(asked.showsPermissionNote(enabled: asked.shownInput(config) != .voice))
        let denied = settings(install, camera: .denied)
        XCTAssertFalse(denied.waitsForCameraPrompt, "System Settings is the way back after a denial")
        XCTAssertTrue(denied.showsPermissionNote(enabled: denied.shownInput(config) != .voice))
        XCTAssertFalse(settings(install).showsPermissionNote(enabled: true))
    }

    // MARK: - Remove

    func testRemoveStopsTheServiceTurnsTheModeOffAndDeletesTheFiles() async throws {
        try placeFiles()
        let other = directory.appendingPathComponent("notes.txt")
        try Data("mine".utf8).write(to: other)
        config.true_whisper = true
        config.true_whisper_mode = .sentences
        let install = launch()
        let settings = settings(install)
        XCTAssertEqual(settings.sentenceModelState, .installed)

        install.remove()

        XCTAssertEqual(config, SttConfig(), "back to the microphone")
        XCTAssertEqual(serviceStops, 1)
        XCTAssertFalse(files.contains { exists($0.destination) || exists($0.partial) })
        XCTAssertTrue(exists(other), "only the model's own files go")
        XCTAssertEqual(settings.sentenceModelState, .missing)

        // Nothing brings them back but choosing the mode again.
        settings.onAppear()
        launch().resumeIfChosen()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(server.requests.isEmpty)
        settings.setInput(.both, in: &config)
        try await waitUntil("the change") { config.voiceInput == .both }
        install.remove()
        XCTAssertEqual(config, SttConfig())
    }

    func testRemoveDeletesAStoppedDownload() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.prefix(half).write(to: files[0].partial)
        let install = launch()
        XCTAssertEqual(settings(install).sentenceModelState, .partial)
        install.remove()
        XCTAssertFalse(exists(files[0].partial))
        XCTAssertEqual(settings(install).sentenceModelState, .missing)
    }

    // MARK: - Copy

    func testModelRowStatesTheSizes() {
        func text(_ state: TrueWhisperSentenceModelState) -> String {
            TrueWhisperSettingsModel.sentenceModelDescription(state, receivedBytes: 250_000_000, totalBytes: 1_011_401_853)
        }
        XCTAssertEqual(text(.missing), "Choosing True Whisper or Both downloads its model, 1.01 GB.")
        XCTAssertEqual(text(.partial), "250 MB of 1.01 GB is downloaded. Choose True Whisper or Both to finish it.")
        XCTAssertEqual(text(.downloading), "Downloading 250 MB of 1.01 GB. Voice input stays as it is until it is done.")
        XCTAssertEqual(text(.failed("No space.")), "No space.")
        XCTAssertTrue(text(.installed).contains("on this Mac"))
    }
}

private final class FixedCamera: TrueWhisperCameraPermission {
    let camera: PermissionStatus
    init(camera: PermissionStatus) { self.camera = camera }
    func requestCameraPrompt(completion: @escaping (Bool) -> Void) {}
    func openSettings(for kind: PermissionKind) {}
}
