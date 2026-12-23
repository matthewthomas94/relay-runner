import Foundation

// MARK: - Top-level config matching config.toml schema

struct AppConfig: Codable, Equatable {
    var stt = SttConfig()
    var tts = TtsConfig()
    var general = GeneralConfig()
    var awareness = AwarenessConfig()
    var agents = AgentsConfig()
}

/// RR-522: each named agent's own settings, `[agents.<slug>]` in
/// config.toml. The bridge's router reads them on every request, and
/// `relay-work-style set` (voice or `/work-style`) writes the addressed
/// agent's line in place, so `AppState` reloads them from disk.
struct AgentsConfig: Codable, Equatable {
    var puck = AgentConfig()
    var isabella = AgentConfig()
    var george = AgentConfig()
    var sky = AgentConfig()

    subscript(agent: SessionAgent) -> AgentConfig {
        get {
            switch agent {
            case .puck: return puck
            case .isabella: return isabella
            case .george: return george
            case .sky: return sky
            }
        }
        set {
            switch agent {
            case .puck: puck = newValue
            case .isabella: isabella = newValue
            case .george: george = newValue
            case .sky: sky = newValue
            }
        }
    }
}

struct AgentConfig: Codable, Equatable {
    /// How this agent routes change requests. Nil until one is chosen: the
    /// card shows Auto and a project's `.relay-runner.toml` still applies. A
    /// saved Auto wins over the project, as the session-wide Auto did.
    var work_style: ProjectWorkStyle?

    var workStyle: ProjectWorkStyle { work_style ?? .auto }
}

struct SttConfig: Codable, Equatable {
    var model: String = "parakeet-tdt-v2"
    var input_device: String = "default"
    var input_mode: String = "caps_lock_toggle"
    var push_to_talk_key: String = ""
    var activation_key: String = "Caps Lock"
    /// How the mic is opened: `ActivationMode.hold` or `.capsLock`. Every
    /// install starts on Caps Lock to talk and Control and Option to dictate
    /// (user, 2026-12-21).
    var activation_mode: String = ActivationMode.capsLock
    var vad_sensitivity: String = "medium"
    /// One-time Phonon migration decision; see `PhononMigration`.
    var phonon_migration: String = PhononMigration.pending
    /// Model active before the automatic migration, kept for rollback.
    var phonon_migration_previous_model: String = ""
    /// Experimental True Whisper lip reading. Commands take effect only once at
    /// least two words are enrolled; templates live in `TemplateStore`, not here.
    var true_whisper: Bool = false
    /// What True Whisper reads.
    var true_whisper_mode: TrueWhisperMode = .commands

    enum TrueWhisperMode: String, Codable {
        /// The four enrolled words.
        case commands
        /// Whole sentences, through the lip-reading service and its model.
        case sentences
        /// Sentences from the lips and the microphone at once (RR-663).
        case both
    }

    enum ActivationMode {
        /// Hold Control and Option to record; release to send.
        static let hold = "hold"
        /// Press Caps Lock to open the mic and again to send.
        static let capsLock = "caps_lock"
    }

    var holdsToTalk: Bool { activation_mode == ActivationMode.hold }

    enum PhononMigration {
        /// No decision recorded; an implicit v2 user may still be migrated.
        static let pending = ""
        /// Phonon was applied automatically (or is the fresh default).
        static let completed = "completed"
        /// The user left Phonon after an automatic migration.
        static let rolledBack = "rolled_back"
        /// The user chose a model before any migration; never override it.
        static let explicit = "explicit"
    }

    /// Settings for a config.toml that does not exist yet.
    static func freshInstall(
        operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        phononDefaultActive: Bool = STTModelPolicy.phononDefaultActive
    ) -> SttConfig {
        var stt = SttConfig()
        let model = STTModelPolicy.defaultModel(
            operatingSystem: operatingSystem,
            phononDefaultActive: phononDefaultActive
        )
        stt.model = model.rawValue
        if model == .phonon2 { stt.phonon_migration = PhononMigration.completed }
        return stt
    }

    /// Records a user edit saved over `current` so relaunch or a later OS
    /// upgrade cannot re-override the chosen model. Migration fields are
    /// app-owned: a Settings draft opened before an automatic migration still
    /// carries the previous model, which is not a rollback.
    func recordingUserModelChange(from current: SttConfig) -> SttConfig {
        var next = self
        next.phonon_migration = current.phonon_migration
        next.phonon_migration_previous_model = current.phonon_migration_previous_model
        if phonon_migration != current.phonon_migration,
           model == current.phonon_migration_previous_model {
            next.model = current.model
        }
        guard next.model != current.model else { return next }
        switch current.phonon_migration {
        case PhononMigration.completed where current.model == STTModel.phonon2.rawValue:
            next.phonon_migration = PhononMigration.rolledBack
        case PhononMigration.pending:
            next.phonon_migration = PhononMigration.explicit
        default:
            break
        }
        return next
    }

    /// The validated automatic switch to Phonon, remembering the prior model.
    func applyingPhononMigration() -> SttConfig {
        var next = self
        next.phonon_migration_previous_model = model
        next.model = STTModel.phonon2.rawValue
        next.phonon_migration = PhononMigration.completed
        return next
    }
}

/// Each agent speaks in its own voice (`SessionAgent.voiceID`, RR-520), so
/// there is no voice setting; a saved `voice` is ignored and dropped on save.
struct TtsConfig: Codable, Equatable {
    var engine: String = "kokoro"
    var rate: Double = 1.3
    var auto_play: Bool = false
    var chime: String = "Tink"
    var show_notification: Bool = true
    /// An agent says hello in its voice when its session starts.
    var startup_greeting: Bool = true
}

struct GeneralConfig: Codable, Equatable {
    enum AgentProvider: String, CaseIterable, Codable, Identifiable {
        case codex
        case claude

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .codex: return "Codex"
            case .claude: return "Claude"
            }
        }

        var defaultCommand: String { rawValue }
    }

    struct ModelOption: Identifiable, Equatable {
        let label: String
        let value: String

        var id: String { value }
    }

    struct ReasoningEffortOption: Identifiable, Equatable {
        let label: String
        let value: String

        var id: String { value }
    }

    enum SubagentSizingPolicy: String, CaseIterable, Codable, Identifiable {
        case orchestratorDecides = "orchestrator_decides"
        case userDefault = "user_default"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .orchestratorDecides: return "Orchestrator decides"
            case .userDefault: return "Use my defaults"
            }
        }
    }

    static let defaultCodexModelFamily = "sol"
    static let defaultClaudeModel = "opus"
    static let defaultModel = defaultCodexModelFamily
    static let defaultReasoningEffort = "default"
    static let defaultOrchestratorEffort = "medium"
    static let defaultCodexReasoningEffort = defaultReasoningEffort
    static let defaultMessengerModel = "luna"
    static let defaultMessengerEffort = "low"
    static let defaultSubagentModel = "balanced"
    static let defaultSubagentEffort = "medium"

    static let codexModelOptions: [ModelOption] = [
        ModelOption(label: "Astra", value: "astra"),
        ModelOption(label: "Sol", value: "sol"),
        ModelOption(label: "Terra", value: "terra"),
        ModelOption(label: "Luna", value: "luna"),
    ]

    static let codexPlanAccessNote = "Codex family availability and Ultra effort depend on your Codex plan."
    static let claudeFableAccessNote = "Fable requires an eligible Claude plan or usage credits and is unavailable with zero data retention."
    /// Model kinds only: each is a Claude Code alias for that kind's newest
    /// model, so a new release needs no app update.
    static let claudeModelOptions: [ModelOption] = [
        ModelOption(label: "Fable", value: "fable"),
        ModelOption(label: "Opus", value: "opus"),
        ModelOption(label: "Sonnet", value: "sonnet"),
        ModelOption(label: "Haiku", value: "haiku"),
    ]

    static let baseReasoningEffortOptions: [ReasoningEffortOption] = [
        ReasoningEffortOption(label: "Low", value: "low"),
        ReasoningEffortOption(label: "Medium", value: "medium"),
        ReasoningEffortOption(label: "High", value: "high"),
        ReasoningEffortOption(label: "Extra High", value: "xhigh"),
    ]

    static let maxReasoningEffortOption = ReasoningEffortOption(label: "Max", value: "max")
    static let ultraReasoningEffortOption = ReasoningEffortOption(label: "Ultra", value: "ultra")

    static let codexReasoningEffortOptions: [ReasoningEffortOption] = baseReasoningEffortOptions

    static let claudeReasoningEffortOptions: [ReasoningEffortOption] = baseReasoningEffortOptions + [
        ReasoningEffortOption(label: "Max", value: "max"),
    ]

    static let subagentModelOptions: [ModelOption] = [
        ModelOption(label: "Fast", value: "fast"),
        ModelOption(label: "Balanced", value: "balanced"),
        ModelOption(label: "Strong", value: "strong"),
    ]

    static let subagentEffortOptions: [ReasoningEffortOption] = [
        ReasoningEffortOption(label: "Low", value: "low"),
        ReasoningEffortOption(label: "Medium", value: "medium"),
        ReasoningEffortOption(label: "High", value: "high"),
        ReasoningEffortOption(label: "Extra High", value: "xhigh"),
    ]

    var provider: AgentProvider = .codex
    var command: String = "codex"
    var terminal: String = "warp"
    var auto_start: Bool = false
    var working_directory: String = ""
    var bypass_permissions: Bool = true
    var model: String = defaultModel
    var orchestrator_effort: String = defaultOrchestratorEffort
    /// Legacy Codex-only key. Kept for migration and older config readers.
    var codex_reasoning_effort: String = defaultCodexReasoningEffort
    var messenger_enabled: Bool = true
    var messenger_model: String = defaultMessengerModel
    var messenger_effort: String = defaultMessengerEffort
    var subagent_sizing_policy: SubagentSizingPolicy = .orchestratorDecides
    var subagent_model: String = defaultSubagentModel
    var subagent_effort: String = defaultSubagentEffort
    var wheel_haptics: Bool = true

    static func modelOptions(for provider: AgentProvider) -> [ModelOption] {
        switch provider {
        case .codex: return codexModelOptions
        case .claude: return claudeModelOptions
        }
    }

    static func isModel(_ model: String, validFor provider: AgentProvider) -> Bool {
        let normalized = model.trimmingCharacters(in: .whitespaces).lowercased()
        return modelOptions(for: provider).contains { $0.value == normalized }
    }

    static func requiresLimitedPreviewAccess(_ model: String, for provider: AgentProvider) -> Bool {
        accessNote(for: model, effort: defaultReasoningEffort, provider: provider) != nil
    }

    static func accessNote(for model: String, effort: String, provider: AgentProvider) -> String? {
        let normalizedModel = model.trimmingCharacters(in: .whitespaces).lowercased()
        let normalizedEffort = effort.trimmingCharacters(in: .whitespaces).lowercased()
        switch provider {
        case .codex:
            if codexModelOptions.contains(where: { $0.value == normalizedModel }) || normalizedEffort == "ultra" {
                return codexPlanAccessNote
            }
        case .claude:
            if ["fable", "claude-fable-5-1", "claude-fable-5-2"].contains(normalizedModel) {
                return claudeFableAccessNote
            }
        }
        return nil
    }

    static func reasoningEffortOptions(for provider: AgentProvider, model: String) -> [ReasoningEffortOption] {
        let normalizedModel = model.trimmingCharacters(in: .whitespaces).lowercased()
        switch provider {
        case .codex:
            switch normalizedModel {
            case "astra", "sol":
                return baseReasoningEffortOptions + [maxReasoningEffortOption, ultraReasoningEffortOption]
            case "terra", "luna":
                return baseReasoningEffortOptions + [maxReasoningEffortOption]
            default:
                return []
            }
        case .claude:
            switch normalizedModel {
            case "claude-fable-5-2", "claude-fable-5-1", "fable", "opus", "sonnet":
                return baseReasoningEffortOptions + [maxReasoningEffortOption]
            case "haiku":
                return [ReasoningEffortOption(label: "Low", value: "low")]
            default:
                return []
            }
        }
    }

    static func isEffort(_ effort: String, validFor provider: AgentProvider, model: String) -> Bool {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return reasoningEffortOptions(for: provider, model: model).contains { $0.value == normalized }
    }

    static func normalizedCodexReasoningEffort(_ effort: String, model: String = defaultModel) -> String {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return isEffort(normalized, validFor: .codex, model: model)
            ? normalized
            : defaultCodexReasoningEffort
    }

    static func normalizedOrchestratorEffort(
        _ effort: String,
        for provider: AgentProvider,
        model: String = defaultModel
    ) -> String {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isEffort(normalized, validFor: provider, model: model) {
            return normalized
        }
        let options = reasoningEffortOptions(for: provider, model: model).map(\.value)
        if options.contains(defaultOrchestratorEffort) {
            return defaultOrchestratorEffort
        }
        if options.contains("high") {
            return "high"
        }
        return options.first ?? defaultOrchestratorEffort
    }

    static func modelEffortMatrix(for provider: AgentProvider) -> [(model: String, efforts: [String])] {
        modelOptions(for: provider).map { option in
            (option.value, reasoningEffortOptions(for: provider, model: option.value).map(\.value))
        }
    }

    static func normalizeModel(_ model: String, for provider: AgentProvider) -> String {
        let normalized = model.trimmingCharacters(in: .whitespaces).lowercased()
        switch provider {
        case .codex:
            return normalizeCodexFamily(normalized)
        case .claude:
            if normalized == "best" || normalized == Self.defaultReasoningEffort || normalized.isEmpty {
                return Self.defaultClaudeModel
            }
            let kind = claudeModelKind(normalized)
            return Self.isModel(kind, validFor: provider) ? kind : Self.defaultClaudeModel
        }
    }

    /// A pinned Claude model saved by an earlier version, such as
    /// `claude-fable-5-2`, becomes its kind's alias (`fable`), which always
    /// runs that kind's newest model. Anything else is returned unchanged.
    static func claudeModelKind(_ model: String) -> String {
        let parts = model.split(separator: "-").map(String.init)
        guard parts.count >= 2, parts[0] == "claude",
              claudeModelOptions.contains(where: { $0.value == parts[1] }) else { return model }
        return parts[1]
    }

    static func defaultModel(for provider: AgentProvider) -> String {
        switch provider {
        case .codex: return defaultCodexModelFamily
        case .claude: return defaultClaudeModel
        }
    }

    static func normalizeCodexFamily(_ model: String) -> String {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if codexModelOptions.contains(where: { $0.value == normalized }) {
            return normalized
        }
        if normalized.isEmpty || normalized == "default" {
            return defaultCodexModelFamily
        }
        let parts = normalized.split(separator: "-").map(String.init)
        if parts.count >= 3,
           parts.first == "gpt",
           let family = parts.last,
           codexModelOptions.contains(where: { $0.value == family }) {
            return family
        }
        if normalized.hasPrefix("gpt-") {
            return defaultCodexModelFamily
        }
        return defaultCodexModelFamily
    }

    static func normalizedSubagentModel(_ model: String) -> String {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return subagentModelOptions.contains { $0.value == normalized }
            ? normalized
            : defaultSubagentModel
    }

    static func normalizedSubagentEffort(_ effort: String) -> String {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return subagentEffortOptions.contains { $0.value == normalized }
            ? normalized
            : defaultSubagentEffort
    }

    static func normalizedSubagentSizingPolicy(_ policy: String) -> SubagentSizingPolicy {
        SubagentSizingPolicy(rawValue: policy.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            ?? .orchestratorDecides
    }

    static func normalizedMessengerModel(_ model: String, for provider: AgentProvider) -> String {
        let normalized = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch provider {
        case .codex:
            if codexModelOptions.contains(where: { $0.value == normalized }) {
                return normalized
            }
            let parts = normalized.split(separator: "-").map(String.init)
            if parts.count >= 3,
               parts.first == "gpt",
               let family = parts.last,
               codexModelOptions.contains(where: { $0.value == family }) {
                return family
            }
            return defaultMessengerModel
        case .claude:
            let kind = claudeModelKind(normalized)
            return (kind == "best" || isModel(kind, validFor: .claude))
                ? kind
                : "haiku"
        }
    }

    static func defaultMessengerEffort(for provider: AgentProvider) -> String {
        provider == .codex ? defaultMessengerEffort : defaultReasoningEffort
    }

    static func normalizedMessengerEffort(
        _ effort: String,
        for provider: AgentProvider,
        model: String
    ) -> String {
        let normalized = effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedModel = normalizedMessengerModel(model, for: provider)
        let validEfforts: Set<String>
        switch provider {
        case .codex:
            validEfforts = ["default", "low", "medium", "high", "xhigh", "max", "ultra"]
        case .claude:
            switch normalizedModel {
            case "best", "claude-fable-5-2", "claude-fable-5-1", "fable", "opus", "sonnet":
                validEfforts = ["default", "low", "medium", "high", "xhigh", "max"]
            default: validEfforts = ["default"]
            }
        }
        return validEfforts.contains(normalized)
            ? normalized
            : defaultMessengerEffort(for: provider)
    }

    static func inferProvider(from command: String) -> AgentProvider {
        let name = URL(fileURLWithPath: command).lastPathComponent.lowercased()
        return name.contains("claude") ? .claude : .codex
    }

    var effectiveOrchestratorEffort: String {
        if orchestrator_effort == Self.defaultReasoningEffort {
            let legacy = Self.normalizedCodexReasoningEffort(codex_reasoning_effort, model: model)
            if legacy != Self.defaultCodexReasoningEffort {
                return legacy
            }
        }
        return orchestrator_effort
    }

    mutating func selectProvider(_ newProvider: AgentProvider) {
        provider = newProvider
        if !hasCustomAbsoluteCommand {
            command = newProvider.defaultCommand
        }
        normalizeSelectedModel()
        normalizeOrchestratorEffort(legacyCodexWasExplicit: true)
        normalizeMessengerDefaults()
        normalizeSubagentDefaults()
    }

    mutating func normalize(providerWasExplicit: Bool, orchestratorEffortWasExplicit: Bool = false) {
        if !providerWasExplicit {
            provider = Self.inferProvider(from: command)
        }
        if !hasCustomAbsoluteCommand {
            command = provider.defaultCommand
        }
        normalizeSelectedModel()
        if !orchestratorEffortWasExplicit {
            orchestrator_effort = codex_reasoning_effort
        }
        normalizeOrchestratorEffort(legacyCodexWasExplicit: !orchestratorEffortWasExplicit)
        normalizeMessengerDefaults()
        normalizeSubagentDefaults()
    }

    /// A custom absolute command is kept only while it still targets the
    /// selected provider, so switching providers never launches the other CLI.
    private var hasCustomAbsoluteCommand: Bool {
        command.trimmingCharacters(in: .whitespaces).hasPrefix("/")
            && Self.inferProvider(from: command) == provider
    }

    private mutating func normalizeSelectedModel() {
        model = Self.normalizeModel(model, for: provider)
    }

    private mutating func normalizeOrchestratorEffort(legacyCodexWasExplicit: Bool) {
        if legacyCodexWasExplicit && orchestrator_effort == Self.defaultReasoningEffort {
            orchestrator_effort = codex_reasoning_effort
        }
        orchestrator_effort = Self.normalizedOrchestratorEffort(
            orchestrator_effort,
            for: provider,
            model: model
        )
        codex_reasoning_effort = Self.normalizedCodexReasoningEffort(
            orchestrator_effort,
            model: model
        )
    }

    private mutating func normalizeSubagentDefaults() {
        subagent_model = Self.normalizedSubagentModel(subagent_model)
        subagent_effort = Self.normalizedSubagentEffort(subagent_effort)
    }

    private mutating func normalizeMessengerDefaults() {
        var originalModel = messenger_model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let originalEffort = messenger_effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if provider == .codex && originalModel == "sol" && originalEffort == "default" {
            originalModel = Self.defaultMessengerModel
            messenger_effort = Self.defaultMessengerEffort
        } else if provider == .claude && originalModel == "best" && originalEffort == "default" {
            originalModel = "haiku"
            messenger_effort = Self.defaultReasoningEffort
        }
        messenger_model = Self.normalizedMessengerModel(originalModel, for: provider)
        if originalModel != messenger_model {
            messenger_effort = Self.defaultMessengerEffort(for: provider)
            return
        }
        messenger_effort = Self.normalizedMessengerEffort(
            messenger_effort,
            for: provider,
            model: messenger_model
        )
    }

    /// Resolve legacy terminal short names to full app paths.
    static func resolveTerminalPath(_ terminal: String) -> String {
        if terminal.hasPrefix("/") { return terminal }
        switch terminal.lowercased() {
        case "warp":            return "/Applications/Warp.app"
        case "iterm2", "iterm": return "/Applications/iTerm.app"
        case "terminal":        return "/Applications/Utilities/Terminal.app"
        case "kitty":           return "/Applications/kitty.app"
        case "alacritty":       return "/Applications/Alacritty.app"
        default:                return "/Applications/\(terminal).app"
        }
    }

    /// App name for AppleScript addressing, from the bundle's CFBundleName.
    var terminalAppName: String {
        let resolved = Self.resolveTerminalPath(terminal)
        if let bundle = Bundle(path: resolved),
           let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String {
            return name
        }
        return URL(fileURLWithPath: resolved).deletingPathExtension().lastPathComponent
    }
}

struct AwarenessConfig: Codable, Equatable {
    var screen_glow: Bool = true
    var live_transcription: Bool = true
    var message_preview: Bool = true
    var live_captions: Bool = false
    var glow_intensity: Double = 0.6
    /// When another agent's reply starts playing, talk to that agent next.
    var follow_speaking_agent: Bool = true
    /// The Agents page shows the agent's terminal where the chat would be;
    /// the browser stays on the right either way (user, 2026-12-15).
    var terminal_instead_of_chat: Bool = false
}
