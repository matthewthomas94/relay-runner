import CryptoKit
import Foundation
import XCTest
@testable import relay_runner

/// RR-575: the whole first-run setup, as onboarding runs it, on a simulated
/// base Mac: a fake HOME; Apple's developer-tool stubs (`git`, `python3`,
/// `clang`, `make`) first on PATH, logging every call; no Homebrew, Codex or
/// ChatGPT app; downloads from local servers that cut, stall, corrupt, refuse
/// or stand in for a proxy; and the orchestrator under its own LaunchAgent
/// label and a free port with launchd skipped. Nothing touches the real Mac's
/// Relay state, tools or launchd jobs. docs/testing/base-mac-harness.md
/// describes it; `scripts/base-mac-harness` runs it.
final class BaseMacSetupHarnessTests: XCTestCase {
    private var mac: BaseMac!

    override func setUpWithError() throws {
        mac = try BaseMac()
    }

    override func tearDownWithError() throws {
        mac?.tearDown()
        mac = nil
    }

    // MARK: - Both providers from nothing

    func testClaudeSetsUpFromNothingThroughCutAndSlowDownloads() throws {
        // The voice model arrives through the proxy and its connection drops
        // halfway; the Claude download stalls a quarter of the way in.
        let half = mac.voiceBody.count / 2
        mac.voiceServer.plan = [.cutAfter(half)]
        mac.claudeServer.plan = [.stallAfter(mac.claudeBody.count / 4)]

        let installer = mac.installer()
        XCTAssertEqual(mac.run(installer, for: .claude), .succeeded)

        // RR-570: both downloads continued from the byte they stopped at.
        // RR-608: the bytes on disk at the cut are checked, not the planned half.
        let voice = mac.voiceServer.requests
        XCTAssertEqual(voice.first?.range, .some(nil))
        let kept = try XCTUnwrap(Self.rangeStart(voice.dropFirst().first?.range),
                                 "the resume asks for a range: \(voice.map(\.range))")
        XCTAssertTrue((1...half).contains(kept), "the resume continues from bytes on disk: \(kept)")
        XCTAssertTrue(voice.allSatisfy { $0.target.hasPrefix("http://models.base-mac.invalid/") },
                      "every voice request went through the proxy: \(voice.map(\.target))")
        XCTAssertEqual(mac.voiceServer.bodyBytesSent, 2 * mac.voiceBody.count + (half - kept),
                       "no voice byte on disk was fetched again")
        XCTAssertEqual(mac.claudeServer.requests.map(\.range).last, "bytes=\(mac.claudeBody.count / 4)-")

        // RR-572: Claude is installed where its installer puts it, and only Claude.
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: mac.claudeBinary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.managedCodex.path))
        XCTAssertFalse(mac.log("codex").exists)
        XCTAssertTrue(mac.calls("claude").contains("claude install"))

        mac.assertBaseMacUntouched()
        XCTAssertTrue(mac.daemonHealthy(), "the orchestrator answers on its own port")
    }

    func testCodexSetsUpFromNothingAndInstallsNoClaude() throws {
        // A damaged voice download is fetched again from the start.
        mac.voiceServer.plan = [.corrupt]

        let installer = mac.installer()
        XCTAssertEqual(mac.run(installer, for: .codex), .succeeded)

        XCTAssertEqual(mac.voiceServer.requests.map(\.range), [nil, nil, nil],
                       "the damaged file is fetched again from the first byte")

        // RR-572: the standalone Codex CLI goes into Relay's bin.
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: mac.managedCodex.path))
        XCTAssertEqual(mac.calls("relay-rs").first?.hasPrefix("relay-rs harness-update --provider codex --command "), true)
        XCTAssertTrue(mac.calls("codex").contains("codex --version"))

        // ...and no Claude, by the app or by any script.
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.claudeBinary.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.home.appendingPathComponent(".claude/downloads").path))
        XCTAssertTrue(mac.claudeServer.requests.isEmpty, "nothing asked Claude's release channel")
        XCTAssertFalse(mac.log("claude").exists, "nothing ran a Claude CLI")

        mac.assertBaseMacUntouched()
        XCTAssertTrue(mac.daemonHealthy())
    }

    // MARK: - RR-661: TrueWhisper, from the choice in onboarding to Both

    func testUsingTrueWhisperFetchesItsModelsLastAndTurnsItOnAfterOnboarding() throws {
        // The camera is not allowed, and nothing waits for it.
        try useTrueWhisper(camera: .denied) { intro in intro.pressContinueWithoutCamera() }
    }

    /// RR-666: with the camera allowed, lip calibration is offered before the
    /// model is there. Skip goes on, and the rest is as without the camera.
    func testSkippingLipCalibrationHoldsNothingUp() throws {
        try useTrueWhisper(camera: .granted) { intro in
            intro.continueThroughGranted()
            XCTAssertEqual(intro.steps.last, "lipCalibration")
            intro.moveOn?()
        }
    }

    private func useTrueWhisper(camera: PermissionStatus, pastTheCamera: (OnboardingWalkPresenter) -> Void) throws {
        OnboardingResumeState.clear()
        defer { OnboardingResumeState.clear() }
        let suite = "rr661-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // The first model's connection drops halfway.
        mac.lipServer.plan = [.cutAfter(mac.lipBody.count / 2)]

        let flags = mac.onboardingFlags
        var config = SttConfig()
        let model = LipReadingModelInstall(
            environment: .init(
                currentConfig: { config },
                apply: { config = $0 },
                stopService: {},
                // As AppState has it: not before onboarding is finished.
                canTurnOn: { !OnboardingController.sharedOnboardingInProgress(flagURLs: flags, usesProjectRegistryV2: true) },
                defaults: defaults
            ),
            download: mac.lipDownload()
        )
        let readiness = SetupReadinessModel()
        readiness.register(SetupReadinessItems.trueWhisperModel(install: { model }))
        let lipReader = try FakeLipReader(in: mac.root.appendingPathComponent("lipread"))
        let calibration = LipCalibration(environment: .init(
            binary: lipReader.binary, variables: lipReader.variables,
            isModelInstalled: { model.isInstalled }, stopService: {}, defaults: defaults))
        let installer = mac.installer()
        var othersWereInPlace: Bool?
        let intro = OnboardingWalkPresenter()
        let controller = OnboardingController(
            permissions: PermissionsManager(),
            flagURLs: flags,
            usesProjectRegistryV2: true,
            permissionStatus: { $0 == .camera ? camera : .granted },
            permissionLikelyRestricted: { _ in false },
            trueWhisper: OnboardingTrueWhisper(
                isOn: { config.true_whisper },
                use: { [mac] in
                    othersWereInPlace = mac!.voiceFiles.allSatisfy { RelayDownloader.fileSize($0.destination) == $0.size }
                        && FileManager.default.isExecutableFile(atPath: mac!.claudeBinary.path)
                    model.choose(.both)
                },
                leaveOff: { model.turnOff() },
                calibration: calibration
            ),
            makeIntroController: { intro },
            makeSetupInstaller: { installer },
            refreshSetupReadiness: { readiness.refresh(completion: $0) },
            setupReadiness: { readiness.snapshot },
            isAgentAuthenticated: { _ in true },
            activateApp: {},
            runtimePollInterval: 0.02,
            introAdvanceDelay: 0,
            reduceMotion: { true },
            scheduleWorkspaceOpenAfterTutorialDismissal: { $0() }
        )
        readiness.refresh()
        func wait(_ what: String, timeout: TimeInterval = 180, until condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            XCTAssertTrue(condition(), "\(what): \(installer.status)")
        }

        controller.showIfNeeded()
        intro.continueThroughGranted()
        intro.answer(.use)
        pastTheCamera(intro)
        XCTAssertEqual(intro.steps.last, "agentChoice")
        XCTAssertTrue(mac.lipServer.requests.isEmpty)
        intro.chooseAgent?()
        wait("sign-in") { intro.steps.last == "login" }
        XCTAssertEqual(installer.status, .succeeded)
        XCTAssertEqual(othersWereInPlace, true, "the voice model and Claude Code came first")
        XCTAssertTrue(intro.runtimePrompts.contains { prompt in
            prompt.downloads.rows.contains { $0.id == .trueWhisperModel && $0.totalBytes == Int64(2 * self.mac.lipBody.count) }
        }, "Getting ready lists it with its size")

        wait("the models", timeout: 30) { model.isInstalled }
        XCTAssertFalse(config.true_whisper, "the tutorial still teaches speaking")
        XCTAssertEqual(mac.lipServer.requests.count, 3, "one file resumed, then the next")
        XCTAssertEqual(mac.lipServer.requests.compactMap(\.range).count, 1)

        intro.loginContinue?()
        wait("the tutorial", timeout: 10) { intro.steps.last == "tutorial" }
        intro.skip?()
        wait("the end", timeout: 10) { FileManager.default.fileExists(atPath: flags.onboarded.path) }
        model.resumeIfChosen()
        XCTAssertEqual(config.voiceInput, .both, "the microphone stays, and the lips are read too")
        for file in mac.lipFiles { XCTAssertEqual(try Data(contentsOf: file.destination), mac.lipBody) }
        XCTAssertEqual(mac.lipServer.requests.count, 3)
        mac.assertBaseMacUntouched()
    }

    // MARK: - RR-571: the message names the step and the cause; Try again resumes

    func testLostNetworkNamesTheVoiceDownloadAndTryAgainResumes() throws {
        let half = mac.voiceBody.count / 2
        // Cut at half, then the network stays down past the retry limit.
        mac.voiceServer.plan = [.cutAfter(half)] + Array(repeating: .refuse, count: 40)
        let incident = SetupIncident()

        let first = mac.installer(incident: incident)
        let failed = mac.run(first, for: .claude)
        let id = try XCTUnwrap(incident.incidentID)
        XCTAssertEqual(failed, .failed(message:
            "The voice download stopped: no internet. Check your connection. "
            + "Try again picks up where it left off. Incident \(id)."))
        // RR-608: the bytes on disk at the cut are checked, not the planned half.
        let kept = try XCTUnwrap(RelayDownloader.fileSize(mac.voiceFiles[0].partial), "the partial download is kept")
        XCTAssertTrue((1...Int64(half)).contains(kept), "the partial download is kept: \(kept) bytes")
        XCTAssertFalse(mac.log("claude").exists, "setup stopped at the step that failed")

        // The network is back. Try again, as onboarding does, in a fresh installer.
        mac.voiceServer.plan = []
        let retry = mac.installer(incident: incident)
        XCTAssertEqual(mac.run(retry, for: .claude), .succeeded)
        XCTAssertEqual(mac.voiceServer.requests.compactMap(\.range).first, "bytes=\(kept)-")
        XCTAssertEqual(mac.voiceServer.bodyBytesSent, 2 * mac.voiceBody.count + (half - Int(kept)),
                       "no voice byte on disk was fetched again")
        XCTAssertNil(incident.incidentID, "the incident closes once setup finishes")
        mac.assertBaseMacUntouched()
    }

    func testChecksumThatNeverMatchesSaysSoAndTryAgainFetchesAFreshCopy() throws {
        mac.voiceServer.plan = [.corrupt, .corrupt]
        let incident = SetupIncident()

        let failed = mac.run(mac.installer(incident: incident), for: .codex)
        let id = try XCTUnwrap(incident.incidentID)
        XCTAssertEqual(failed, .failed(message:
            "The voice download stopped: the download arrived damaged. Try again downloads a fresh copy. "
            + "Incident \(id)."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.voiceFiles[0].destination.path), "nothing unverified is placed")

        XCTAssertEqual(mac.run(mac.installer(incident: incident), for: .codex), .succeeded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mac.claudeBinary.path))
        mac.assertBaseMacUntouched()
    }

    func testProxyThatBlocksTheClaudeDownloadNamesTheInstall() throws {
        mac.claudeServer.plan = [.status(407)]
        let incident = SetupIncident()

        let failed = mac.run(mac.installer(incident: incident), for: .claude)
        let id = try XCTUnwrap(incident.incidentID)
        XCTAssertEqual(failed, .failed(message:
            "The Claude install stopped: a proxy or firewall on this network blocked it. Try another network, "
            + "or ask whoever runs this one to allow it. Try again picks up where it left off. Incident \(id)."))

        let voiceRequests = mac.voiceServer.requests.count
        XCTAssertEqual(mac.run(mac.installer(incident: incident), for: .claude), .succeeded)
        XCTAssertEqual(mac.voiceServer.requests.count, voiceRequests, "Try again doesn't download the voice model again")
        mac.assertBaseMacUntouched()
    }

    func testBackgroundServiceThatCantBeSavedNamesItAndTryAgainPicksUp() throws {
        // macOS refuses writes to ~/Library/LaunchAgents, where the service's plist goes.
        let library = mac.home.appendingPathComponent("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: library.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.path) }
        let incident = SetupIncident()

        let failed = mac.run(mac.installer(incident: incident), for: .claude)
        let id = try XCTUnwrap(incident.incidentID)
        XCTAssertEqual(failed, .failed(message:
            "The Relay background service stopped: macOS didn't let Relay Runner save its files. "
            + "Check that your account can write to your home folder. Try again picks up where it left off. "
            + "Incident \(id)."))
        XCTAssertFalse(mac.daemonHealthy())

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.path)
        let downloads = (mac.voiceServer.requests.count, mac.claudeServer.requests.count)
        XCTAssertEqual(mac.run(mac.installer(incident: incident), for: .claude), .succeeded)
        XCTAssertEqual(mac.voiceServer.requests.count, downloads.0, "Try again picks up at the service")
        XCTAssertEqual(mac.claudeServer.requests.count, downloads.1, "Try again picks up at the service")
        XCTAssertEqual(mac.calls("claude").filter { $0 == "claude install" }.count, 1)
        XCTAssertTrue(mac.daemonHealthy())
        mac.assertBaseMacUntouched()
    }

    /// The first byte of `bytes=<start>-`.
    private static func rangeStart(_ range: String?) -> Int? {
        guard let range, range.hasPrefix("bytes="), range.hasSuffix("-") else { return nil }
        return Int(range.dropFirst("bytes=".count).dropLast())
    }
}

// MARK: - The simulated Mac

/// One base Mac in a temporary folder. `tearDown` stops its daemon and
/// removes it (set `RELAY_BASE_MAC_KEEP=1` to keep it for inspection).
final class BaseMac {
    static let label = "com.relay.orchestrator.base-mac-harness"
    static let appleToolsNote = "xcode-select: note: No developer tools were found, requesting install."
    static let claudeVersion = "2.1.400"

    let root: URL
    let home: URL
    let voiceServer: LocalDownloadServer
    let claudeServer: LocalDownloadServer
    /// RR-661: stands in for the host of TrueWhisper's models.
    let lipServer: LocalDownloadServer
    let lipBody = Data((0..<(1 << 18)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 5) })
    let voiceBody = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 3) })
    let claudeBody: Data

    private let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var app: URL { root.appendingPathComponent("app") }
    private var scripts: URL { app.appendingPathComponent("scripts") }
    private var stubs: URL { root.appendingPathComponent("stubs") }
    private var fakes: URL { root.appendingPathComponent("fakes") }
    private var runtime: URL { root.appendingPathComponent("run") }
    private var portFile: URL { runtime.appendingPathComponent("relay_orchestrator.port") }

    var claudeBinary: URL { home.appendingPathComponent(".local/bin/claude") }
    var managedCodex: URL { URL(fileURLWithPath: CodexCLI.managedBinary(home: home.path)) }
    var plist: URL { home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist") }

    var voiceFiles: [RelayDownloadFile] {
        let digest = Self.sha256(voiceBody)
        return ["kokoro-v1.0.onnx", "voices-v1.0.bin"].map { name in
            RelayDownloadFile(
                name: name,
                url: URL(string: "http://models.base-mac.invalid/\(name)")!,
                destination: home.appendingPathComponent(".local/share/kokoro/\(name)"),
                size: Int64(voiceBody.count),
                sha256: digest
            )
        }
    }

    /// Two small files where the app keeps the lip-reading model.
    var lipFiles: [RelayDownloadFile] {
        let digest = Self.sha256(lipBody)
        return ["encoder.safetensors", "decoder.safetensors"].map { name in
            RelayDownloadFile(
                name: name,
                url: lipServer.url(path: "/\(name)"),
                destination: home.appendingPathComponent(
                    "Library/Application Support/relay-runner/models/lipread/\(name)"),
                size: Int64(lipBody.count),
                sha256: digest
            )
        }
    }

    func lipDownload() -> VoiceModelDownload {
        var policy = RelayDownloader.Policy()
        policy.retryDelays = [0]
        return VoiceModelDownload(files: lipFiles, downloader: RelayDownloader(
            policy: policy, availableCapacity: { _ in nil }, sleep: { _ in }))
    }

    /// Onboarding's own flag files, in the fake home.
    var onboardingFlags: OnboardingFlagURLs {
        let support = home.appendingPathComponent("Library/Application Support/relay-runner")
        return OnboardingFlagURLs(
            onboarded: support.appendingPathComponent(".onboarded"),
            architectureVersion: support.appendingPathComponent(".onboarding-architecture-version"),
            started: support.appendingPathComponent(".onboarding-started"),
            sessionRun: support.appendingPathComponent(".session-run"),
            agentChoice: support.appendingPathComponent(".agent-choice-v1"),
            manualRedo: support.appendingPathComponent(".onboarding-manual-redo")
        )
    }

    init() throws {
        let daemon = repository.appendingPathComponent("rust/target/debug/relay-orchestrator")
        guard FileManager.default.isExecutableFile(atPath: daemon.path) else {
            let message = "The base-Mac harness runs the orchestrator daemon: build it with "
                + "`(cd rust && cargo build -p relay-orchestrator -p relay-rs)`, or run scripts/base-mac-harness."
            if ProcessInfo.processInfo.environment["RELAY_BASE_MAC_HARNESS_REQUIRED"] == "1" {
                throw NSError(domain: "BaseMac", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
            throw XCTSkip(message)
        }
        // Short: the daemon's sockets go in here, and a socket path has a
        // 104-byte limit.
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rr575-\(UUID().uuidString.prefix(8))")
        home = root.appendingPathComponent("home")
        for name in ["home", "stubs", "fakes", "run", "app/scripts"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name),
                                                    withIntermediateDirectories: true)
        }
        // Padded past `exit 0`, so a download has bytes to cut and resume.
        claudeBody = Data((Self.fakeAgent("claude", log: root.appendingPathComponent("claude.log"))
            + "# " + String(repeating: "0", count: 256 << 10) + "\n").utf8)
        voiceServer = try LocalDownloadServer(body: voiceBody)
        claudeServer = try LocalDownloadServer(body: claudeBody)
        lipServer = try LocalDownloadServer(body: lipBody)
        try FileManager.default.createDirectory(
            at: onboardingFlags.onboarded.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeStubs()
        try writeApp()
    }

    func tearDown() {
        _ = Self.shell(scripts.appendingPathComponent("relay-orchestrator").path, ["--stop"], environment, 30)
        if let pid = try? String(contentsOf: home.appendingPathComponent(
            "Library/Application Support/relay-runner/orchestrator/\(Self.label).pid"), encoding: .utf8),
           let number = Int32(pid.trimmingCharacters(in: .whitespacesAndNewlines)) {
            kill(number, SIGKILL)
        }
        voiceServer.stop()
        claudeServer.stop()
        lipServer.stop()
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: home.appendingPathComponent("Library/LaunchAgents").path
        )
        if ProcessInfo.processInfo.environment["RELAY_BASE_MAC_KEEP"] != "1" {
            try? FileManager.default.removeItem(at: root)
        } else {
            print("[base-mac] kept \(root.path)")
        }
    }

    // MARK: Setup as onboarding runs it

    /// What a GUI app's process sees on a base Mac, plus the harness's
    /// overrides. Nothing is inherited from the test runner's environment.
    var environment: [String: String] {
        [
            "HOME": home.path,
            "PATH": "\(stubs.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "SHELL": "/bin/zsh",
            "TMPDIR": NSTemporaryDirectory(),
            "LANG": "en_US.UTF-8",
            "RELAY_ORCHESTRATOR_SKIP_LAUNCHD": "1",
            "RELAY_ORCHESTRATOR_LAUNCHD_LABEL": Self.label,
            "RELAY_ORCHESTRATOR_PORT": "0",
            "RELAY_ORCHESTRATOR_RUNTIME_DIR": runtime.path,
            "RELAY_ORCHESTRATOR_PORT_FILE": portFile.path,
            "RELAY_ORCHESTRATOR_LOG_FILE": root.appendingPathComponent("orchestrator.log").path,
            "RELAY_ORCHESTRATOR_ERR_FILE": root.appendingPathComponent("orchestrator.err").path,
            "RELAY_ORCHESTRATOR_HEALTH_WAIT_ATTEMPTS": "150",
            "RELAY_DIAGNOSTICS_DIR": root.appendingPathComponent("diagnostics").path,
            // The Git resolver sees a base Mac: only Apple's launcher in
            // /usr/bin, no developer folder, and no Git of Relay's own.
            "RELAY_GIT_SEARCH_PATH": "/usr/bin",
            "RELAY_XCODE_SELECT": stubs.appendingPathComponent("xcode-select-none").path,
            "RELAY_BUNDLED_GIT": root.appendingPathComponent("missing/git").path,
        ]
    }

    func installer(incident: SetupIncident = SetupIncident()) -> RelaySetupInstaller {
        var voicePolicy = RelayDownloader.Policy()
        voicePolicy.connectTimeout = 5
        voicePolicy.stallTimeout = 5
        voicePolicy.retryDelays = [0]
        // The downloads go through a proxy: the voice server answers for
        // models.base-mac.invalid.
        let proxied = RelayDownloader.sessionConfiguration()
        proxied.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: voiceServer.port,
        ]
        let voice = VoiceModelDownload(
            files: voiceFiles,
            downloader: RelayDownloader(configuration: proxied, policy: voicePolicy,
                                        availableCapacity: { _ in nil }, sleep: { _ in })
        )

        var claudePolicy = RelayDownloader.Policy()
        claudePolicy.connectTimeout = 5
        claudePolicy.stallTimeout = 1
        claudePolicy.retryDelays = [0]
        let version = Self.claudeVersion
        let manifest = Data("""
            {"version": "\(version)", "platforms": {"darwin-arm64": {"binary": "claude", \
            "checksum": "\(Self.sha256(claudeBody))", "size": \(claudeBody.count)}}}
            """.utf8)
        let provider = ProviderCLIInstall(
            home: home,
            claudeReleases: claudeServer.url(path: "/claude-code-releases"),
            environment: environment,
            relayRS: { [fakes] in fakes.appendingPathComponent("relay-rs").path },
            fetch: { url in
                switch url.lastPathComponent {
                case "latest": return Data("\(version)\n".utf8)
                case "manifest.json": return manifest
                default: throw URLError(.fileDoesNotExist)
                }
            },
            downloader: RelayDownloader(policy: claudePolicy, availableCapacity: { _ in nil }, sleep: { _ in }),
            run: { executable, arguments, environment, directory, timeout in
                // The fake Claude carries no Developer ID; everything else runs.
                if executable == "/usr/bin/codesign" { return (0, "") }
                return ProviderCLIInstall.runTool(executable, arguments, environment, directory, timeout)
            }
        )
        return RelaySetupInstaller(
            incident: incident,
            voiceModel: voice,
            providerCLI: provider,
            isCLIInstalled: { [self] in cliInstalled($0) },
            isReady: { [self] provider in
                voice.isInstalled
                    && (provider.map { cliInstalled($0) } ?? true)
                    && FileManager.default.fileExists(atPath: plist.path)
                    && daemonHealthy()
            },
            scriptPath: { [scripts] in scripts.appendingPathComponent("relay-orchestrator").path },
            scriptEnvironment: environment
        )
    }

    /// Runs setup to its end and answers its status.
    func run(_ installer: RelaySetupInstaller, for provider: GeneralConfig.AgentProvider,
             timeout: TimeInterval = 180) -> RelaySetupInstaller.Status {
        installer.install(for: provider)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch installer.status {
            case .succeeded, .failed: return installer.status
            case .idle, .running: RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
        XCTFail("setup didn't finish within \(Int(timeout)) seconds: \(installer.status)\n\(diagnostics)")
        return installer.status
    }

    private func cliInstalled(_ provider: GeneralConfig.AgentProvider) -> Bool {
        switch provider {
        case .claude: return FileManager.default.isExecutableFile(atPath: claudeBinary.path)
        case .codex: return FileManager.default.isExecutableFile(atPath: managedCodex.path)
        }
    }

    // MARK: Checks

    /// RR-569: no developer-tool stub ran, and no script reached the network.
    func assertBaseMacUntouched(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(calls("tools"), [], "a developer-tool stub was called\n\(diagnostics)", file: file, line: line)
        XCTAssertEqual(calls("network"), [], "a script used the network", file: file, line: line)
        if FileManager.default.fileExists(atPath: plist.path) {
            let text = (try? String(contentsOf: plist, encoding: .utf8)) ?? ""
            XCTAssertTrue(text.contains("<string>\(Self.label)</string>"), file: file, line: line)
        }
    }

    func log(_ name: String) -> (url: URL, exists: Bool) {
        let url = root.appendingPathComponent("\(name).log")
        return (url, FileManager.default.fileExists(atPath: url.path))
    }

    func calls(_ name: String) -> [String] {
        ((try? String(contentsOf: log(name).url, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Blocking.
    func daemonHealthy() -> Bool {
        guard let text = try? String(contentsOf: portFile, encoding: .utf8),
              let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0,
              let url = URL(string: "http://127.0.0.1:\(port)/v1/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        let answered = DispatchSemaphore(value: 0)
        let healthy = Locked(false)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            healthy.set((response as? HTTPURLResponse)?.statusCode == 200)
            answered.signal()
        }.resume()
        _ = answered.wait(timeout: .now() + 3)
        return healthy.value
    }

    private var diagnostics: String {
        ["orchestrator.err", "tools.log"].map { name in
            "--- \(name)\n" + ((try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "")
        }.joined(separator: "\n")
    }

    // MARK: The Mac's tools and Relay's app

    private func writeStubs() throws {
        let tools = log("tools").url.path
        for tool in ["git", "python3", "clang", "make"] {
            try Self.write(stubs.appendingPathComponent(tool), """
                #!/bin/bash
                printf '%s\\n' "\(tool) $*" >> \(Self.quoted(tools))
                echo \(Self.quoted(Self.appleToolsNote)) >&2
                exit 1

                """)
        }
        try Self.write(stubs.appendingPathComponent("xcode-select-none"), """
            #!/bin/bash
            echo 'xcode-select: error: unable to get active developer directory' >&2
            exit 2

            """)
        // Scripts only ever talk to the local daemon; anything else is logged
        // and refused, as on a Mac that is offline.
        try Self.write(stubs.appendingPathComponent("curl"), """
            #!/bin/bash
            for argument in "$@"; do
                case "$argument" in
                    http://127.0.0.1:*|http://localhost:*) ;;
                    *://*) printf '%s\\n' "curl $*" >> \(Self.quoted(log("network").url.path)); exit 6 ;;
                esac
            done
            exec /usr/bin/curl "$@"

            """)
        try Self.write(fakes.appendingPathComponent("codex"),
                       Self.fakeAgent("codex", log: log("codex").url))
        try Self.write(fakes.appendingPathComponent("relay-rs"), """
            #!/bin/bash
            printf '%s\\n' "relay-rs $*" >> \(Self.quoted(log("relay-rs").url.path))
            [ "$1" = harness-update ] || exit 2
            command=""
            while [ $# -gt 0 ]; do
                [ "$1" != --command ] || command="$2"
                shift
            done
            mkdir -p "$(dirname "$command")" && cp \(Self.quoted(fakes.appendingPathComponent("codex").path)) "$command"
            printf '{"binary":"%s"}\\n' "$command"

            """)
    }

    /// The launcher scripts as an app would ship them, with the real Mac's
    /// /Applications and Homebrew hidden. The daemon is this checkout's build.
    private func writeApp() throws {
        for name in ["relay-orchestrator", "relay-bridge"] {
            let source = try String(contentsOf: repository.appendingPathComponent("scripts/\(name)"), encoding: .utf8)
                .replacingOccurrences(of: "\"/Applications/ChatGPT.app", with: "\"\(root.path)/Applications/ChatGPT.app")
                .replacingOccurrences(of: "\"/Applications/Codex.app", with: "\"\(root.path)/Applications/Codex.app")
                .replacingOccurrences(of: " /opt/homebrew/bin/claude /usr/local/bin/claude", with: "")
            try Self.write(scripts.appendingPathComponent(name), source)
        }
        try FileManager.default.createSymbolicLink(
            at: app.appendingPathComponent("rust"), withDestinationURL: repository.appendingPathComponent("rust")
        )
        let build = repository.appendingPathComponent(".build")
        if FileManager.default.fileExists(atPath: build.path) {
            try FileManager.default.createSymbolicLink(at: app.appendingPathComponent(".build"), withDestinationURL: build)
        }
    }

    /// A provider CLI that logs each call, answers `--version`, keeps MCP
    /// registrations in the fake home, and for Claude places itself on
    /// `install`, as Claude Code's installer does.
    private static func fakeAgent(_ name: String, log: URL) -> String {
        let mcpGet = name == "claude"
            ? #"printf '  Scope: User config (available in all your projects)\n  Command: %s\n' "$(cat "$store/$3")""#
            : #"printf '{"name":"%s","transport":{"type":"stdio","command":"%s"}}\n' "$3" "$(cat "$store/$3")""#
        return """
            #!/bin/bash
            printf '%s\\n' "\(name) $*" >> \(quoted(log.path))
            store="$HOME/.fake-agent-mcp/\(name)"
            case "$1" in
                --version) echo "\(claudeVersion) (fake \(name))" ;;
                install)
                    [ "\(name)" = claude ] || exit 1
                    mkdir -p "$HOME/.local/bin" && cp "$0" "$HOME/.local/bin/claude" && chmod 755 "$HOME/.local/bin/claude"
                    ;;
                mcp)
                    case "$2" in
                        get) [ -f "$store/$3" ] || exit 1; \(mcpGet) ;;
                        add)
                            shift 2
                            while [ "$1" != -- ]; do
                                case "$1" in -s) shift 2 ;; *) server="$1"; shift ;; esac
                            done
                            mkdir -p "$store" && printf '%s' "$2" > "$store/$server"
                            ;;
                        remove) rm -f "$store/${!#}" ;;
                    esac
                    ;;
            esac
            exit 0

            """
    }

    // MARK: Helpers

    private static func write(_ url: URL, _ text: String) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private static func shell(_ executable: String, _ arguments: [String], _ environment: [String: String],
                              _ timeout: TimeInterval) -> Int32? {
        ProviderCLIInstall.runTool(executable, arguments, environment, nil, timeout)?.status
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
}
