import Foundation
import Observation

/// Incrementally decodes installer output and owns the progress shown while the
/// outer `relay-orchestrator --install` process is active. Shell phases may
/// report 100% for their own work, but the final fraction remains reserved for
/// the outer process result.
struct RelaySetupProgressState {
    static let maximumRunningProgress = 0.98

    private(set) var message = "Starting setup…"
    private(set) var progress: Double?
    private(set) var diagnosticLines: [String] = []
    /// RR-571: the first `RELAY_ERROR:` a step reported, which is the cause;
    /// anything after it is fallout.
    private(set) var failure: SetupFailure?

    private var pendingOutput = Data()
    private var lastProgress: Double = 0

    mutating func reset() {
        message = "Starting setup…"
        progress = nil
        diagnosticLines = []
        failure = nil
        pendingOutput = Data()
        lastProgress = 0
    }

    /// Consume arbitrary pipe chunks. A progress marker may be split across
    /// reads, so only complete lines are parsed until `flush` is requested.
    @discardableResult
    mutating func consume(_ data: Data, flush: Bool = false) -> [String] {
        pendingOutput.append(data)
        var lines: [String] = []

        while let delimiter = pendingOutput.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let lineData = pendingOutput.prefix(upTo: delimiter)
            pendingOutput.removeSubrange(...delimiter)
            if let line = decodedLine(lineData), !line.isEmpty {
                lines.append(line)
            }
        }

        if flush, !pendingOutput.isEmpty {
            if let line = decodedLine(pendingOutput), !line.isEmpty {
                lines.append(line)
            }
            pendingOutput.removeAll(keepingCapacity: false)
        }

        consume(lines: lines)
        return lines
    }

    private func decodedLine(_ data: Data.SubSequence) -> String? {
        String(data: Data(data), encoding: .utf8)?
            .trimmingCharacters(in: .whitespaces)
    }

    private mutating func consume(lines: [String]) {
        for line in lines {
            let boundedLine = String(line.prefix(300))
            diagnosticLines.append(boundedLine)
            if diagnosticLines.count > 12 {
                diagnosticLines.removeFirst(diagnosticLines.count - 12)
            }

            if let reported = SetupFailure.parse(line) {
                if failure == nil { failure = reported }
            } else if let marker = Self.parseProgressMarker(line) {
                let runningProgress = min(
                    Self.maximumRunningProgress,
                    marker.percent / 100.0
                )
                lastProgress = max(lastProgress, runningProgress)
                progress = lastProgress
                message = marker.label
            } else {
                message = line
            }
        }
    }

    /// Tolerate malformed percentages by rejecting non-numbers and clamping
    /// numeric values to the shell protocol's 0–100 range.
    private static func parseProgressMarker(_ line: String) -> (percent: Double, label: String)? {
        let prefix = "RELAY_PROGRESS:"
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        guard let colon = rest.firstIndex(of: ":") else { return nil }
        let percentString = String(rest[..<colon])
        let label = String(rest[rest.index(after: colon)...])
        guard let raw = Double(percentString) else { return nil }
        return (min(100, max(0, raw)), label)
    }
}

/// Drives first-run service bootstrap from inside the app: it downloads the
/// voice model itself (RR-570), installs the selected provider's CLI when it
/// is missing (RR-572), then invokes `relay-orchestrator --install`
/// and streams its output. That launcher delegates skills to relay-bridge,
/// then installs and health-checks the launchd daemon and provider tools
/// before reporting success.
@Observable
final class RelaySetupInstaller {

    enum Status: Equatable {
        /// Not started yet — entered when the onboarding step is reached.
        case idle
        /// Installer is running. `message` is the most recent line
        /// emitted by the outer workflow; surface it as live status text.
        /// `progress` is below 1.0 when a trustworthy `RELAY_PROGRESS:`
        /// marker has arrived, or nil while activity is indeterminate.
        case running(message: String, progress: Double?)
        /// Bootstrap finished cleanly; the speech model, skills and
        /// orchestrator are ready.
        case succeeded
        /// Bootstrap exited non-zero or failed to launch. The message
        /// is human-readable; relay-bridge logs the underlying detail
        /// to stdout/stderr (visible in Console).
        case failed(message: String)
    }

    private(set) var status: Status = .idle

    /// RR-661: the voice model and the provider's CLI are in place, so a
    /// download setup doesn't wait for can start without slowing them.
    var downloadsFinished: Bool { status == .succeeded || installScriptStarted }

    @ObservationIgnored
    private var installScriptStarted = false

    @ObservationIgnored
    private var process: Process?

    @ObservationIgnored
    private var outputPipe: Pipe?

    @ObservationIgnored
    private var progressState = RelaySetupProgressState()

    /// RR-571: shared with the installer a retry creates, so the incident
    /// carries over and each attempt is counted.
    @ObservationIgnored
    private let incident: SetupIncident

    /// RR-570: the app downloads the voice model itself before the setup
    /// script runs; relay-bridge no longer fetches it.
    @ObservationIgnored
    private let voiceModel: VoiceModelDownload

    /// RR-572: the app installs the chosen provider's CLI, and only that one.
    @ObservationIgnored
    private let providerCLI: ProviderCLIInstall

    /// Blocking: Claude's lookup may ask the launch shell.
    @ObservationIgnored
    private let isCLIInstalled: (GeneralConfig.AgentProvider) -> Bool

    /// Blocking: whether setup is already complete, for a provider or for any
    /// agent. RR-575: the base-Mac harness checks its own fake home here.
    @ObservationIgnored
    private let isReady: (GeneralConfig.AgentProvider?) -> Bool

    /// The `relay-orchestrator` launcher and the environment it runs in.
    @ObservationIgnored
    private let scriptPath: () -> String?

    @ObservationIgnored
    private let scriptEnvironment: [String: String]

    init(
        incident: SetupIncident = .shared,
        voiceModel: VoiceModelDownload = .shared,
        providerCLI: ProviderCLIInstall = .shared,
        isCLIInstalled: @escaping (GeneralConfig.AgentProvider) -> Bool = { RelaySetupInstaller.cliInstalled(for: $0) },
        isReady: @escaping (GeneralConfig.AgentProvider?) -> Bool = { provider in
            provider.map { RelaySetupInstaller.alreadyInstalled(for: $0) } ?? RelaySetupInstaller.alreadyInstalled
        },
        scriptPath: @escaping () -> String? = RelaySetupInstaller.relayOrchestratorScriptPath,
        scriptEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.incident = incident
        self.voiceModel = voiceModel
        self.providerCLI = providerCLI
        self.isCLIInstalled = isCLIInstalled
        self.isReady = isReady
        self.scriptPath = scriptPath
        self.scriptEnvironment = scriptEnvironment
    }

    /// True when every runtime dependency a session needs is on disk:
    /// the Kokoro speech-model files, an agent CLI, the orchestrator,
    /// AND the relay voice command/skill files. relay-bridge
    /// runs the install path if any one is missing, so the SwiftUI must
    /// check the same union — otherwise onboarding's voiceSetup would
    /// short-circuit to .succeeded while a missing piece still needed
    /// installing, and the user would discover it only when starting a
    /// session (or starting relay-bridge inside an agent session).
    static var alreadyInstalled: Bool {
        commonRuntimeInstalled && anyAgentCLIInstalled
    }

    static func alreadyInstalled(for provider: GeneralConfig.AgentProvider) -> Bool {
        commonRuntimeInstalled && cliInstalled(for: provider)
    }

    static func cliInstalled(
        for provider: GeneralConfig.AgentProvider,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:),
        claudeShellLookup: () -> String? = { ProcessManager.lookUpClaudeInLaunchShell() }
    ) -> Bool {
        switch provider {
        case .codex:
            return codexCLIPaths.contains(where: isExecutable)
        case .claude:
            return ClaudeAuth.resolveBinary(
                isExecutable: isExecutable,
                shellLookup: claudeShellLookup
            ) != nil
        }
    }

    private static var commonRuntimeInstalled: Bool {
        KokoroVoiceModel.isInstalled()
            && RelaySkillFiles.allInstalled(fileManager: FileManager.default)
            && orchestratorReady
    }

    private static var anyAgentCLIInstalled: Bool {
        cliInstalled(for: .codex) || cliInstalled(for: .claude)
    }

    /// RR-572: a standalone Codex CLI counts, not only the desktop apps'.
    static var codexCLIPaths: [String] { CodexCLI.candidatePaths() }

    private static var orchestratorPlistPath: String {
        (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/LaunchAgents/com.relay.orchestrator.plist")
    }

    /// An installed service gets this long to answer before setup counts it
    /// as missing: after an update it is restarting, not gone.
    static let orchestratorRestartGrace: TimeInterval = 10

    /// Just after the Mac starts, macOS starts every login item at once and
    /// scans each program the first time it runs, so the service can take
    /// well over `orchestratorRestartGrace` to answer.
    static let orchestratorBootGrace: TimeInterval = 30

    /// How long after the Mac starts it still counts as just started.
    static let recentBootWindow: TimeInterval = 5 * 60

    static func orchestratorGrace(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        uptime < recentBootWindow ? orchestratorBootGrace : orchestratorRestartGrace
    }

    /// Blocking, up to `grace`: an installed service that doesn't answer yet
    /// is started, then asked again until it answers or the time is up. Call
    /// off the main thread.
    static func orchestratorReady(grace: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(grace)
        var started = false
        while true {
            if orchestratorReady { return true }
            guard FileManager.default.fileExists(atPath: orchestratorPlistPath),
                  Date() < deadline else { return false }
            if !started {
                startOrchestrator()
                started = true
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Loads the service's login item if macOS hasn't, then starts it unless
    /// it is already running. Blocking.
    private static func startOrchestrator() {
        if !launchdJobLoaded {
            _ = runLaunchctl(["bootstrap", "gui/\(getuid())", orchestratorPlistPath])
        }
        _ = runLaunchctl(["kickstart", "gui/\(getuid())/com.relay.orchestrator"])
    }

    /// Blocking: runs `launchctl print` and a health request. Call off the
    /// main thread.
    static var orchestratorReady: Bool {
        guard FileManager.default.fileExists(atPath: orchestratorPlistPath), launchdJobLoaded else { return false }

        let portFile = RelayRuntimePath.orchestratorPortFile
        guard let rawPort = try? String(contentsOfFile: portFile, encoding: .utf8),
              let port = Int(rawPort.trimmingCharacters(in: .whitespacesAndNewlines)),
              port > 0,
              let url = URL(string: "http://127.0.0.1:\(port)/v1/health") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.5
        let semaphore = DispatchSemaphore(value: 0)
        var healthy = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            healthy = (response as? HTTPURLResponse)?.statusCode == 200
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 0.75) == .success else { return false }
        return healthy
    }

    private static var launchdJobLoaded: Bool {
        runLaunchctl(["print", "gui/\(getuid())/com.relay.orchestrator"])
    }

    private static func runLaunchctl(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Begin the bootstrap if it isn't already running. Idempotent —
    /// safe to call from `.onAppear` even if the user navigates back
    /// and forward across the step. RR-620: `reinstall` runs every step
    /// even when setup is complete: the voice model downloads again and the
    /// provider's CLI installs again.
    func install(for provider: GeneralConfig.AgentProvider? = nil, reinstall: Bool = false) {
        if case .running = status { return }
        let previous = status
        installScriptStarted = false
        // RR-565: the check runs `launchctl`, a health request and a shell
        // lookup, so it stays off the main thread.
        status = .running(message: "Checking setup\u{2026}", progress: nil)
        let isReady = isReady
        DispatchQueue.global(qos: .userInitiated).async {
            let alreadyReady = !reinstall && isReady(provider)
            DispatchQueue.main.async { [weak self] in
                self?.install(for: provider, alreadyReady: alreadyReady, previous: previous, reinstall: reinstall)
            }
        }
    }

    private func install(
        for provider: GeneralConfig.AgentProvider?,
        alreadyReady: Bool,
        previous: Status,
        reinstall: Bool
    ) {
        if !reinstall, case .succeeded = previous, provider == nil || alreadyReady {
            status = .succeeded
            return
        }
        // Setup is already healthy — short-circuit to succeeded so the
        // onboarding step's `onChange(of: status)` handler fires the
        // auto-advance, instead of leaving the UI parked on the idle
        // "Preparing…" spinner forever (the original bug: install() was
        // gated by the same alreadyInstalled check on the caller side,
        // so on a re-run with a healthy setup nothing ever advanced
        // status off .idle and the screen sat stuck).
        let (incidentID, retryAttempt) = incident.beginAttempt()
        let correlationID = UUID().uuidString.lowercased()
        RelayDiagnostics.shared.record(
            process: "setup",
            phase: "setup",
            outcome: "started",
            incidentID: incidentID,
            retryAttempt: retryAttempt,
            correlationID: correlationID,
            provider: provider?.rawValue
        )
        if alreadyReady {
            status = .succeeded
            RelayDiagnostics.shared.record(
                process: "setup",
                phase: "setup",
                outcome: "ready",
                incidentID: incidentID,
                retryAttempt: retryAttempt,
                correlationID: correlationID,
                provider: provider?.rawValue
            )
            incident.finish()
            return
        }
        downloadVoiceModel(incidentID: incidentID, retryAttempt: retryAttempt, correlationID: correlationID,
                           provider: provider, redownload: reinstall) { [weak self] in
            self?.installProviderCLI(provider, reinstall: reinstall, incidentID: incidentID,
                                     retryAttempt: retryAttempt, correlationID: correlationID) { [weak self] in
                self?.runInstallScript(for: provider, incidentID: incidentID, retryAttempt: retryAttempt,
                                       correlationID: correlationID)
            }
        }
    }

    /// RR-572: installs the chosen provider's CLI when it is missing, then
    /// continues. Setup without a chosen provider installs none, and a Codex
    /// choice never installs Claude. A failure stops setup with its reason.
    private func installProviderCLI(
        _ provider: GeneralConfig.AgentProvider?,
        reinstall: Bool,
        incidentID: String,
        retryAttempt: Int,
        correlationID: String,
        then next: @escaping () -> Void
    ) {
        guard let provider else {
            next()
            return
        }
        let isCLIInstalled = isCLIInstalled
        DispatchQueue.global(qos: .userInitiated).async {
            let installed = !reinstall && isCLIInstalled(provider)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard !installed else {
                    next()
                    return
                }
                self.status = .running(message: Self.providerInstallMessage(provider), progress: nil)
                self.providerCLI.ensure(provider) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        next()
                    case .failure(let error):
                        // RR-571: the install's error, as the item and its cause.
                        let failure = SetupFailure(providerInstall: error)
                        self.incident.fail(failure)
                        self.status = .failed(message: Self.failureMessage(
                            failure,
                            provider: provider,
                            incidentID: incidentID,
                            detail: SetupFailure.downloadDetail(error)
                        ))
                        RelayDiagnostics.shared.record(
                            process: "setup",
                            phase: "provider_install",
                            outcome: "failed",
                            incidentID: incidentID,
                            retryAttempt: retryAttempt,
                            correlationID: correlationID,
                            provider: provider.rawValue,
                            summary: "provider install failed",
                            attributes: failure.diagnosticAttributes
                        )
                    }
                }
            }
        }
    }

    static func providerInstallMessage(_ provider: GeneralConfig.AgentProvider) -> String {
        switch provider {
        case .claude: return "Installing Claude Code\u{2026}"
        case .codex: return "Installing the Codex CLI\u{2026}"
        }
    }

    /// Fetches the voice model in the app, with byte progress, then continues.
    /// A failure stops setup with the downloader's reason; Retry resumes it.
    private func downloadVoiceModel(
        incidentID: String,
        retryAttempt: Int,
        correlationID: String,
        provider: GeneralConfig.AgentProvider?,
        redownload: Bool,
        then next: @escaping () -> Void
    ) {
        guard redownload || !voiceModel.isInstalled else {
            next()
            return
        }
        status = .running(message: "Downloading the voice model\u{2026}", progress: nil)
        voiceModel.ensure(redownload: redownload) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                next()
            case .failure(let error):
                // RR-571: the downloader's error, as the item and its cause.
                let failure = SetupFailure(voiceModelDownload: error)
                self.incident.fail(failure)
                self.status = .failed(message: Self.failureMessage(
                    failure,
                    provider: provider,
                    incidentID: incidentID,
                    detail: SetupFailure.downloadDetail(error)
                ))
                RelayDiagnostics.shared.record(
                    process: "setup",
                    phase: "voice_model_download",
                    outcome: "failed",
                    incidentID: incidentID,
                    retryAttempt: retryAttempt,
                    correlationID: correlationID,
                    provider: provider?.rawValue,
                    summary: "voice model download failed",
                    attributes: failure.diagnosticAttributes
                )
            }
        }
    }

    private func runInstallScript(
        for provider: GeneralConfig.AgentProvider?,
        incidentID: String,
        retryAttempt: Int,
        correlationID: String
    ) {
        installScriptStarted = true
        guard let scriptPath = scriptPath() else {
            let failure = SetupFailure(item: .setup, reason: .componentMissing)
            incident.fail(failure)
            status = .failed(message: Self.failureMessage(failure, provider: provider, incidentID: incidentID))
            RelayDiagnostics.shared.record(
                process: "setup",
                phase: "setup",
                outcome: "failed",
                incidentID: incidentID,
                retryAttempt: retryAttempt,
                correlationID: correlationID,
                provider: provider?.rawValue,
                summary: "bundled launcher unavailable",
                attributes: failure.diagnosticAttributes
            )
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: scriptPath)
        proc.arguments = ["--install"]
        var environment = scriptEnvironment
        environment["RELAY_APP_SESSION_ID"] = RelayDiagnostics.shared.appSessionID
        environment["RELAY_CORRELATION_ID"] = correlationID
        environment["RELAY_INCIDENT_ID"] = incidentID
        environment["RELAY_RETRY_ATTEMPT"] = String(retryAttempt)
        // relay-bridge checks the selected provider's CLI, which the app has
        // installed by now; it never installs one itself (RR-572).
        if let provider {
            environment["RELAY_RUNNER_PROVIDER"] = provider.rawValue
        }
        proc.environment = environment
        // Inherit env (PATH for Homebrew etc.) but null stdin so any
        // stray prompts don't hang the install indefinitely.
        proc.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        outputPipe = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { [weak self] in
                self?.consume(data: data, flush: data.isEmpty)
            }
        }

        let isReady = isReady
        proc.terminationHandler = { [weak self] proc in
            // The provider check is blocking, so it runs here, off the main thread.
            let providerReady = provider == nil || isReady(provider)
            DispatchQueue.main.async {
                guard let self else { return }
                self.outputPipe?.fileHandleForReading.readabilityHandler = nil
                self.outputPipe = nil
                self.process = nil
                self.consume(data: Data(), flush: true)
                let failure = Self.failure(
                    terminationStatus: proc.terminationStatus,
                    provider: provider,
                    providerReady: providerReady,
                    reported: self.progressState.failure
                )
                self.status = Self.terminalStatus(
                    terminationStatus: proc.terminationStatus,
                    provider: provider,
                    providerReady: providerReady,
                    failure: failure,
                    incidentID: incidentID
                )
                if let failure { self.incident.fail(failure) }
                if proc.terminationStatus == 0 {
                    if let provider, !providerReady {
                        RelayDiagnostics.shared.record(
                            process: "setup",
                            phase: "provider_readiness",
                            outcome: "failed",
                            incidentID: incidentID,
                            retryAttempt: retryAttempt,
                            correlationID: correlationID,
                            provider: provider.rawValue,
                            summary: "provider command unavailable",
                            attributes: failure?.diagnosticAttributes ?? [:]
                        )
                        return
                    }
                    RelayDiagnostics.shared.record(
                        process: "setup",
                        phase: "setup",
                        outcome: "ready",
                        incidentID: incidentID,
                        retryAttempt: retryAttempt,
                        correlationID: correlationID,
                        provider: provider?.rawValue
                    )
                    self.incident.finish()
                } else {
                    RelayDiagnostics.shared.record(
                        process: "setup",
                        phase: "setup",
                        outcome: "failed",
                        incidentID: incidentID,
                        retryAttempt: retryAttempt,
                        correlationID: correlationID,
                        provider: provider?.rawValue,
                        summary: "setup process exited",
                        attributes: (failure?.diagnosticAttributes ?? [:])
                            .merging(["exit_code": String(proc.terminationStatus)]) { current, _ in current }
                    )
                }
            }
        }

        process = proc
        // Retry must start indeterminate even if a prior attempt reached a
        // nested phase's terminal marker.
        progressState.reset()
        // RR-571: each step skips what is already done, so a retry carries
        // on from the item that stopped.
        status = .running(
            message: retryAttempt > 1 ? "Picking up where setup stopped\u{2026}" : "Starting setup…",
            progress: nil
        )

        do {
            try proc.run()
        } catch {
            self.process = nil
            self.outputPipe?.fileHandleForReading.readabilityHandler = nil
            self.outputPipe = nil
            let failure = SetupFailure(item: .setup, reason: .componentMissing)
            incident.fail(failure)
            status = .failed(message: Self.failureMessage(failure, provider: provider, incidentID: incidentID))
            RelayDiagnostics.shared.record(
                process: "setup",
                phase: "setup",
                outcome: "failed",
                incidentID: incidentID,
                retryAttempt: retryAttempt,
                correlationID: correlationID,
                provider: provider?.rawValue,
                summary: error.localizedDescription,
                attributes: failure.diagnosticAttributes
            )
        }
    }

    // MARK: - Output parsing

    /// RR-571: why setup stopped, or nil when it finished. A step that exits
    /// without reporting a cause is still a failure, named generically.
    static func failure(
        terminationStatus: Int32,
        provider: GeneralConfig.AgentProvider?,
        providerReady: Bool,
        reported: SetupFailure?
    ) -> SetupFailure? {
        guard terminationStatus == 0 else {
            return reported ?? SetupFailure(item: .setup, reason: .unknown)
        }
        if provider != nil, !providerReady {
            return SetupFailure(item: .providerCLI, reason: .installerFailed)
        }
        return nil
    }

    static func terminalStatus(
        terminationStatus: Int32,
        provider: GeneralConfig.AgentProvider?,
        providerReady: Bool,
        failure reported: SetupFailure?,
        incidentID: String
    ) -> Status {
        guard let failure = Self.failure(
            terminationStatus: terminationStatus,
            provider: provider,
            providerReady: providerReady,
            reported: reported
        ) else {
            return .succeeded
        }
        if terminationStatus == 0, let provider {
            // Setup ran to the end, but the provider's command isn't there.
            return .failed(
                message: "\(provider.displayName) setup finished, but the \(provider.displayName) command is still missing. Incident \(incidentID)."
            )
        }
        return .failed(message: failureMessage(failure, provider: provider, incidentID: incidentID))
    }

    /// The specific cause and what to do, with the incident ID kept on
    /// screen for support.
    static func failureMessage(
        _ failure: SetupFailure,
        provider: GeneralConfig.AgentProvider?,
        incidentID: String,
        detail: String? = nil
    ) -> String {
        "\(failure.message(providerName: provider?.displayName, detail: detail)) Incident \(incidentID)."
    }

    /// Apply a raw pipe chunk to the running status. Decoding lives in
    /// `RelaySetupProgressState` so chunk boundaries cannot corrupt markers.
    private func consume(data: Data, flush: Bool = false) {
        guard case .running = status else { return }
        let lines = progressState.consume(data, flush: flush)
        for line in lines {
            NSLog("[RelaySetupInstaller] %@", String(line.prefix(300)))
        }
        guard !lines.isEmpty else { return }
        status = .running(
            message: progressState.message,
            progress: progressState.progress
        )
    }

    // MARK: - Path resolution

    /// Resolve the orchestrator installer. Prefer the bundled copy at
    /// Contents/SharedSupport/scripts/relay-orchestrator; fall back to the
    /// repo's scripts/ dir for `swift run`-style local iteration.
    static func relayOrchestratorScriptPath() -> String? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/SharedSupport/scripts/relay-orchestrator")
            .path
        if fm.isExecutableFile(atPath: bundled) { return bundled }
        let repoLocal = fm.currentDirectoryPath + "/scripts/relay-orchestrator"
        if fm.isExecutableFile(atPath: repoLocal) { return repoLocal }
        return nil
    }
}

/// RR-571: one incident spans a failed setup and every retry of it, even when
/// each retry runs in a fresh installer, so the incident ID stays the same on
/// screen and the support journal counts the attempts. Use from the main
/// thread.
final class SetupIncident {
    static let shared = SetupIncident()

    private(set) var incidentID: String?
    private(set) var attempt = 0
    /// What stopped the last attempt; nil before the first failure.
    private(set) var lastFailure: SetupFailure?

    private let makeID: () -> String

    init(makeID: @escaping () -> String = RelayDiagnostics.makeIncidentID) {
        self.makeID = makeID
    }

    /// Starts an attempt: a new incident after a success, otherwise the next
    /// attempt of the open one.
    func beginAttempt() -> (incidentID: String, attempt: Int) {
        let id = incidentID ?? makeID()
        incidentID = id
        attempt += 1
        return (id, attempt)
    }

    func fail(_ failure: SetupFailure) {
        lastFailure = failure
    }

    /// An item still unready after setup finished: reopens the incident if
    /// that attempt closed it, so the failure has an ID to show and Retry
    /// continues it.
    func failAfterSetup(_ failure: SetupFailure) -> (incidentID: String, attempt: Int) {
        let id = incidentID ?? makeID()
        if incidentID == nil { attempt = 1 }
        incidentID = id
        lastFailure = failure
        return (id, attempt)
    }

    func finish() {
        incidentID = nil
        attempt = 0
        lastFailure = nil
    }
}
