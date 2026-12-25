import Foundation
import TOMLKit

// MARK: - Config file I/O

final class ConfigManager {

    static let shared = ConfigManager()

    private static let defaultConfigDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("relay-runner")
    }()

    private let configDir: URL
    private let operatingSystem: OperatingSystemVersion
    private let phononDefaultActive: Bool

    init(
        configDir: URL = ConfigManager.defaultConfigDir,
        operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        phononDefaultActive: Bool = STTModelPolicy.phononDefaultActive
    ) {
        self.configDir = configDir
        self.operatingSystem = operatingSystem
        self.phononDefaultActive = phononDefaultActive
    }

    var configPath: URL { configDir.appendingPathComponent("config.toml") }

    // MARK: - Load

    func load() -> AppConfig {
        guard FileManager.default.fileExists(atPath: configPath.path) else {
            // First-launch bootstrap: persist Swift's defaults to disk so the
            // voice services (the relay-rs bridge, relay-speech) read the same
            // values. Without this, they fall back to their own defaults — which
            // diverged from Swift's intent (e.g. auto_play=True in the services vs
            // False in Swift) and caused TTS to fire on the very first session
            // before the user had a chance to configure anything.
            var defaults = AppConfig()
            defaults.stt = .freshInstall(
                operatingSystem: operatingSystem,
                phononDefaultActive: phononDefaultActive
            )
            try? save(defaults)
            return defaults
        }
        guard let raw = try? String(contentsOf: configPath, encoding: .utf8) else {
            return AppConfig()
        }

        guard let table = try? TOMLTable(string: raw) else {
            return AppConfig()
        }

        var config = AppConfig()

        // STT
        if let stt = table["stt"]?.tomlValue.table {
            if let v = tomlString(stt, "model") { config.stt.model = v }
            if let v = tomlString(stt, "input_device") { config.stt.input_device = v }
            if let v = tomlString(stt, "input_mode") { config.stt.input_mode = v }
            if let v = tomlString(stt, "push_to_talk_key") { config.stt.push_to_talk_key = v }
            if let v = tomlString(stt, "activation_key") { config.stt.activation_key = v }
            if let v = tomlString(stt, "activation_mode") { config.stt.activation_mode = v }
            if let v = tomlString(stt, "vad_sensitivity") { config.stt.vad_sensitivity = v }
            if let v = tomlString(stt, "phonon_migration") { config.stt.phonon_migration = v }
            if let v = tomlString(stt, "phonon_migration_previous_model") {
                config.stt.phonon_migration_previous_model = v
            }
            if let v = tomlBool(stt, "true_whisper") { config.stt.true_whisper = v }
            if let mode = tomlString(stt, "true_whisper_mode").flatMap(SttConfig.TrueWhisperMode.init) {
                config.stt.true_whisper_mode = mode
            } else {
                // Saved for the removed mode of four enrolled words: back to the
                // microphone, as sentences need a download nobody asked for.
                config.stt.true_whisper = false
            }
        }

        // TTS
        if let tts = table["tts"]?.tomlValue.table {
            if let v = tomlString(tts, "engine") { config.tts.engine = v }
            if let v = tomlDouble(tts, "rate") { config.tts.rate = v }
            if let v = tomlBool(tts, "auto_play") { config.tts.auto_play = v }
            if let v = tomlString(tts, "chime") { config.tts.chime = v }
            if let v = tomlBool(tts, "show_notification") { config.tts.show_notification = v }
            if let v = tomlBool(tts, "startup_greeting") { config.tts.startup_greeting = v }
        }

        var generalProviderWasExplicit = false
        var generalOrchestratorEffortWasExplicit = false

        // General
        if let general = table["general"]?.tomlValue.table {
            if let v = tomlString(general, "provider") {
                generalProviderWasExplicit = true
                config.general.provider = GeneralConfig.AgentProvider(rawValue: v.lowercased()) ?? .codex
            }
            if let v = tomlString(general, "command") { config.general.command = v }
            if let v = tomlString(general, "terminal") { config.general.terminal = v }
            if let v = tomlBool(general, "auto_start") { config.general.auto_start = v }
            if let v = tomlString(general, "working_directory") { config.general.working_directory = v }
            if let v = tomlBool(general, "bypass_permissions") { config.general.bypass_permissions = v }
            if let v = tomlString(general, "model") { config.general.model = v }
            if let v = tomlString(general, "orchestrator_effort") {
                generalOrchestratorEffortWasExplicit = true
                config.general.orchestrator_effort = v
            }
            if let v = tomlString(general, "codex_reasoning_effort") { config.general.codex_reasoning_effort = v }
            if let v = tomlBool(general, "messenger_enabled") { config.general.messenger_enabled = v }
            if let v = tomlString(general, "messenger_model") { config.general.messenger_model = v }
            if let v = tomlString(general, "messenger_effort") { config.general.messenger_effort = v }
            if let v = tomlString(general, "subagent_sizing_policy") {
                config.general.subagent_sizing_policy = GeneralConfig.normalizedSubagentSizingPolicy(v)
            }
            if let v = tomlString(general, "subagent_model") { config.general.subagent_model = v }
            if let v = tomlString(general, "subagent_effort") { config.general.subagent_effort = v }
            if let v = tomlBool(general, "wheel_haptics") { config.general.wheel_haptics = v }
        }

        // Awareness
        if let awareness = table["awareness"]?.tomlValue.table {
            if let v = tomlBool(awareness, "screen_glow") { config.awareness.screen_glow = v }
            if let v = tomlBool(awareness, "live_transcription") { config.awareness.live_transcription = v }
            if let v = tomlBool(awareness, "live_captions") { config.awareness.live_captions = v }
            if let v = tomlDouble(awareness, "glow_intensity") { config.awareness.glow_intensity = v }
            if let v = tomlBool(awareness, "follow_speaking_agent") { config.awareness.follow_speaking_agent = v }
            if let v = tomlBool(awareness, "terminal_instead_of_chat") { config.awareness.terminal_instead_of_chat = v }
        }

        config.agents = Self.agents(from: table)

        migrate(
            &config,
            generalProviderWasExplicit: generalProviderWasExplicit,
            generalOrchestratorEffortWasExplicit: generalOrchestratorEffortWasExplicit
        )
        return config
    }

    /// Only the `[agents.<slug>]` tables, read fresh: voice and
    /// `relay-work-style` change them while the app runs. Nil when the file
    /// cannot be read.
    func loadAgents() -> AgentsConfig? {
        guard let raw = try? String(contentsOf: configPath, encoding: .utf8),
              let table = try? TOMLTable(string: raw)
        else { return nil }
        return Self.agents(from: table)
    }

    private static func agents(from table: TOMLTable) -> AgentsConfig {
        var agents = AgentsConfig()
        guard let section = table["agents"]?.tomlValue.table else { return agents }
        for agent in SessionAgent.allCases {
            guard let settings = section[agent.slug]?.tomlValue.table else { continue }
            if let raw = tomlString(settings, "work_style") {
                agents[agent].work_style = ProjectWorkStyle(rawValue: raw.lowercased())
            }
        }
        return agents
    }

    // MARK: - Save

    func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let toml = serialize(config)
        try toml.write(to: configPath, atomically: true, encoding: .utf8)
    }

    // Hand-rolled TOML writer — guaranteed compatible with the bridge's TOML reader
    private func serialize(_ c: AppConfig) -> String {
        var lines: [String] = []

        lines.append("[stt]")
        lines.append("model = \"\(c.stt.model)\"")
        lines.append("input_device = \"\(c.stt.input_device)\"")
        lines.append("input_mode = \"\(c.stt.input_mode)\"")
        lines.append("push_to_talk_key = \"\(c.stt.push_to_talk_key)\"")
        lines.append("activation_key = \"\(c.stt.activation_key)\"")
        lines.append("activation_mode = \"\(c.stt.activation_mode)\"")
        lines.append("vad_sensitivity = \"\(c.stt.vad_sensitivity)\"")
        lines.append("phonon_migration = \"\(c.stt.phonon_migration)\"")
        lines.append("phonon_migration_previous_model = \"\(c.stt.phonon_migration_previous_model)\"")
        lines.append("true_whisper = \(c.stt.true_whisper)")
        lines.append("true_whisper_mode = \"\(c.stt.true_whisper_mode.rawValue)\"")
        lines.append("")

        lines.append("[tts]")
        lines.append("engine = \"\(c.tts.engine)\"")
        lines.append("rate = \(String(format: "%.1f", c.tts.rate))")
        lines.append("auto_play = \(c.tts.auto_play)")
        lines.append("chime = \"\(c.tts.chime)\"")
        lines.append("show_notification = \(c.tts.show_notification)")
        lines.append("startup_greeting = \(c.tts.startup_greeting)")
        lines.append("")

        lines.append("[general]")
        let legacyCodexEffort = GeneralConfig.normalizedCodexReasoningEffort(
            c.general.orchestrator_effort,
            model: c.general.model
        )
        lines.append("provider = \"\(c.general.provider.rawValue)\"")
        lines.append("command = \"\(c.general.command)\"")
        lines.append("terminal = \"\(c.general.terminal)\"")
        lines.append("auto_start = \(c.general.auto_start)")
        lines.append("working_directory = \"\(c.general.working_directory)\"")
        lines.append("bypass_permissions = \(c.general.bypass_permissions)")
        lines.append("model = \"\(c.general.model)\"")
        lines.append("orchestrator_effort = \"\(c.general.orchestrator_effort)\"")
        lines.append("codex_reasoning_effort = \"\(legacyCodexEffort)\"")
        lines.append("messenger_enabled = \(c.general.messenger_enabled)")
        lines.append("messenger_model = \"\(c.general.messenger_model)\"")
        lines.append("messenger_effort = \"\(c.general.messenger_effort)\"")
        lines.append("subagent_sizing_policy = \"\(c.general.subagent_sizing_policy.rawValue)\"")
        lines.append("wheel_haptics = \(c.general.wheel_haptics)")
        lines.append("")

        lines.append("[awareness]")
        lines.append("screen_glow = \(c.awareness.screen_glow)")
        lines.append("live_transcription = \(c.awareness.live_transcription)")
        lines.append("live_captions = \(c.awareness.live_captions)")
        lines.append("glow_intensity = \(String(format: "%.2f", c.awareness.glow_intensity))")
        lines.append("follow_speaking_agent = \(c.awareness.follow_speaking_agent)")
        lines.append("terminal_instead_of_chat = \(c.awareness.terminal_instead_of_chat)")
        lines.append("")

        // An agent without a chosen work style gets no table, so a project's
        // .relay-runner.toml still applies to it.
        for agent in SessionAgent.allCases {
            guard let style = c.agents[agent].work_style else { continue }
            lines.append("[agents.\(agent.slug)]")
            lines.append("work_style = \"\(style.rawValue)\"")
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Migration (matches lib.rs:150-180 and config.py:135-157)

    private func migrate(
        _ config: inout AppConfig,
        generalProviderWasExplicit: Bool,
        generalOrchestratorEffortWasExplicit: Bool
    ) {
        // Whisper models -> Parakeet. Unknown IDs stay verbatim so the
        // resolver reports them instead of silently substituting a model.
        if let replacement = STTModelPolicy.legacyWhisperAliases[config.stt.model] {
            config.stt.model = replacement.rawValue
        }

        // say/piper -> kokoro
        if config.tts.engine == "say" || config.tts.engine == "piper" {
            config.tts.engine = "kokoro"
        }

        // WPM rate (int > 10) -> speed multiplier (0.5-2.0)
        if config.tts.rate > 10.0 {
            config.tts.rate = min(2.0, max(0.5, 2.0 - (config.tts.rate - 100.0) * 1.5 / 200.0))
        }

        config.general.normalize(
            providerWasExplicit: generalProviderWasExplicit,
            orchestratorEffortWasExplicit: generalOrchestratorEffortWasExplicit
        )
    }
}

// MARK: - TOMLKit value helpers

/// Extract a typed value from a TOMLTable entry.
/// TOMLTable subscript returns TOMLValueConvertible? — the concrete type is TOMLValue
/// which has .string, .int, .double, .bool computed properties.
private func tomlString(_ table: TOMLTable, _ key: String) -> String? {
    table[key]?.tomlValue.string
}

private func tomlBool(_ table: TOMLTable, _ key: String) -> Bool? {
    table[key]?.tomlValue.bool
}

private func tomlDouble(_ table: TOMLTable, _ key: String) -> Double? {
    if let d = table[key]?.tomlValue.double { return d }
    if let i = table[key]?.tomlValue.int { return Double(i) }
    return nil
}
