import Foundation
import Observation

/// RR-572: where Relay Runner finds a Codex CLI. The desktop apps bundle one;
/// on a Mac without them setup installs the standalone CLI into Relay's own
/// bin, the same folder `relay-rs harness-update` keeps updated.
enum CodexCLI {
    static func managedBinary(home: String = NSHomeDirectory()) -> String {
        (home as NSString).appendingPathComponent("Library/Application Support/relay-runner/harnesses/codex/bin/codex")
    }

    /// The desktop apps first, then Relay's bin, then the standalone
    /// installer's default and Homebrew, which the app's PATH does not include.
    static func candidatePaths(home: String = NSHomeDirectory()) -> [String] {
        [
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            managedBinary(home: home),
            (home as NSString).appendingPathComponent(".local/bin/codex"),
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
        ]
    }
}

/// RR-572: Claude Code's native release channel, the one
/// `https://claude.ai/install.sh` reads. The manifest gives each platform's
/// size and SHA-256, and the binary carries Anthropic's Developer ID.
enum ClaudeCodeRelease {
    static let baseURL = URL(string: "https://downloads.claude.ai/claude-code-releases")!
    /// Relay Runner is arm64-only.
    static let platform = "darwin-arm64"
    static let teamIdentifier = "Q6L2SF6YDW"

    static func latestURL(base: URL = baseURL) -> URL {
        base.appendingPathComponent("latest")
    }

    static func manifestURL(version: String, base: URL = baseURL) -> URL {
        base.appendingPathComponent(version).appendingPathComponent("manifest.json")
    }

    /// The `latest` answer, or nil for anything that isn't a version, such
    /// as an HTML error page from a captive portal.
    static func version(from data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              text.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?/#) != nil else { return nil }
        return text
    }

    static func manifestEntry(from data: Data, platform: String = platform) -> (sha256: String, size: Int64)? {
        guard let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let platforms = manifest["platforms"] as? [String: Any],
              let entry = platforms[platform] as? [String: Any],
              let checksum = entry["checksum"] as? String,
              checksum.wholeMatch(of: #/[0-9a-f]{64}/#) != nil,
              let size = (entry["size"] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return (checksum, size)
    }

    /// Lands where install.sh puts it, so `claude install` behaves the same.
    static func file(version: String, sha256: String, size: Int64, home: URL, base: URL = baseURL) -> RelayDownloadFile {
        RelayDownloadFile(
            name: "Claude Code",
            url: base.appendingPathComponent(version).appendingPathComponent(platform).appendingPathComponent("claude"),
            destination: home.appendingPathComponent(".claude/downloads/claude-\(version)-\(platform)"),
            size: size,
            sha256: sha256
        )
    }

    /// `codesign` ships with macOS (it is not one of the developer-tool
    /// stubs), so this works on a Mac with no command line tools.
    static func signatureArguments(for binary: URL) -> [String] {
        ["--verify", "--strict",
         "-R=anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\"",
         binary.path]
    }
}

enum ProviderCLIInstallError: LocalizedError, Equatable {
    case release(String)
    case unsigned
    case setupFailed(String)
    case unverified(String)
    /// A tool Relay Runner ships with is missing from the app.
    case missingTool(String)

    var errorDescription: String? {
        switch self {
        case .release(let detail):
            return "Relay Runner couldn't find the latest Claude Code release: \(detail) Check the internet connection, then retry."
        case .unsigned:
            return "The downloaded Claude Code isn't signed by Anthropic, so Relay Runner removed it. Retry setup."
        case .setupFailed(let detail), .unverified(let detail), .missingTool(let detail):
            return detail
        }
    }
}

/// RR-572: installs the selected provider's CLI during setup, never the
/// other one. Claude Code comes from its native release channel through the
/// app's verified downloader (byte progress, resume, system proxy, SHA-256),
/// then must carry Anthropic's signature before `claude install` places it at
/// `~/.local/bin/claude`. The standalone Codex CLI goes into Relay's bin
/// through `relay-rs harness-update`, which keeps the installer away from the
/// user's shell profile. Use from the main thread.
@Observable
final class ProviderCLIInstall {
    enum State: Equatable {
        case idle
        case working(GeneralConfig.AgentProvider, String)
        case downloading(received: Int64, total: Int64)
        case failed(GeneralConfig.AgentProvider, String)
        case finished(GeneralConfig.AgentProvider)
    }

    /// Runs a tool: nil when it can't start or times out.
    typealias Run = (_ executable: String, _ arguments: [String], _ environment: [String: String],
                     _ directory: URL?, _ timeout: TimeInterval) -> (status: Int32, output: String)?
    typealias Fetch = (URL) async throws -> Data

    static let shared = ProviderCLIInstall()

    private(set) var state: State = .idle

    @ObservationIgnored private let home: URL
    @ObservationIgnored private let claudeReleases: URL
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let relayRS: () -> String
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let downloader: RelayDownloader
    @ObservationIgnored private let run: Run
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var running: GeneralConfig.AgentProvider?
    @ObservationIgnored private var waiting: [(Result<String, Error>) -> Void] = []

    init(
        home: URL = URL(fileURLWithPath: NSHomeDirectory()),
        claudeReleases: URL = ClaudeCodeRelease.baseURL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        relayRS: @escaping () -> String = { ProcessManager.relayRS },
        fetch: @escaping Fetch = ProviderCLIInstall.fetch,
        downloader: RelayDownloader = RelayDownloader(),
        run: @escaping Run = ProviderCLIInstall.runTool
    ) {
        self.home = home
        self.claudeReleases = claudeReleases
        var environment = environment
        environment["HOME"] = home.path
        self.environment = environment
        self.relayRS = relayRS
        self.fetch = fetch
        self.downloader = downloader
        self.run = run
    }

    /// The Claude download's bytes, while it is known.
    var download: SetupItemDownload? {
        guard case .downloading(let received, let total) = state, total > 0 else { return nil }
        return SetupItemDownload(receivedBytes: received, totalBytes: total)
    }

    /// Installs `provider`'s CLI, or joins the install running for it.
    /// Answers with the installed binary, on the main thread.
    func ensure(_ provider: GeneralConfig.AgentProvider, completion: @escaping (Result<String, Error>) -> Void) {
        if let running, running != provider {
            completion(.failure(ProviderCLIInstallError.setupFailed(
                "\(running.displayName) is still installing. Retry once it finishes."
            )))
            return
        }
        waiting.append(completion)
        guard task == nil else { return }
        running = provider
        task = Task.detached { [self] in
            let result: Result<String, Error>
            do {
                switch provider {
                case .claude: result = .success(try await installClaude())
                case .codex: result = .success(try installCodex())
                }
            } catch {
                result = .failure(error)
            }
            await MainActor.run { finish(provider, result) }
        }
    }

    private func finish(_ provider: GeneralConfig.AgentProvider, _ result: Result<String, Error>) {
        task = nil
        running = nil
        switch result {
        case .success: state = .finished(provider)
        case .failure(let error): state = .failed(provider, error.localizedDescription)
        }
        let callers = waiting
        waiting = []
        callers.forEach { $0(result) }
    }

    private func publish(_ state: State) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.task != nil else { return }
            self.state = state
        }
    }

    // MARK: - Claude Code

    private func installClaude() async throws -> String {
        publish(.working(.claude, "Finding the latest Claude Code\u{2026}"))
        // A network or proxy error passes through as it is, so setup can name
        // the cause (RR-571).
        guard let version = ClaudeCodeRelease.version(from: try await fetch(ClaudeCodeRelease.latestURL(base: claudeReleases))) else {
            throw ProviderCLIInstallError.release("the download service didn't answer with a version.")
        }
        guard let entry = ClaudeCodeRelease.manifestEntry(
            from: try await fetch(ClaudeCodeRelease.manifestURL(version: version, base: claudeReleases))
        ) else {
            throw ProviderCLIInstallError.release("its manifest has no entry for this Mac.")
        }

        let file = ClaudeCodeRelease.file(version: version, sha256: entry.sha256, size: entry.size, home: home,
                                          base: claudeReleases)
        try FileManager.default.createDirectory(
            at: file.destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        publish(.downloading(received: RelayDownloader.bytesOnDisk([file]), total: entry.size))
        try await downloader.download([file]) { [weak self] received in
            self?.publish(.downloading(received: received, total: entry.size))
        }
        defer { try? FileManager.default.removeItem(at: file.destination) }

        guard run("/usr/bin/codesign", ClaudeCodeRelease.signatureArguments(for: file.destination),
                  environment, nil, 60)?.status == 0 else {
            throw ProviderCLIInstallError.unsigned
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.destination.path)

        publish(.working(.claude, "Setting up Claude Code\u{2026}"))
        // As install.sh does: from the download folder, so the result doesn't
        // depend on where it started. It places ~/.local/bin/claude.
        guard let setup = run(file.destination.path, ["install"], environment,
                              file.destination.deletingLastPathComponent(), 300),
              setup.status == 0 else {
            throw ProviderCLIInstallError.setupFailed(
                "Claude Code downloaded, but its setup didn't finish. Retry setup."
            )
        }

        // The GUI PATH never includes ~/.local/bin, so the binary is checked
        // where the installer puts it.
        let binary = home.appendingPathComponent(".local/bin/claude").path
        try verify(binary, name: "Claude Code")
        return binary
    }

    // MARK: - Codex

    private func installCodex() throws -> String {
        publish(.working(.codex, "Installing the Codex CLI\u{2026}"))
        let tool = relayRS()
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            throw ProviderCLIInstallError.missingTool(ProcessManager.missingBinaryMessage(tool))
        }
        let managed = CodexCLI.managedBinary(home: home.path)
        let answer = run(tool, ["harness-update", "--provider", "codex", "--command", managed],
                         environment, nil, 420)
        let payload = answer?.output
            .split(separator: "\n")
            .last
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        guard let answer, answer.status == 0, let binary = payload?["binary"] as? String else {
            throw ProviderCLIInstallError.setupFailed(
                payload?["error"] as? String
                    ?? "The Codex CLI couldn't be installed. Check the internet connection, then retry."
            )
        }
        try verify(binary, name: "The Codex CLI")
        return binary
    }

    // MARK: - Verification

    private func verify(_ binary: String, name: String) throws {
        guard FileManager.default.isExecutableFile(atPath: binary),
              let answer = run(binary, ["--version"], environment, nil, 30),
              answer.status == 0,
              answer.output.contains(where: \.isNumber) else {
            throw ProviderCLIInstallError.unverified(
                "\(name) installed, but it didn't start. Retry setup."
            )
        }
    }

    // MARK: - Defaults

    static let fetch: Fetch = { url in
        let configuration = RelayDownloader.sessionConfiguration()
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // RR-571: the status says whether a proxy or the server refused it.
        guard status == 200 else {
            throw RelayDownloadError.server("Claude Code", status: status)
        }
        return data
    }

    /// Output is merged and drained while waiting, so a chatty installer
    /// can't fill the pipe. It is never shown: it can name private paths.
    static let runTool: Run = { executable, arguments, environment, directory, timeout in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        var output = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            output = pipe.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        // A grandchild may still hold the pipe open; don't wait on it forever.
        _ = drained.wait(timeout: .now() + 5)
        return (process.terminationStatus, String(data: output, encoding: .utf8) ?? "")
    }
}
