import FluidAudio
import Foundation

/// RR-565: the items Relay Runner registers at launch. Each probe
/// runs off the main thread. Later tickets (RR-569 Git, RR-570 downloads,
/// RR-572 providers) replace an item by registering one with the same id.
enum SetupReadinessItems {
    static func registerDefaults(
        in model: SetupReadinessModel,
        provider: @escaping () -> GeneralConfig.AgentProvider,
        workingDirectory: @escaping () -> String,
        speechModel: @escaping () -> String,
        speechReadiness: @escaping () -> SetupRuntimeReadiness,
        lipReadingModel: @escaping () -> LipReadingModelInstall
    ) {
        model.register(git())
        model.register(voiceModel())
        model.register(speechRecognition(model: speechModel, readiness: speechReadiness))
        model.register(providerCLI(provider: provider))
        model.register(providerSignIn(provider: provider, workingDirectory: workingDirectory))
        model.register(orchestrator())
        model.register(trueWhisperModel(install: lipReadingModel))
    }

    // MARK: - Git

    static let gitMissingDetail =
        "Git comes with Apple's command line developer tools, which aren't installed on this Mac."

    static func git() -> SetupItem {
        SetupItem(id: .git, title: "Git", order: 10, resumeStep: .voiceSetup, makeProbe: {
            let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
            return { gitState(searchPath: path) }
        })
    }

    /// `/usr/bin/git` is Apple's stub: on a Mac without the command line tools
    /// running it opens the install dialog, so it is never run. It counts only
    /// when `xcode-select` names a developer folder that holds a real Git.
    /// Any other Git on the search path must answer `--version`.
    static func gitState(
        searchPath: String,
        extraDirectories: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:),
        run: (String, [String]) -> (status: Int32, output: String)? = { runTool($0, $1) }
    ) -> SetupItemState {
        var seen = Set<String>()
        let directories = searchPath.split(separator: ":").map(String.init) + extraDirectories
        for directory in directories where !directory.isEmpty {
            let candidate = (directory as NSString).appendingPathComponent("git")
            guard seen.insert(candidate).inserted, isExecutable(candidate) else { continue }
            if candidate == "/usr/bin/git" {
                guard let developer = run("/usr/bin/xcode-select", ["-p"]), developer.status == 0 else { continue }
                let folder = developer.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if !folder.isEmpty, isExecutable((folder as NSString).appendingPathComponent("usr/bin/git")) {
                    return .ready
                }
                continue
            }
            if let version = run(candidate, ["--version"]), version.status == 0,
               version.output.hasPrefix("git version") {
                return .ready
            }
        }
        return .missing(gitMissingDetail)
    }

    // MARK: - Voice model

    /// RR-570: Relay Runner downloads the voice model itself; the item shows
    /// that download's bytes, and a failed download blocks with its reason.
    static func voiceModel(download: VoiceModelDownload = .shared) -> SetupItem {
        var item = SetupItem(id: .voiceModel, title: "Voice model", order: 20, resumeStep: .voiceSetup, makeProbe: {
            let directory = KokoroVoiceModel.directory
            return { KokoroVoiceModel.isInstalled(in: directory) ? .ready : .missing(nil) }
        })
        item.current = { probed in voiceModelState(probed: probed, download: download.state, totalBytes: download.totalBytes) }
        item.download = { SetupItemDownload(receivedBytes: download.receivedBytes, totalBytes: download.totalBytes) }
        return item
    }

    static func voiceModelState(
        probed: SetupItemState,
        download: VoiceModelDownload.State,
        totalBytes: Int64
    ) -> SetupItemState {
        switch download {
        case .idle: return probed
        case .finished: return .ready
        case .downloading(let received):
            return .installing("\(RelayDownloadError.size(received)) of \(RelayDownloadError.size(totalBytes))")
        case .failed(let message): return probed.isReady ? probed : .failed(message)
        }
    }

    // MARK: - True Whisper

    /// RR-661: the models True Whisper reads lips with. Listed with its
    /// download once the user chose to use it; nothing in setup waits for it.
    static func trueWhisperModel(
        install: @escaping () -> LipReadingModelInstall,
        isChosen: @escaping () -> Bool = { OnboardingResumeState.trueWhisperAnswer == .use }
    ) -> SetupItem {
        var item = SetupItem(id: .trueWhisperModel, title: "True Whisper model", isRequired: false, order: 70,
                             resumeStep: .voiceSetup, makeProbe: {
            let files = install().download.files
            return { LipReadingModel.isInstalled(files) ? .ready : .missing(nil) }
        })
        item.current = { probed in
            let download = install().download
            return voiceModelState(probed: probed, download: download.state, totalBytes: download.totalBytes)
        }
        item.download = {
            let install = install()
            guard isChosen() || install.choice != nil else { return nil }
            var received = install.bytesOnDisk
            if case .downloading(let bytes) = install.download.state { received = bytes }
            return SetupItemDownload(receivedBytes: received, totalBytes: install.download.totalBytes)
        }
        return item
    }

    // MARK: - Speech recognition

    static let speechWaitsForMicrophoneDetail =
        "It downloads once Relay Runner can use the microphone."

    static func speechRecognition(
        model: @escaping () -> String,
        readiness: @escaping () -> SetupRuntimeReadiness
    ) -> SetupItem {
        var item = SetupItem(id: .speechModel, title: "Speech recognition model", order: 30,
                             resumeStep: .voiceSetup, makeProbe: {
            let name = model()
            return {
                guard let resolved = try? STTModel.resolve(name) else {
                    return .failed("The selected speech model isn't available on this Mac.")
                }
                let version = resolved.asrVersion
                return AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: version), version: version)
                    ? .ready
                    : .missing(speechWaitsForMicrophoneDetail)
            }
        })
        item.current = { probed in speechState(probed: probed, readiness: readiness()) }
        // RR-570: only Phonon has a pinned manifest, so only its size is known.
        item.download = {
            guard let resolved = try? STTModel.resolve(model()), resolved == .phonon2 else { return nil }
            let total = PhononManifest.totalBytes(PhononManifest.files)
            let fraction = STTModelPreparation.downloadFraction(for: resolved) ?? 0
            return SetupItemDownload(receivedBytes: Int64(Double(total) * fraction), totalBytes: total)
        }
        return item
    }

    /// A model on disk is ready even while it loads, so a normal launch never
    /// waits on it; a download shows its progress and a failure blocks.
    static func speechState(probed: SetupItemState, readiness: SetupRuntimeReadiness) -> SetupItemState {
        switch readiness {
        case .ready: return .ready
        case .failed(let message): return .failed(message)
        case .preparing(let message): return probed.isReady ? probed : .installing(message)
        case .notStarted: return probed
        }
    }

    // MARK: - Provider

    static func providerCLI(
        provider: @escaping () -> GeneralConfig.AgentProvider,
        install: ProviderCLIInstall = .shared
    ) -> SetupItem {
        var item = SetupItem(id: .providerCLI, title: "Coding agent", order: 40, resumeStep: .voiceSetup, makeProbe: {
            let provider = provider()
            return {
                guard RelaySetupInstaller.cliInstalled(for: provider) else {
                    return .missing("\(provider.displayName) isn't installed yet.")
                }
                return RelaySkillFiles.allInstalled()
                    ? .ready
                    : .missing("Relay's \(provider.displayName) tools aren't installed yet.")
            }
        })
        // RR-572: setup installs the chosen provider's CLI; the item shows
        // that install, and Claude Code's download bytes.
        item.current = { probed in providerCLIState(probed: probed, provider: provider(), install: install.state) }
        item.download = { install.download }
        return item
    }

    static func providerCLIState(
        probed: SetupItemState,
        provider: GeneralConfig.AgentProvider,
        install: ProviderCLIInstall.State
    ) -> SetupItemState {
        // RR-620: onboarding installs the CLI again even when it is in
        // place, and that install shows too.
        switch install {
        case .idle, .finished:
            return probed
        case .working(let installing, let message):
            return installing == provider ? .installing(message) : probed
        case .downloading(let received, let total):
            return provider != .claude
                ? probed
                : .installing("\(RelayDownloadError.size(received)) of \(RelayDownloadError.size(total))")
        case .failed(let failed, let message):
            return failed == provider && !probed.isReady ? .failed(message) : probed
        }
    }

    static func providerSignIn(
        provider: @escaping () -> GeneralConfig.AgentProvider,
        workingDirectory: @escaping () -> String
    ) -> SetupItem {
        SetupItem(id: .providerSignIn, title: "Coding agent sign-in", order: 50, resumeStep: .agentLogin, makeProbe: {
            let provider = provider()
            let directory = WorkspaceFolder.url(from: workingDirectory()).path
            return {
                switch provider {
                case .codex:
                    return CodexAuth.isAuthenticated ? .ready : .missing("Sign in to Codex with ChatGPT.")
                case .claude:
                    switch ClaudeAuth.readiness(workingDirectory: directory) {
                    case .verified: return .ready
                    case .unavailable(let message): return .missing(message)
                    }
                }
            }
        })
    }

    // MARK: - Orchestrator

    static func orchestrator() -> SetupItem {
        SetupItem(id: .orchestrator, title: "Relay background service", order: 60, resumeStep: .voiceSetup,
                  makeProbe: {
            {
                RelaySetupInstaller.orchestratorReady(grace: RelaySetupInstaller.orchestratorGrace())
                    ? .ready : .missing(nil)
            }
        })
    }

    // MARK: - Tools

    /// Runs a tool with a short timeout. Nil when it can't start or times out.
    static func runTool(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval = 5
    ) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
