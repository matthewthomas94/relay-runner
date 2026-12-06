import CryptoKit
import Foundation
import XCTest
@testable import relay_runner

/// RR-572: both providers install from nothing on a base Mac, each only its
/// own CLI. Claude Code goes through the app's verified downloader against a
/// local server; every tool run is faked, so nothing touches the real Mac.
final class ProviderCLIInstallTests: XCTestCase {
    private var server: LocalDownloadServer!
    private var home: URL!
    private let body = Data((0..<(256 << 10)).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })
    private let version = "2.1.400"

    override func setUpWithError() throws {
        server = try LocalDownloadServer(body: body)
        home = FileManager.default.temporaryDirectory.appendingPathComponent("rr572-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: home)
    }

    private var sha256: String {
        SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    private var manifest: Data {
        Data("""
        {"version": "\(version)", "platforms": {
          "darwin-x64": {"binary": "claude", "checksum": "\(String(repeating: "a", count: 64))", "size": 1},
          "darwin-arm64": {"binary": "claude", "checksum": "\(sha256)", "size": \(body.count)}
        }}
        """.utf8)
    }

    private var releases: URL { server.url(path: "/claude-code-releases") }

    private func fetch(latest: String? = nil, fetched: Calls? = nil) -> ProviderCLIInstall.Fetch {
        let latest = latest ?? "\(version)\n"
        let manifest = manifest
        return { url in
            fetched?.append(url.path, [])
            if url.lastPathComponent == "latest" { return Data(latest.utf8) }
            if url.lastPathComponent == "manifest.json" { return manifest }
            throw URLError(.fileDoesNotExist)
        }
    }

    private func downloader() -> RelayDownloader {
        var policy = RelayDownloader.Policy()
        policy.retryDelays = [0]
        return RelayDownloader(policy: policy, availableCapacity: { _ in nil }, sleep: { _ in })
    }

    private func install(
        fetch: @escaping ProviderCLIInstall.Fetch,
        relayRS: String = "/nonexistent/relay-rs",
        run: @escaping ProviderCLIInstall.Run
    ) -> ProviderCLIInstall {
        ProviderCLIInstall(
            home: home,
            claudeReleases: releases,
            environment: ["PATH": "/usr/bin:/bin"],
            relayRS: { relayRS },
            fetch: fetch,
            downloader: downloader(),
            run: run
        )
    }

    private func ensure(_ install: ProviderCLIInstall, _ provider: GeneralConfig.AgentProvider) -> Result<String, Error> {
        let done = expectation(description: "install")
        var answer: Result<String, Error>?
        install.ensure(provider) {
            answer = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return answer!
    }

    private static func writeExecutable(_ path: String, _ text: String = "#!/bin/sh\nexit 0\n") {
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o755])
    }

    // MARK: - Claude Code

    func testClaudeInstallsFromItsReleaseChannelThroughTheVerifiedDownloader() throws {
        let calls = Calls()
        let installed = home.appendingPathComponent(".local/bin/claude").path
        let downloads = home.appendingPathComponent(".claude/downloads")
        let downloaded = downloads.appendingPathComponent("claude-\(version)-darwin-arm64")
        let body = body
        let installer = install(fetch: fetch()) { executable, arguments, environment, directory, _ in
            calls.append(executable, arguments, directory: directory, home: environment["HOME"])
            switch (executable, arguments.first) {
            case ("/usr/bin/codesign", _):
                // The checksum-verified download is what gets its signature checked.
                return ((try? Data(contentsOf: URL(fileURLWithPath: arguments.last!))) == body ? 0 : 1, "")
            case (downloaded.path, "install"):
                Self.writeExecutable(installed)
                return (0, "Claude Code successfully installed!")
            case (installed, "--version"):
                return (0, "2.1.400 (Claude Code)")
            default:
                return (1, "")
            }
        }

        XCTAssertEqual(try ensure(installer, .claude).get(), installed)

        XCTAssertEqual(calls.executables, ["/usr/bin/codesign", downloaded.path, installed])
        XCTAssertTrue(calls.arguments[0].contains("-R=anchor apple generic and certificate leaf[subject.OU] = \"Q6L2SF6YDW\""))
        XCTAssertEqual(calls.directories[1]?.standardizedFileURL.path, downloads.path, "claude install runs from the download folder, as install.sh does")
        XCTAssertEqual(Set(calls.homes), [home.path])
        XCTAssertEqual(server.requests.map(\.target), ["/claude-code-releases/\(version)/darwin-arm64/claude"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.path), "the downloaded copy is removed")
        XCTAssertEqual(installer.state, .finished(.claude))
    }

    func testClaudeDownloadReportsItsBytesToTheReadinessItem() throws {
        let installed = home.appendingPathComponent(".local/bin/claude").path
        let seen = Calls()
        var installer: ProviderCLIInstall!
        installer = install(fetch: fetch()) { executable, arguments, _, _, _ in
            if executable == "/usr/bin/codesign" {
                // Read on the main thread, where the readiness item reads it,
                // once the download has finished and before setup runs.
                DispatchQueue.main.sync {
                    let download = installer.download
                    seen.append("\(download?.receivedBytes ?? -1)/\(download?.totalBytes ?? -1)", [])
                }
                return (0, "")
            }
            if arguments == ["install"] { Self.writeExecutable(installed) }
            return (0, "2.1.400 (Claude Code)")
        }
        _ = try ensure(installer, .claude).get()

        XCTAssertEqual(seen.executables, ["\(body.count)/\(body.count)"], "the item shows the manifest's real size")
        XCTAssertNil(installer.download, "nothing is shown once it finishes")
    }

    func testUnsignedClaudeDownloadIsRemovedAndNeverRun() throws {
        let calls = Calls()
        let installer = install(fetch: fetch()) { executable, arguments, _, _, _ in
            calls.append(executable, arguments)
            return executable == "/usr/bin/codesign" ? (3, "") : (0, "")
        }

        let result = ensure(installer, .claude)

        XCTAssertEqual(result.failure as? ProviderCLIInstallError, .unsigned)
        XCTAssertEqual(calls.executables, ["/usr/bin/codesign"], "nothing unsigned is executed")
        let downloads = home.appendingPathComponent(".claude/downloads")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? [], [])
        XCTAssertEqual(installer.state, .failed(.claude, ProviderCLIInstallError.unsigned.localizedDescription))
    }

    func testAnAnswerThatIsNotAVersionStopsBeforeAnyDownload() {
        let installer = install(fetch: fetch(latest: "<html>Sign in to the Wi-Fi</html>")) { _, _, _, _, _ in
            XCTFail("nothing runs")
            return nil
        }

        guard case .release = ensure(installer, .claude).failure as? ProviderCLIInstallError else {
            return XCTFail("expected a release error")
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testClaudeThatDoesNotStartAfterSetupFails() {
        let installer = install(fetch: fetch()) { executable, arguments, _, _, _ in
            if executable == "/usr/bin/codesign" { return (0, "") }
            if arguments == ["install"] { return (0, "") }
            return (0, "")
        }

        guard case .unverified = ensure(installer, .claude).failure as? ProviderCLIInstallError else {
            return XCTFail("no ~/.local/bin/claude was placed, so the install is not verified")
        }
    }

    func testReleaseManifestParsing() {
        XCTAssertEqual(ClaudeCodeRelease.version(from: Data("2.1.332\n".utf8)), "2.1.332")
        XCTAssertEqual(ClaudeCodeRelease.version(from: Data("2.2.0-beta.1".utf8)), "2.2.0-beta.1")
        XCTAssertNil(ClaudeCodeRelease.version(from: Data("2.1".utf8)))
        XCTAssertNil(ClaudeCodeRelease.version(from: Data("2.1.3/../../x".utf8)))
        let entry = ClaudeCodeRelease.manifestEntry(from: manifest)
        XCTAssertEqual(entry?.sha256, sha256)
        XCTAssertEqual(entry?.size, Int64(body.count))
        XCTAssertNil(ClaudeCodeRelease.manifestEntry(from: Data(#"{"platforms": {}}"#.utf8)))
        XCTAssertNil(ClaudeCodeRelease.manifestEntry(
            from: Data(#"{"platforms": {"darwin-arm64": {"checksum": "abc", "size": 5}}}"#.utf8)
        ))
    }

    // MARK: - Codex

    func testCodexInstallsTheStandaloneCLIIntoRelaysBinWithoutClaude() throws {
        let relayRS = home.appendingPathComponent("relay-rs").path
        Self.writeExecutable(relayRS)
        let managed = CodexCLI.managedBinary(home: home.path)
        let calls = Calls()
        let fetched = Calls()
        let installer = install(fetch: fetch(fetched: fetched), relayRS: relayRS) { executable, arguments, environment, _, _ in
            calls.append(executable, arguments, home: environment["HOME"])
            if executable == relayRS {
                Self.writeExecutable(managed)
                return (0, "{\"binary\": \"\(managed)\"}")
            }
            return executable == managed ? (0, "codex-cli 0.70.0") : (1, "")
        }

        XCTAssertEqual(try ensure(installer, .codex).get(), managed)

        XCTAssertEqual(calls.arguments.first, ["harness-update", "--provider", "codex", "--command", managed])
        XCTAssertEqual(calls.executables, [relayRS, managed])
        XCTAssertEqual(Set(calls.homes), [home.path])
        XCTAssertTrue(fetched.executables.isEmpty, "Claude's release channel is never read")
        XCTAssertTrue(server.requests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/bin/claude").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path))
        XCTAssertEqual(installer.state, .finished(.codex))
    }

    func testCodexInstallFailureShowsTheUpdatersReason() {
        let relayRS = home.appendingPathComponent("relay-rs").path
        Self.writeExecutable(relayRS)
        let installer = install(fetch: fetch(), relayRS: relayRS) { _, _, _, _, _ in
            (1, "{\"error\": \"The harness updater exited with status 1.\"}")
        }

        XCTAssertEqual(
            ensure(installer, .codex).failure as? ProviderCLIInstallError,
            .setupFailed("The harness updater exited with status 1.")
        )
    }

    func testAMissingUpdaterIsAMissingComponent() {
        let installer = install(fetch: fetch()) { _, _, _, _, _ in
            XCTFail("nothing runs")
            return nil
        }

        let error = ensure(installer, .codex).failure
        guard case .missingTool = error as? ProviderCLIInstallError else {
            return XCTFail("expected a missing tool, got \(String(describing: error))")
        }
        XCTAssertEqual(SetupFailure(providerInstall: error!), SetupFailure(item: .providerCLI, reason: .componentMissing))
    }

    // MARK: - Setup failures (RR-571)

    func testInstallFailuresNameTheProviderStepAndItsCause() {
        let cases: [(Error, SetupFailureReason)] = [
            (ProviderCLIInstallError.release("no version"), .serverUnavailable),
            (ProviderCLIInstallError.unsigned, .checksumMismatch),
            (ProviderCLIInstallError.setupFailed("x"), .installerFailed),
            (ProviderCLIInstallError.unverified("x"), .installerFailed),
            (ProviderCLIInstallError.missingTool("x"), .componentMissing),
            (RelayDownloadError.insufficientDisk(needed: 2, available: 1), .diskFull),
            (RelayDownloadError.checksumMismatch("Claude Code"), .checksumMismatch),
            (RelayDownloadError.server("Claude Code", status: 407), .proxyBlocked),
            (RelayDownloadError.server("Claude Code", status: 503), .serverUnavailable),
            (URLError(.notConnectedToInternet), .noNetwork),
        ]
        for (error, reason) in cases {
            XCTAssertEqual(SetupFailure(providerInstall: error), SetupFailure(item: .providerCLI, reason: reason), "\(error)")
        }
        XCTAssertEqual(
            SetupFailure(providerInstall: ProviderCLIInstallError.unsigned).message(providerName: "Claude"),
            "The Claude install stopped: the download arrived damaged. Try again downloads a fresh copy."
        )
    }

    func testAnOfflineReleaseLookupKeepsItsNetworkCause() {
        let installer = install(fetch: { _ in throw URLError(.notConnectedToInternet) }) { _, _, _, _, _ in
            XCTFail("nothing runs")
            return nil
        }

        let error = ensure(installer, .claude).failure!
        XCTAssertEqual(SetupFailure(providerInstall: error).reason, .noNetwork)
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: - Detection

    func testStandaloneCodexCountsAfterTheDesktopApps() {
        let home = "/Users/base"
        let managed = "/Users/base/Library/Application Support/relay-runner/harnesses/codex/bin/codex"
        XCTAssertEqual(CodexCLI.managedBinary(home: home), managed)
        XCTAssertEqual(CodexCLI.candidatePaths(home: home), [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            managed,
            "/Users/base/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ])

        let relaysBin = CodexCLI.managedBinary()
        XCTAssertTrue(RelaySetupInstaller.cliInstalled(for: .codex, isExecutable: { $0 == relaysBin }))
        XCTAssertFalse(RelaySetupInstaller.cliInstalled(for: .codex, isExecutable: { _ in false }))
        XCTAssertEqual(ProcessManager.resolveAgentBinary("codex", target: .codex, isExecutable: { $0 == relaysBin }), relaysBin)
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(
                "codex", target: .codex,
                isExecutable: { $0 == relaysBin || $0 == "/Applications/ChatGPT.app/Contents/Resources/codex" }
            ),
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "the desktop app still wins"
        )
    }

    // MARK: - RR-620: onboarding installs again

    /// Everything is already in place, yet onboarding's install fetches the
    /// voice model and Claude Code again and runs the setup script; a plain
    /// install still finds setup complete and does nothing.
    func testReinstallRunsEveryStepEvenWhenSetupIsComplete() throws {
        let voice = RelayDownloadFile(
            name: "voice.bin",
            url: server.url(path: "/voice.bin"),
            destination: home.appendingPathComponent(".local/share/kokoro/voice.bin"),
            size: Int64(body.count),
            sha256: sha256
        )
        try FileManager.default.createDirectory(
            at: voice.destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try body.write(to: voice.destination)
        let marker = home.appendingPathComponent("setup-ran")
        let script = home.appendingPathComponent("relay-orchestrator").path
        Self.writeExecutable(script, "#!/bin/sh\n/usr/bin/touch '\(marker.path)'\n")

        let calls = Calls()
        let installed = home.appendingPathComponent(".local/bin/claude").path
        let downloaded = home.appendingPathComponent(".claude/downloads/claude-\(version)-darwin-arm64")
        let cli = install(fetch: fetch()) { executable, arguments, _, _, _ in
            calls.append(executable, arguments)
            switch (executable, arguments.first) {
            case ("/usr/bin/codesign", _): return (0, "")
            case (downloaded.path, "install"):
                Self.writeExecutable(installed)
                return (0, "")
            case (installed, "--version"): return (0, "2.1.400 (Claude Code)")
            default: return (1, "")
            }
        }
        func setup() -> RelaySetupInstaller {
            RelaySetupInstaller(
                incident: SetupIncident(),
                voiceModel: VoiceModelDownload(files: [voice], downloader: downloader()),
                providerCLI: cli,
                isCLIInstalled: { _ in true },
                isReady: { _ in true },
                scriptPath: { script },
                scriptEnvironment: ["PATH": "/usr/bin:/bin"]
            )
        }
        func run(_ installer: RelaySetupInstaller, reinstall: Bool) -> RelaySetupInstaller.Status {
            installer.install(for: .claude, reinstall: reinstall)
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if case .running = installer.status {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    continue
                }
                return installer.status
            }
            return installer.status
        }

        XCTAssertEqual(run(setup(), reinstall: false), .succeeded)
        XCTAssertTrue(server.requests.isEmpty, "setup in place is left alone")
        XCTAssertTrue(calls.executables.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))

        XCTAssertEqual(run(setup(), reinstall: true), .succeeded)
        XCTAssertEqual(server.requests.map(\.target).first, "/voice.bin", "the voice model downloads again")
        XCTAssertTrue(server.requests.contains { $0.target == "/claude-code-releases/\(version)/darwin-arm64/claude" },
                      "Claude Code downloads again: \(server.requests.map(\.target))")
        XCTAssertTrue(calls.executables.contains(downloaded.path), "Claude Code installs again")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the setup script runs again")
        XCTAssertEqual(try Data(contentsOf: voice.destination), body)
    }

    func testAClaudeInstallNeverShowsOnACodexUsersItem() {
        let missing = SetupItemState.missing("Codex isn't installed yet.")
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(probed: missing, provider: .codex, install: .working(.claude, "x")),
            missing
        )
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(
                probed: missing, provider: .codex, install: .downloading(received: 1, total: 2)
            ),
            missing
        )
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(probed: missing, provider: .codex, install: .failed(.claude, "x")),
            missing
        )
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(
                probed: missing, provider: .codex, install: .working(.codex, "Installing the Codex CLI\u{2026}")
            ),
            .installing("Installing the Codex CLI\u{2026}")
        )
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(probed: missing, provider: .codex, install: .failed(.codex, "Offline.")),
            .failed("Offline.")
        )
        guard case .installing = SetupReadinessItems.providerCLIState(
            probed: .missing(nil), provider: .claude, install: .downloading(received: 1, total: 2)
        ) else {
            return XCTFail("Claude's download shows on Claude's item")
        }
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(probed: .ready, provider: .codex, install: .failed(.codex, "x")),
            .ready,
            "an installed CLI stays ready"
        )
        // RR-620: onboarding installs an installed CLI again, and that shows.
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(
                probed: .ready, provider: .codex, install: .working(.codex, "Installing the Codex CLI\u{2026}")
            ),
            .installing("Installing the Codex CLI\u{2026}")
        )
        guard case .installing = SetupReadinessItems.providerCLIState(
            probed: .ready, provider: .claude, install: .downloading(received: 1, total: 2)
        ) else {
            return XCTFail("a Claude reinstall shows its download")
        }
        XCTAssertEqual(
            SetupReadinessItems.providerCLIState(probed: .ready, provider: .codex, install: .working(.claude, "x")),
            .ready,
            "another provider's install never shows"
        )
    }
}

/// Tool runs recorded from any thread.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [(executable: String, arguments: [String], directory: URL?, home: String?)] = []

    func append(_ executable: String, _ arguments: [String], directory: URL? = nil, home: String? = nil) {
        lock.withLock { log.append((executable, arguments, directory, home)) }
    }

    var executables: [String] { lock.withLock { log.map(\.executable) } }
    var arguments: [[String]] { lock.withLock { log.map(\.arguments) } }
    var directories: [URL?] { lock.withLock { log.map(\.directory) } }
    var homes: [String] { lock.withLock { log.compactMap(\.home) } }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
