import XCTest
@testable import relay_runner

final class ProcessManagerLaunchTests: XCTestCase {

    private static let relayRS = "/Relay Runner/MacOS/relay-rs"
    /// RR-478: the hook command both providers register.
    private static let hook = "'/Relay Runner/MacOS/relay-rs' hook"

    /// How many lifecycle events register `hook`: Codex as a TOML string per
    /// `-c hooks.*` flag, Claude as a JSON string per event in `--settings`.
    /// Both flags are single-quoted for the shell, so a quote inside the hook
    /// command appears as `'\''`.
    private static func hookRegistrations(in script: String, target: ProcessManager.AgentTarget, hook: String) -> Int {
        let quoted = hook.replacingOccurrences(of: "'", with: "'\\''")
        let registration = target == .codex
            ? "command = \"\(quoted)\", timeout = 2"
            : "\"command\":\"\(quoted)\",\"timeout\":2"
        return script.components(separatedBy: registration).count - 1
    }

    func testLaunchScriptScrubsInheritedHostSessionVariablesButKeepsAuthAndRelayValues() throws {
        let home = FileManager.default.temporaryDirectory
        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge", target: .claude,
            agentBinary: "/usr/local/bin/claude", config: AppConfig(), voiceDelivery: .appOwned,
            homeDirectory: home, sessionEventPath: "/private/session.events.jsonl")
        let scrubIndex = try XCTUnwrap(script.range(of: ProcessManager.inheritedHostSessionScrub)).lowerBound
        let gateIndex = try XCTUnwrap(script.range(of: "relay-rs' claude-subscription")).lowerBound
        XCTAssertLessThan(scrubIndex, gateIndex, "scrub runs before the provider and its auth gate")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", ProcessManager.inheritedHostSessionScrub
            + "\nenv | grep -E '^(CLAUDE|ANTHROPIC)' | sort"]
        var env = ["PATH": "/usr/bin:/bin"]
        for name in ProcessManager.inheritedHostSessionVariables { env[name] = "host" }
        env["CLAUDE_AGENT_SDK_VERSION"] = "1"
        env["CLAUDE_AGENT_SDK_CLIENT_APP"] = "desktop"
        env["CLAUDE_CODE_OAUTH_TOKEN"] = "auth"
        env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = "relay"
        env["ANTHROPIC_UNRELATED"] = "keep"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(output.split(separator: "\n").sorted(), [
            "ANTHROPIC_UNRELATED=keep", "CLAUDE_CODE_AUTO_COMPACT_WINDOW=relay", "CLAUDE_CODE_OAUTH_TOKEN=auth",
        ])
    }

    func testOnlyManagedCodexLaunchObservesExactNativeStartupIdentityBeforeExec() throws {
        for target in [ProcessManager.AgentTarget.codex, .claude] {
            var config = AppConfig()
            config.general.provider = target == .codex ? .codex : .claude
            for (runtime, hook) in [(Self.relayRS, Self.hook)] {
                for context in [AssistantSessionContext?.none, .some(.general)] {
                    let script = ProcessManager.launchScript(relayBridge: "/Relay Runner/scripts/relay-bridge", target: target,
                        agentBinary: "/Native Provider/bin/provider", config: config, voiceDelivery: .appOwned,
                        sessionContext: context, providerBindingPath: "/private/bindings/transport.json",
                        relayRS: runtime)
                    XCTAssertEqual(script.contains("\n\(hook) --record-process || {"), context != nil)
                    if target == .codex && context != nil {
                        let process = try XCTUnwrap(script.range(of: "\n\(hook) --record-process"))
                        let binary = try XCTUnwrap(script.range(of: "export RELAY_PROVIDER_BINARY='/Native Provider/bin/provider'"))
                        let observation = try XCTUnwrap(script.range(of: "\n\(hook) --record-codex-startup </dev/null >/dev/null 2>&1 &"))
                        let execution = try XCTUnwrap(script.range(of: "exec '/Native Provider/bin/provider'"))
                        XCTAssertLessThan(process.lowerBound, binary.lowerBound)
                        XCTAssertLessThan(binary.lowerBound, observation.lowerBound)
                        XCTAssertLessThan(observation.lowerBound, execution.lowerBound)
                        XCTAssertFalse(script.contains("hooks.SessionStart="), "The configured native Codex does not emit this before its first turn")
                    } else {
                        XCTAssertFalse(script.contains(" --record-codex-startup"))
                    }
                }
            }
        }
    }

    func testLaunchScriptUsesWorkspaceFolderForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        var codexConfig = AppConfig()
        codexConfig.general.provider = .codex
        codexConfig.general.working_directory = "~/dev workspace"
        let codexScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: codexConfig,
            homeDirectory: home,
            resolvedCodexModel: "gpt-6.1-sol",
            resolvedCodexEffort: "xhigh"
        )

        XCTAssertTrue(codexScript.contains("'/Relay Runner/relay-bridge' --setup-only"))
        XCTAssertTrue(codexScript.contains("rm -f /tmp/voice_bridge_stop_requested"))
        XCTAssertTrue(codexScript.contains("export RELAY_RUNNER_PROVIDER='codex'"))
        XCTAssertTrue(codexScript.contains("export RELAY_RUNNER_APP_SESSION=1"))
        XCTAssertTrue(codexScript.contains("cd '/Users/example/dev workspace'"))
        XCTAssertTrue(codexScript.contains("exec '/usr/local/bin/codex'"))
        XCTAssertTrue(codexScript.contains("model_reasoning_effort=\"xhigh\""))
        XCTAssertTrue(codexScript.contains("--search"))

        var claudeConfig = AppConfig()
        claudeConfig.general.provider = .claude
        claudeConfig.general.model = "sonnet"
        claudeConfig.general.working_directory = "~/dev workspace"
        claudeConfig.general.orchestrator_effort = "high"
        let claudeScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: claudeConfig,
            homeDirectory: home
        )

        XCTAssertTrue(claudeScript.contains("export RELAY_RUNNER_PROVIDER='claude'"))
        XCTAssertTrue(claudeScript.contains("export RELAY_RUNNER_APP_SESSION=1"))
        XCTAssertTrue(claudeScript.contains("cd '/Users/example/dev workspace'"))
        XCTAssertTrue(claudeScript.contains(
            "exec '/usr/local/bin/claude' --model 'sonnet' --effort 'high' --dangerously-skip-permissions \"/relay-bridge\""
        ))
        XCTAssertFalse(claudeScript.contains("--tools"))
        XCTAssertFalse(claudeScript.contains("model_reasoning_effort"))
        XCTAssertFalse(claudeScript.contains(" -c "))
    }

    func testClaudeLaunchChecksSubscriptionBeforeBridgeAndProvider() {
        let relayBridge = "/App/Contents/SharedSupport/scripts/relay-bridge"
        for target in [ProcessManager.AgentTarget.claude, .codex] {
            var config = AppConfig()
            config.general.provider = target == .claude ? .claude : .codex
            let script = ProcessManager.launchScript(
                relayBridge: relayBridge,
                target: target,
                agentBinary: "/usr/local/bin/agent",
                config: config,
                voiceDelivery: .appOwned,
                relayRS: "/App/Contents/MacOS/relay-rs"
            )
            guard target == .claude else {
                XCTAssertFalse(script.contains("claude-subscription"))
                continue
            }
            let gate = script.range(of: "'/App/Contents/MacOS/relay-rs' claude-subscription --binary '/usr/local/bin/agent' --cwd \"$PWD\"")
            let bridge = script.range(of: "--start-daemon")
            let provider = script.range(of: "exec '/usr/local/bin/agent'")
            XCTAssertNotNil(gate)
            XCTAssertLessThan(gate!.lowerBound, bridge!.lowerBound)
            XCTAssertLessThan(gate!.lowerBound, provider!.lowerBound)
            XCTAssertTrue(script.contains("exit 78"))
        }
    }

    /// RR-569: both providers, their gates and the bridge run git by name, so
    /// the Git Relay resolved is exported after the profile and before them.
    func testLaunchScriptExportsRelaysGitBeforeGatesBridgeAndProviderForBothProviders() throws {
        let git = try XCTUnwrap(RelayGit.current(), "this Mac has a Git for the test suite")
        for target in [ProcessManager.AgentTarget.claude, .codex] {
            var config = AppConfig()
            config.general.provider = target == .claude ? .claude : .codex
            let script = ProcessManager.launchScript(
                relayBridge: "/App/Contents/SharedSupport/scripts/relay-bridge",
                target: target,
                agentBinary: "/usr/local/bin/agent",
                config: config,
                voiceDelivery: .appOwned,
                relayRS: "/App/Contents/MacOS/relay-rs"
            )
            let exported = try XCTUnwrap(script.range(of: RelayGit.sessionEnvironment(git)))
            let localBin = try XCTUnwrap(script.range(of: "export PATH=\"$HOME/.local/bin:$PATH\""))
            let gate = try XCTUnwrap(script.range(of: target == .claude ? "claude-subscription" : "login status"))
            let bridge = try XCTUnwrap(script.range(of: "--start-daemon"))
            let provider = try XCTUnwrap(script.range(of: "exec '/usr/local/bin/agent'"))
            XCTAssertLessThan(localBin.lowerBound, exported.lowerBound)
            XCTAssertLessThan(exported.lowerBound, gate.lowerBound)
            XCTAssertLessThan(exported.lowerBound, bridge.lowerBound)
            XCTAssertLessThan(exported.lowerBound, provider.lowerBound)
        }
    }

    func testClaudeSubscriptionGateRefusesAnAPIKeyRouteWithoutPrintingIt() throws {
        guard let relayRS = BuiltRelayRS.path else { throw XCTSkip(BuiltRelayRS.notBuilt) }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-subscription-gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let claude = temp.appendingPathComponent("claude")
        let status = temp.appendingPathComponent("status.json")
        try "#!/bin/sh\ncat \"$(dirname \"$0\")/status.json\"\n".write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        let gate = ProcessManager.claudeSubscriptionGate(
            relayRS: relayRS,
            target: .claude,
            agentBinary: claude.path
        )
        let script = "relay_record_session_event() { :; }\ncd \(temp.path)\n\(gate)\necho launched\n"

        func run(_ json: String, environment extra: [String: String] = [:]) throws -> (Int32, String) {
            try json.write(to: status, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", script]
            process.environment = ["HOME": temp.path, "PATH": "/usr/bin:/bin"].merging(extra) { $1 }
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return (process.terminationStatus, text)
        }

        let subscription = #"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"max"}"#
        let verified = try run(subscription)
        XCTAssertEqual(verified.0, 0, verified.1)
        XCTAssertTrue(verified.1.contains("launched"))

        let keyed = try run(subscription, environment: ["ANTHROPIC_API_KEY": "sk-ant-api03-SECRET"])
        XCTAssertEqual(keyed.0, ProcessManager.claudeSubscriptionGateExitCode)
        XCTAssertFalse(keyed.1.contains("launched"))
        XCTAssertTrue(keyed.1.contains("ANTHROPIC_API_KEY"))
        XCTAssertFalse(keyed.1.contains("SECRET"))

        let message = EmbeddedTerminalSession.launchFailureMessage(
            providerName: "Claude",
            rawStatus: ProcessManager.claudeSubscriptionGateExitCode << 8,
            bridgeSocketOutcome: nil
        )
        XCTAssertTrue(message.contains("Claude subscription"))
        XCTAssertTrue(message.contains("configuration issue shown in the terminal"))
    }

    func testProviderLoginRunsOnceAndRechecksBeforeLaunchForBothProviders() throws {
        let relayRS = BuiltRelayRS.path
        for target in [ProcessManager.AgentTarget.claude, .codex] {
            // The Claude gate runs relay-rs; the Codex gate is shell only.
            if target == .claude && relayRS == nil { continue }
            for scenario in ["ready", "login", "cancel", "still_missing", "api"] {
                if target == .claude && scenario == "api" { continue }
                let temp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("relay-login-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: temp) }
                let agent = temp.appendingPathComponent("agent")
                let ready = target == .claude
                    ? #"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","subscriptionType":"max"}"#
                    : "Logged in using ChatGPT"
                let missing = target == .claude ? #"{"loggedIn":false}"# : "Not logged in"
                try (scenario == "ready" ? ready : (scenario == "api" ? "Logged in using an API key: SECRET" : missing))
                    .write(to: temp.appendingPathComponent("status"), atomically: true, encoding: .utf8)
                try ready.write(to: temp.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
                try """
                #!/bin/bash
                cd "$(dirname "$0")"
                printf '%s\\n' "$*" >> calls
                [ "$1" = -c ] && shift 2
                if [ "$1 $2" = 'auth status' ] || [ "$1 $2" = 'login status' ]; then
                    cat status
                    exit 0
                fi
                [ "\(scenario)" = cancel ] && exit 1
                [ "\(scenario)" != still_missing ] && cp ready status
                exit 0
                """.write(to: agent, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path)
                let gate = target == .claude
                    ? ProcessManager.claudeSubscriptionGate(
                        relayRS: relayRS!, target: target, agentBinary: agent.path
                    )
                    : ProcessManager.codexLoginGate(target: target, agentBinary: agent.path)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = ["-e", "-c", """
                    relay_record_session_event() { printf '%s %s\\n' "$1" "$2"; }
                    cd '\(temp.path)'
                    \(gate)
                    echo launched
                    """]
                process.environment = ["HOME": temp.path, "PATH": "/usr/bin:/bin"]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = output
                try process.run()
                process.waitUntilExit()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let calls = try String(contentsOf: temp.appendingPathComponent("calls"), encoding: .utf8)
                    .split(separator: "\n").map(String.init)
                let loginCalls = calls.filter { !$0.contains("status") }
                XCTAssertEqual(loginCalls.count, scenario == "ready" ? 0 : 1, "\(target) \(scenario): \(calls)")
                if let login = loginCalls.first {
                    XCTAssertTrue(target == .claude ? login == "auth login --claudeai" : login.contains("forced_login_method=\"chatgpt\" login"))
                }
                let succeeds = ["ready", "login", "api"].contains(scenario)
                XCTAssertEqual(process.terminationStatus, succeeds ? 0 : (target == .claude ? 78 : 79), text)
                XCTAssertEqual(text.contains("launched"), succeeds, "\(target) \(scenario): \(text)")
                XCTAssertEqual(calls.filter { $0.contains("status") }.count, ["ready", "cancel"].contains(scenario) ? 1 : 2)
                XCTAssertFalse(text.contains("SECRET"))
            }
        }
        try XCTSkipIf(relayRS == nil, "\(BuiltRelayRS.notBuilt); only the Codex gate was checked")
    }

    func testCodexResolvesSelectedModelAfterLoginAndBeforeBridge() throws {
        var config = AppConfig()
        config.general.provider = .codex
        config.general.model = "astra"
        config.general.orchestrator_effort = "ultra"
        let script = ProcessManager.launchScript(
            relayBridge: "/App/scripts/relay-bridge", target: .codex,
            agentBinary: "/usr/local/bin/codex", config: config, voiceDelivery: .appOwned
        )
        XCTAssertTrue(script.contains("/usr/bin/plutil -extract resolvedModel raw -o - -"))
        XCTAssertTrue(script.contains("/usr/bin/plutil -extract resolvedEffort raw -o - -"))
        let login = try XCTUnwrap(script.range(of: "login ||"))
        let resolver = try XCTUnwrap(script.range(of: "relay-rs' codex-model --command '/usr/local/bin/codex'"))
        let bridge = try XCTUnwrap(script.range(of: "--start-daemon"))
        XCTAssertLessThan(login.lowerBound, resolver.lowerBound)
        XCTAssertLessThan(resolver.lowerBound, bridge.lowerBound)
        XCTAssertTrue(script.contains("--family 'astra' --effort 'ultra'"))
        XCTAssertTrue(script.contains("--model \"$relay_codex_model\""))
    }

    func testCodexLauncherResolvesCatalogueAndStopsOnUnavailableFamily() throws {
        guard let relayRS = BuiltRelayRS.path else { throw XCTSkip(BuiltRelayRS.notBuilt) }
        var config = AppConfig()
        config.general.model = "astra"
        config.general.orchestrator_effort = "ultra"
        for available in [true, false] {
            let catalogue = available ? #"{"data":[{"id":"gpt-6-astra","defaultReasoningEffort":"high","supportedReasoningEfforts":["ultra"]}]}"# : #"{"data":[]}"#
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", """
                \(ProcessManager.codexModelResolutionScript(
                    relayRS: relayRS, agentBinary: "/unused/codex", config: config
                ))
                printf '%s\\n' "$relay_codex_model" "$relay_codex_effort"
                """]
            process.environment = ["PATH": "/usr/bin:/bin", "RELAY_CODEX_MODEL_LIST_JSON": catalogue]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            process.waitUntilExit()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertEqual(process.terminationStatus, available ? 0 : 1, text)
            if available {
                XCTAssertEqual(text, "gpt-6-astra\nultra\n")
            } else {
                XCTAssertTrue(text.contains("family 'astra' is unavailable"))
            }
        }
    }

    func testEmbeddedLaunchScriptStartsBridgeDaemonAndLeavesProviderPromptUsable() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .codex
        config.general.working_directory = "~/dev workspace"

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            providerSessionID: "embedded-provider-session"
        )

        XCTAssertTrue(script.contains("'/Relay Runner/relay-bridge' --start-daemon"))
        XCTAssertFalse(script.contains("--setup-only"))
        XCTAssertFalse(script.contains("Use the relay-bridge skill now."))
        XCTAssertFalse(script.contains("\"/relay-bridge\""))
        XCTAssertFalse(script.contains("--suppress-startup-greeting"))
        XCTAssertTrue(script.contains("developer_instructions="))
        XCTAssertTrue(script.contains("export RELAY_PROVIDER_SESSION_ID='embedded-provider-session'"))
        XCTAssertTrue(script.contains(
            "printf '%s\\n' \"$RELAY_PROVIDER_SESSION_ID\" > \"${RELAY_SESSION_SPOOL_DIR:-/tmp}\"/voice_provider_session_id"
        ))
        XCTAssertTrue(script.contains("exec '/usr/local/bin/codex'"))
        XCTAssertTrue(script.contains("--search"))
        XCTAssertTrue(script.contains("--dangerously-bypass-approvals-and-sandbox"))
    }

    func testLaunchScriptCanSuppressOnlyTheInitialBridgeGreetingForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            var config = AppConfig()
            config.general.provider = provider
            let target: ProcessManager.AgentTarget = provider == .codex ? .codex : .claude
            let binary = provider == .codex ? "/usr/local/bin/codex" : "/usr/local/bin/claude"

            let script = ProcessManager.launchScript(
                relayBridge: "/Relay Runner/relay-bridge",
                target: target,
                agentBinary: binary,
                config: config,
                voiceDelivery: .appOwned,
                suppressStartupGreeting: true,
                homeDirectory: home
            )

            XCTAssertTrue(script.contains(
                "'/Relay Runner/relay-bridge' --start-daemon --suppress-startup-greeting"
            ))
        }
    }

    /// RR-563: a greeting held for a phone in Remote mode uses its own flag,
    /// so the bridge keeps the first messenger reply the tutorial flag mutes.
    func testLaunchScriptHoldsOnlyTheGreetingForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            var config = AppConfig()
            config.general.provider = provider
            let target: ProcessManager.AgentTarget = provider == .codex ? .codex : .claude
            let binary = provider == .codex ? "/usr/local/bin/codex" : "/usr/local/bin/claude"

            let script = ProcessManager.launchScript(
                relayBridge: "/Relay Runner/relay-bridge",
                target: target,
                agentBinary: binary,
                config: config,
                voiceDelivery: .appOwned,
                holdStartupGreeting: true,
                homeDirectory: home
            )

            XCTAssertTrue(script.contains(
                "'/Relay Runner/relay-bridge' --start-daemon --hold-startup-greeting"
            ))
            XCTAssertFalse(script.contains("--suppress-startup-greeting"))
        }
    }

    func testLaunchScriptExportsEquivalentConfirmedProjectScopeForCodexAndClaude() throws {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let project = RegisteredProjectV2(
            projectID: "project-scope",
            displayName: "Scoped Project",
            selectedPath: "/Users/example/dev/scoped",
            lastResolvedPath: "/Users/example/dev/scoped",
            fileResourceIdentifier: nil,
            gitCommonDirectoryFingerprint: "fingerprint-scope",
            worktreeKind: .primary,
            remote: .localOnly,
            availability: .available,
            bookmarkReference: .project("project-scope"),
            createdAt: timestamp,
            updatedAt: timestamp,
            lastResolvedAt: timestamp,
            legacyRecordID: nil
        )
        let token = ConfirmedProjectScopeToken(
            project: project,
            registrySchemaVersion: ProjectRegistryV2Document.currentSchemaVersion,
            issuedAt: timestamp
        )
        let encoded = try XCTUnwrap(token.encodedValue)

        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            var config = AppConfig()
            config.general.provider = provider
            config.general.model = GeneralConfig.defaultModel(for: provider)
            config.general.working_directory = project.lastResolvedPath
            let script = ProcessManager.launchScript(
                relayBridge: "/Relay Runner/relay-bridge",
                target: provider == .codex ? .codex : .claude,
                agentBinary: provider == .codex ? "/usr/local/bin/codex" : "/usr/local/bin/claude",
                config: config,
                homeDirectory: home,
                projectScopeToken: token
            )

            XCTAssertTrue(script.contains("export RELAY_PROJECT_SCOPE_TOKEN='\(encoded)'"), provider.rawValue)
            XCTAssertTrue(script.contains("export RELAY_PROJECT_ID='project-scope'"), provider.rawValue)
            XCTAssertTrue(script.contains("export RELAY_PROJECT_SCOPE_VERSION='1'"), provider.rawValue)
        }
    }

    func testEmbeddedLaunchScriptPassesEquivalentHiddenRelayInstructionsForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        var codexConfig = AppConfig()
        codexConfig.general.provider = .codex
        let codexScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: codexConfig,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            relayRS: Self.relayRS
        )

        var claudeConfig = AppConfig()
        claudeConfig.general.provider = .claude
        let claudeScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: claudeConfig,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            relayRS: Self.relayRS
        )

        XCTAssertTrue(codexScript.contains("-c 'developer_instructions="))
        XCTAssertTrue(claudeScript.contains("--append-system-prompt '"))
        for phrase in [
            "app-owned foreground Relay orchestrator/PM",
            "Dispatching a worker or sending a final response ends only the current provider turn",
            "never invoke relay-stop or end the session unless the user explicitly asks",
            "only when its prompt text exactly matches agent_prompt",
            "legacy metadata without agent_prompt",
            "normal typed turn and do not use claimed metadata",
            "Relay Runner may inject and claim a newer voice prompt while you are working",
            "incorporate that prompt as steering in this same PM session",
            "preserve earlier bounded work unless its authorization was revoked",
            "newer command exists only in state and has not been injected and claimed",
            "do not answer or act on it yet",
            "A newer continue_current command with authorization_effect preserve",
            "does not revoke the earlier item",
            "For any other newer unclaimed command, stop stale output",
            "Raw Relay command captures are private metadata",
            "mcp__relay-actions__*",
            "mcp__relay-vision__screenshot",
            "__TRACE__",
            "__ORCHESTRATOR_REPLY__",
            "Do not write reply JSON or reply envelopes to /tmp/voice_in.fifo directly",
            "the sole app-owned __ORCHESTRATOR_REPLY__ encoder",
            "the spoken final of a voice turn is one to three short sentences of natural language",
            "Never speak structured text verbatim (file paths, URLs, commit hashes, UUIDs, run or command ids",
            "keep it unshortened in your terminal message and pipe a short spoken version to the reply helper as your last reply of the turn",
            // RR-617: text to copy goes as a snippet, never spoken, for both providers.
            "Anything the user must copy (commands, code, paths, ids) goes through mcp__relay-app__send_snippet",
            "is never spoken; the spoken reply then only says what was sent",
            // RR-607: the final carries on from the messenger as one speaker.
            "the user hears both as one person, you",
            "to read what was already said for this turn",
            "Never say it again; add only what is new",
            "If it was wrong or promised something that will not happen, correct it in a few words",
            "never mention a messenger",
            "Words it reports as interrupted or replaced may not have been heard",
            // RR-637: start with the new fact, never re-answer, correct briefly.
            "Start with the new fact, never re-answer",
            "Correct in a few words",
            "as I said",
            "like I mentioned",
            "Relay drops the sentences of a final that the user already heard",
            "Provider responses, reasoning summaries, tool calls, progress, and final output should remain visible",
        ] {
            XCTAssertTrue(codexScript.contains(phrase), phrase)
            XCTAssertTrue(claudeScript.contains(phrase), phrase)
        }
        // Codex reads the instructions from a TOML string, which escapes quotes.
        for (script, quote) in [(codexScript, "\\\""), (claudeScript, "\"")] {
            XCTAssertTrue(script.contains("export RELAY_REPLY_HELPER='/Relay Runner/MacOS/relay-rs'"))
            XCTAssertTrue(script.contains("pipe only the final reply text to `\(quote)$RELAY_REPLY_HELPER\(quote) reply`"))
            XCTAssertTrue(script.contains("run `\(quote)$RELAY_REPLY_HELPER\(quote) reply --context`"))
            XCTAssertFalse(script.contains("python3 \(quote)$RELAY_REPLY_HELPER"))
            XCTAssertFalse(script.contains("relay_reply.py"))
            XCTAssertTrue(script.contains("export RELAY_APP_SESSION_ID="))
            XCTAssertTrue(script.contains("export RELAY_RECOVERY_GENERATION="))
            XCTAssertTrue(script.contains("export RELAY_ACTOR_ROLE=foreground_pm"))
            XCTAssertTrue(script.contains("export RELAY_FOREGROUND_GATE_HANDLE="))
        }
        XCTAssertFalse(codexScript.contains("handle the newest intent"))
        XCTAssertFalse(claudeScript.contains("handle the newest intent"))
        XCTAssertFalse(codexScript.contains("Use the relay-bridge skill now."))
        XCTAssertFalse(claudeScript.contains("\"/relay-bridge\""))
    }

    func testEmbeddedLaunchScriptRegistersSessionScopedCompletionHooksForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        var codexConfig = AppConfig()
        codexConfig.general.provider = .codex
        let codexScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: codexConfig,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            relayRS: Self.relayRS
        )

        var claudeConfig = AppConfig()
        claudeConfig.general.provider = .claude
        let claudeScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: claudeConfig,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            relayRS: Self.relayRS
        )

        XCTAssertTrue(codexScript.contains("--enable hooks"))
        XCTAssertTrue(codexScript.contains("--dangerously-bypass-hook-trust"))
        XCTAssertTrue(codexScript.contains("hooks.UserPromptSubmit="))
        XCTAssertTrue(codexScript.contains("hooks.Stop="))
        XCTAssertFalse(codexScript.contains("hooks.StopFailure="))
        XCTAssertTrue(codexScript.contains("hooks.PreCompact="))
        XCTAssertTrue(codexScript.contains("hooks.PostCompact="))
        XCTAssertTrue(codexScript.contains("Relay voice prompt binding"))
        XCTAssertTrue(codexScript.contains("Relay voice completion"))
        // RR-527: the checkout-claim check, on the shell and file-writing tools only.
        XCTAssertTrue(codexScript.contains("hooks.PreToolUse=[{ matcher = \"Bash|apply_patch\", hooks ="))
        XCTAssertEqual(Self.hookRegistrations(in: codexScript, target: .codex, hook: Self.hook), 5)
        XCTAssertFalse(codexScript.contains("--settings"))

        XCTAssertTrue(claudeScript.contains("--settings"))
        XCTAssertTrue(claudeScript.contains("\"UserPromptSubmit\""))
        XCTAssertTrue(claudeScript.contains("\"Stop\""))
        XCTAssertTrue(claudeScript.contains("\"StopFailure\""))
        XCTAssertTrue(claudeScript.contains("\"PreCompact\""))
        XCTAssertTrue(claudeScript.contains("\"PostCompact\""))
        XCTAssertTrue(claudeScript.contains("\"PreToolUse\":[{\"matcher\":\"Write|Edit|MultiEdit|NotebookEdit|Bash\",\"hooks\":"))
        XCTAssertEqual(Self.hookRegistrations(in: claudeScript, target: .claude, hook: Self.hook), 7)
        XCTAssertFalse(claudeScript.contains("--dangerously-bypass-hook-trust"))
        for script in [codexScript, claudeScript] {
            XCTAssertFalse(script.contains("relay_completion_hook.py"))
            XCTAssertFalse(script.contains("/usr/bin/python3 '/Relay Runner"))
        }
    }

    /// RR-487: the runtime helpers are the Rust binaries beside the app
    /// executable, with no Python fallback and no runtime switch.
    func testRuntimeBinariesResolveBesideTheAppExecutable() {
        let directory = URL(fileURLWithPath: "/Relay Runner.app/Contents/MacOS", isDirectory: true)
        XCTAssertEqual(
            ProcessManager.bundledBinary("relay-rs", executableDirectory: directory),
            "/Relay Runner.app/Contents/MacOS/relay-rs"
        )
        XCTAssertEqual(
            ProcessManager.bundledBinary("relay-speech", executableDirectory: directory),
            "/Relay Runner.app/Contents/MacOS/relay-speech"
        )
        XCTAssertEqual(
            ProcessManager.missingBinaryMessage("/Relay Runner.app/Contents/MacOS/relay-rs"),
            "Relay Runner is missing relay-rs. Reinstall Relay Runner."
        )
    }

    /// RR-487: no launch script runs Python or names a `.py` file, for either
    /// provider, in any delivery mode or session context.
    func testLaunchScriptsRunNoPythonForCodexAndClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        for target in [ProcessManager.AgentTarget.codex, .claude] {
            var config = AppConfig()
            config.general.provider = target == .codex ? .codex : .claude
            for delivery in [ProcessManager.SessionVoiceDelivery.appOwned, .agentSkill] {
                for context in [AssistantSessionContext?.none, .some(.general)] {
                    let script = ProcessManager.launchScript(
                        relayBridge: "/Relay Runner/scripts/relay-bridge",
                        target: target,
                        agentBinary: "/usr/local/bin/provider",
                        config: config,
                        voiceDelivery: delivery,
                        homeDirectory: home,
                        sessionContext: context,
                        providerBindingPath: "/private/bindings/transport.json",
                        relayRS: Self.relayRS
                    )
                    let label = "\(target) \(delivery) \(context == nil ? "project" : "general")"
                    XCTAssertFalse(script.lowercased().contains("python"), label)
                    XCTAssertFalse(script.contains(".py"), label)
                    XCTAssertFalse(script.contains(".venv"), label)
                    XCTAssertFalse(script.contains("--venv-only"), label)
                    if target == .claude {
                        XCTAssertTrue(script.contains("'/Relay Runner/MacOS/relay-rs' claude-subscription"), label)
                    } else {
                        XCTAssertTrue(script.contains("'/Relay Runner/MacOS/relay-rs' codex-model"), label)
                    }
                    if delivery == .appOwned {
                        XCTAssertTrue(script.contains("export RELAY_REPLY_HELPER='/Relay Runner/MacOS/relay-rs'"), label)
                    } else {
                        XCTAssertTrue(script.contains("'/Relay Runner/scripts/relay-bridge' --setup-only"), label)
                    }
                }
            }
        }
    }

    func testEmbeddedLaunchUsesProviderNative150KAutomaticCompaction() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()

        let codexScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/scripts/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            voiceDelivery: .appOwned,
            homeDirectory: home,
            sessionEventPath: "/private/session.events.jsonl"
        )
        XCTAssertEqual(ProcessManager.embeddedAutoCompactTokenThreshold, 150_000)
        XCTAssertTrue(codexScript.contains("export RELAY_AUTO_COMPACT_THRESHOLD_TOKENS=150000"))
        XCTAssertTrue(codexScript.contains("model_auto_compact_token_limit=150000"))
        XCTAssertTrue(codexScript.contains("model_auto_compact_token_limit_scope=\"total\""))
        XCTAssertTrue(codexScript.contains("RELAY_CONTEXT_COMPACTION_EVENTS='/private/session.events.jsonl.context-compaction.jsonl'"))
        XCTAssertFalse(codexScript.contains("hooks.StopFailure"))
        XCTAssertFalse(codexScript.contains("CLAUDE_CODE_AUTO_COMPACT_WINDOW"))
        XCTAssertFalse(codexScript.contains("/compact\\r"))

        let nativeContextWindows = [
            "fable": 1_000_000,
            "opus": 1_000_000,
            "sonnet": 1_000_000,
            "haiku": 200_000,
        ]
        XCTAssertEqual(
            Set(nativeContextWindows.keys),
            Set(GeneralConfig.claudeModelOptions.map(\.value))
        )

        for (alias, nativeContextWindow) in nativeContextWindows {
            config.general.provider = .claude
            config.general.model = alias
            config.general.orchestrator_effort = "low"
            let claudeScript = ProcessManager.launchScript(
                relayBridge: "/Relay Runner/scripts/relay-bridge",
                target: .claude,
                agentBinary: "/usr/local/bin/claude",
                config: config,
                voiceDelivery: .appOwned,
                homeDirectory: home,
                sessionEventPath: "/private/session.events.jsonl"
            )
            XCTAssertTrue(claudeScript.contains("export RELAY_AUTO_COMPACT_THRESHOLD_TOKENS=150000"), alias)
            XCTAssertTrue(claudeScript.contains("unset DISABLE_AUTO_COMPACT DISABLE_COMPACT"), alias)
            XCTAssertTrue(claudeScript.contains("export CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000"), alias)
            XCTAssertTrue(claudeScript.contains(
                "export CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=\(ProcessManager.claudeAutoCompactPercentage)"
            ), alias)
            XCTAssertTrue(claudeScript.contains(#""autoCompactEnabled":true"#), alias)
            XCTAssertTrue(claudeScript.contains("StopFailure"), alias)
            XCTAssertFalse(claudeScript.contains("model_auto_compact_token_limit"), alias)
            XCTAssertFalse(claudeScript.contains("/compact\\r"), alias)

            // Runtime-equivalent to Claude Code 2.1.220: cap the configured
            // window, subtract the output reserve, then floor the percentage.
            let cappedWindow = min(
                nativeContextWindow,
                ProcessManager.claudeAutoCompactWindow
            )
            let usableContext = cappedWindow
                - min(cappedWindow, ProcessManager.claudeAutoCompactOutputReserve)
            let percentageBoundary = Int(floor(
                Double(usableContext)
                    * (ProcessManager.claudeAutoCompactPercentage / 100)
            ))
            let effectiveBoundary = min(
                percentageBoundary,
                usableContext - 13_000
            )
            XCTAssertEqual(effectiveBoundary, 150_000, alias)
        }
    }

    func testExternalLaunchScriptDoesNotInjectAppOwnedHiddenInstructions() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .codex

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            voiceDelivery: .agentSkill,
            homeDirectory: home,
            relayRS: Self.relayRS
        )

        XCTAssertFalse(script.contains("developer_instructions="))
        XCTAssertFalse(script.contains("--append-system-prompt"))
        XCTAssertFalse(script.contains("relay-rs' hook"))
        XCTAssertFalse(script.contains("relay_completion_hook.py"))
        XCTAssertFalse(script.contains("relay_reply.py"))
        XCTAssertFalse(script.contains("RELAY_REPLY_HELPER"))
        XCTAssertFalse(script.contains("hooks.UserPromptSubmit"))
        XCTAssertFalse(script.contains("--settings"))
        XCTAssertFalse(script.contains("RELAY_AUTO_COMPACT_THRESHOLD_TOKENS"))
        XCTAssertFalse(script.contains("model_auto_compact_token_limit"))
        XCTAssertFalse(script.contains("CLAUDE_CODE_AUTO_COMPACT_WINDOW"))
        XCTAssertTrue(script.contains("Use the relay-bridge skill now."))
    }

    func testLaunchScriptUsesHomeDirectoryWhenWorkspaceFolderIsUnset() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.working_directory = ""

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            homeDirectory: home
        )

        XCTAssertTrue(script.contains("cd '/Users/example'"))
    }

    func testLaunchScriptPassesResolvedCodexFamilyModel() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .codex
        config.general.model = "sol"

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            homeDirectory: home,
            resolvedCodexModel: "gpt-6.1-sol",
            resolvedCodexEffort: "xhigh"
        )

        XCTAssertTrue(script.contains("--model 'gpt-6.1-sol'"))
        XCTAssertTrue(script.contains("model_reasoning_effort=\"xhigh\""))
    }

    func testLaunchScriptRejectsCodexFamilyForClaude() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .claude
        config.general.model = "sol"

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: config,
            homeDirectory: home
        )

        XCTAssertFalse(script.contains("--model 'sol'"))
        XCTAssertTrue(script.contains("--effort 'medium'"))
    }

    func testLaunchScriptAppliesCodexReasoningEffortConfig() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .codex
        config.general.model = "sol"
        config.general.orchestrator_effort = "ultra"

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .codex,
            agentBinary: "/usr/local/bin/codex",
            config: config,
            homeDirectory: home,
            resolvedCodexModel: "gpt-5.7-sol",
            resolvedCodexEffort: "ultra"
        )

        XCTAssertTrue(script.contains(
            "'/usr/local/bin/codex' --model 'gpt-5.7-sol' -c 'model_reasoning_effort=\"ultra\"' -c 'forced_login_method=\"chatgpt\"' --search --dangerously-bypass-approvals-and-sandbox 'Use the relay-bridge skill now.'"
        ))
    }

    func testLaunchScriptAppliesClaudeEffortConfig() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        var config = AppConfig()
        config.general.provider = .claude
        config.general.model = "fable"
        config.general.orchestrator_effort = "max"

        let script = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: config,
            homeDirectory: home
        )

        XCTAssertTrue(script.contains(
            "'/usr/local/bin/claude' --model 'fable' --effort 'max' --dangerously-skip-permissions \"/relay-bridge\""
        ))
        XCTAssertFalse(script.contains("--tools"))
        XCTAssertFalse(script.contains("model_reasoning_effort"))
    }

    func testLaunchScriptNormalizesUnsupportedModelEffortCombinations() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        var codexConfig = AppConfig()
        codexConfig.general.provider = .codex
        codexConfig.general.model = "luna"
        codexConfig.general.orchestrator_effort = "ultra"
        XCTAssertEqual(
            GeneralConfig.normalizedOrchestratorEffort("ultra", for: .codex, model: codexConfig.general.model),
            GeneralConfig.defaultOrchestratorEffort
        )

        var claudeConfig = AppConfig()
        claudeConfig.general.provider = .claude
        claudeConfig.general.model = "haiku"
        claudeConfig.general.orchestrator_effort = "xhigh"
        let claudeScript = ProcessManager.launchScript(
            relayBridge: "/Relay Runner/relay-bridge",
            target: .claude,
            agentBinary: "/usr/local/bin/claude",
            config: claudeConfig,
            homeDirectory: home
        )
        XCTAssertTrue(claudeScript.contains("--model 'haiku'"))
        XCTAssertTrue(claudeScript.contains("--effort 'low'"))
    }

    func testLaunchScriptRendersEverySupportedSessionModelEffortCombination() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        for (provider, target, binary) in [
            (GeneralConfig.AgentProvider.codex, ProcessManager.AgentTarget.codex, "/usr/local/bin/codex"),
            (GeneralConfig.AgentProvider.claude, ProcessManager.AgentTarget.claude, "/usr/local/bin/claude"),
        ] {
            for (model, efforts) in GeneralConfig.modelEffortMatrix(for: provider) {
                for effort in efforts {
                    var config = AppConfig()
                    config.general.provider = provider
                    config.general.model = model
                    config.general.orchestrator_effort = effort

                    let resolvedCodexModel: String? = provider == .codex
                        ? "gpt-6-\(model)"
                        : nil
                    let resolvedCodexEffort: String? = provider == .codex
                        ? (effort == GeneralConfig.defaultReasoningEffort ? "medium" : effort)
                        : nil
                    let script = ProcessManager.launchScript(
                        relayBridge: "/Relay Runner/relay-bridge",
                        target: target,
                        agentBinary: binary,
                        config: config,
                        homeDirectory: home,
                        resolvedCodexModel: resolvedCodexModel,
                        resolvedCodexEffort: resolvedCodexEffort
                    )

                    if provider == .codex {
                        XCTAssertTrue(script.contains("--model 'gpt-6-\(model)'"), "\(provider) \(model) \(effort)")
                    } else if model == GeneralConfig.defaultModel {
                        XCTAssertFalse(script.contains("--model"), "\(provider) \(model) \(effort)")
                    } else {
                        XCTAssertTrue(script.contains("--model '\(model)'"), "\(provider) \(model) \(effort)")
                    }

                    if provider == .codex {
                        let expectedEffort = effort == GeneralConfig.defaultReasoningEffort ? "medium" : effort
                        XCTAssertTrue(script.contains("model_reasoning_effort=\"\(expectedEffort)\""), "\(provider) \(model) \(effort)")
                        XCTAssertFalse(script.contains("--effort"), "\(provider) \(model) \(effort)")
                    } else if effort == GeneralConfig.defaultReasoningEffort {
                        XCTAssertFalse(script.contains("model_reasoning_effort"), "\(provider) \(model) \(effort)")
                        XCTAssertFalse(script.contains("--effort"), "\(provider) \(model) \(effort)")
                    } else {
                        XCTAssertTrue(script.contains("--effort '\(effort)'"), "\(provider) \(model) \(effort)")
                        XCTAssertFalse(script.contains("model_reasoning_effort"), "\(provider) \(model) \(effort)")
                    }
                }
            }
        }
    }

    func testPreparedSessionLaunchCarriesSharedEmbeddedAndExternalCommand() {
        let launch = ProcessManager.PreparedSessionLaunch(
            executable: "/bin/bash",
            arguments: ["/tmp/voice_bridge_launch.command"],
            launcherPath: "/tmp/voice_bridge_launch.command",
            workingDirectory: "/Users/example/dev",
            target: .codex,
            voiceDelivery: .appOwned
        )

        XCTAssertEqual(launch.executable, "/bin/bash")
        XCTAssertEqual(launch.arguments, [launch.launcherPath])
        XCTAssertEqual(launch.workingDirectory, "/Users/example/dev")
        XCTAssertEqual(launch.target, .codex)
        XCTAssertEqual(launch.voiceDelivery, .appOwned)
        XCTAssertNil(launch.sessionEventPath)
        XCTAssertNil(launch.providerSessionID)
    }

    func testEmbeddedLaunchScriptRecordsSingleSourceLifecycleStages() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)

        for provider in [GeneralConfig.AgentProvider.codex, .claude] {
            var config = AppConfig()
            config.general.provider = provider
            let target: ProcessManager.AgentTarget = provider == .codex ? .codex : .claude
            let binary = provider == .codex ? "/usr/local/bin/codex" : "/usr/local/bin/claude"
            let script = ProcessManager.launchScript(
                relayBridge: "/Relay Runner/scripts/relay-bridge",
                target: target,
                agentBinary: binary,
                config: config,
                voiceDelivery: .appOwned,
                homeDirectory: home,
                sessionEventPath: "/tmp/session-events.jsonl"
            )

            XCTAssertTrue(script.contains("RELAY_SESSION_EVENTS='/tmp/session-events.jsonl'"))
            XCTAssertTrue(script.contains("relay_record_session_event launcher_start started"))
            XCTAssertFalse(script.contains("relay_record_session_event bridge_socket_readiness ready"))
            XCTAssertTrue(script.contains("relay_record_session_event provider_spawn started"))
        }
    }

    func testLaunchRefreshKeepsSkillEditsWhileSettingsReinstallOverwrites() {
        XCTAssertEqual(ProcessManager.skillInstallArgument(force: false), "--refresh-skills")
        XCTAssertEqual(ProcessManager.skillInstallArgument(force: true), "--install-skills")
    }

    func testCodexBinaryResolutionPrefersCurrentChatGPTAppThenLegacyCodexApp() {
        let chatGPT = "/Applications/ChatGPT.app/Contents/Resources/codex"
        let legacy = "/Applications/Codex.app/Contents/Resources/codex"

        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(
                "codex",
                target: .codex,
                isExecutable: { $0 == chatGPT || $0 == legacy }
            ),
            chatGPT
        )
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(
                "codex",
                target: .codex,
                isExecutable: { $0 == legacy }
            ),
            legacy
        )
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(
                "codex",
                target: .codex,
                isExecutable: { _ in false }
            ),
            "codex"
        )
    }

    func testAbsoluteCommandIsUsedOnlyForTheProviderItTargets() {
        let codexPath = "/Applications/ChatGPT.app/Contents/Resources/codex"
        let claudePath = "/opt/homebrew/bin/claude"

        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(codexPath, target: .codex, isExecutable: { _ in false }),
            codexPath
        )
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(claudePath, target: .claude, isExecutable: { _ in false }),
            claudePath
        )
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(codexPath, target: .claude, isExecutable: { _ in false }),
            "claude"
        )
        XCTAssertEqual(
            ProcessManager.resolveAgentBinary(claudePath, target: .codex, isExecutable: { _ in false }),
            "codex"
        )
    }

    func testOnboardingUsesTheSameCurrentThenLegacyCodexBundleOrder() {
        XCTAssertEqual(
            Array(RelaySetupInstaller.codexCLIPaths.prefix(2)),
            [
                "/Applications/ChatGPT.app/Contents/Resources/codex",
                "/Applications/Codex.app/Contents/Resources/codex",
            ]
        )
        // RR-572: a standalone CLI counts too, Relay's own bin first.
        XCTAssertEqual(RelaySetupInstaller.codexCLIPaths, CodexCLI.candidatePaths())
    }

    func testProviderTurnStoreIsProviderNeutral() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-turns-\(UUID().uuidString).json")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        try """
        {
          "schema_version": 2,
          "records": [
            { "state": "completed_final", "provider": "codex", "provider_session_id": "current" },
            { "state": "active", "provider": "claude", "provider_session_id": "other" }
          ]
        }
        """.write(to: url, atomically: true, encoding: .utf8)

        XCTAssertTrue(ProcessManager.providerTurnActive(providerTurnsURL: url))
        XCTAssertFalse(ProcessManager.providerTurnActive(
            providerTurnsURL: url,
            providerSessionID: "current"
        ))
        XCTAssertTrue(ProcessManager.providerTurnActive(
            providerTurnsURL: url,
            providerSessionID: "other"
        ))
    }

    /// RR-449 reuses the parsed store while the file is unchanged; every
    /// rewrite, atomic or in place, is read again.
    func testProviderTurnStoreIsReadAgainWhenItChanges() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-turns-\(UUID().uuidString).json")
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        let store = { (state: String) in
            #"{"schema_version": 2, "records": [{"state": "\#(state)", "provider_session_id": "current"}]}"#
        }

        try store("active").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(ProcessManager.providerTurnActive(providerTurnsURL: url, providerSessionID: "current"))
        XCTAssertTrue(ProcessManager.providerTurnActive(providerTurnsURL: url, providerSessionID: "current"))

        try store("stale!").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(ProcessManager.providerTurnActive(providerTurnsURL: url, providerSessionID: "current"))

        // Same size, same inode: only the write time differs.
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data(store("active").utf8))
        try handle.close()
        XCTAssertTrue(ProcessManager.providerTurnActive(providerTurnsURL: url, providerSessionID: "current"))

        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(ProcessManager.providerTurnActive(providerTurnsURL: url, providerSessionID: "current"))
    }
}
