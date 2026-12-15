import Foundation

/// A command or skill the agent's CLI takes, as the chat previews it while
/// the user types `/` (both CLIs) or `$` (Codex skills), the way the TUI's
/// own menus do (user, 2026-12-15).
struct AgentChatCommand: Equatable, Identifiable {
    enum Kind: Equatable { case builtIn, command, skill, file }

    /// `/` or `$`, or `@` for a file or folder.
    let trigger: Character
    /// The name after the trigger, such as `compact` or `figma:figma-use`.
    let name: String
    let detail: String
    let kind: Kind

    var id: String { "\(trigger)\(name)" }
    var invocation: String { "\(trigger)\(name)" }
}

/// The word being typed that names a command: `/` only as the message's
/// first word, as both CLIs read it; `$` as any word, for a Codex skill;
/// `@` as any word, for a file both CLIs attach.
struct AgentChatCommandQuery: Equatable {
    let trigger: Character
    let prefix: String
    /// Where the word starts in the draft.
    let start: String.Index

    init?(draft: String, provider: GeneralConfig.AgentProvider) {
        let wordStart = draft.lastIndex(where: { $0.isWhitespace }).map { draft.index(after: $0) } ?? draft.startIndex
        guard wordStart < draft.endIndex else { return nil }
        let trigger = draft[wordStart]
        switch trigger {
        case "/":
            guard wordStart == draft.startIndex else { return nil }
        case "$":
            guard provider == .codex else { return nil }
        case "@":
            break
        default:
            return nil
        }
        self.trigger = trigger
        prefix = String(draft[draft.index(after: wordStart)...])
        start = wordStart
    }

    /// The draft with the word replaced by `command` and a space after it.
    func complete(_ draft: String, with command: AgentChatCommand) -> String {
        String(draft[..<start]) + command.invocation + " "
    }
}

enum AgentChatCommandCatalog {
    /// The commands `provider` takes in `workingDirectory`: its own, then the
    /// user's and the project's commands and skills, then installed plugins'.
    static func commands(provider: GeneralConfig.AgentProvider, workingDirectory: String?,
                         home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentChatCommand] {
        let project = workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        var found: [AgentChatCommand]
        switch provider {
        case .claude:
            found = claudeBuiltIns
            for root in [project?.appendingPathComponent(".claude"), home.appendingPathComponent(".claude")] {
                guard let root else { continue }
                found += commandFiles(in: root.appendingPathComponent("commands"), trigger: "/")
                found += skills(in: root.appendingPathComponent("skills"), trigger: "/")
            }
            for plugin in claudePlugins(home: home) {
                found += commandFiles(in: plugin.path.appendingPathComponent("commands"), trigger: "/", namespace: plugin.name)
                found += skills(in: plugin.path.appendingPathComponent("skills"), trigger: "/", namespace: plugin.name)
            }
        case .codex:
            found = codexBuiltIns
            found += commandFiles(in: home.appendingPathComponent(".codex/prompts"), trigger: "/", namespace: "prompts")
            for root in [project?.appendingPathComponent(".agents/skills"), project?.appendingPathComponent(".codex/skills"),
                         home.appendingPathComponent(".agents/skills"), home.appendingPathComponent(".codex/skills")] {
                guard let root else { continue }
                found += skills(in: root, trigger: "$")
            }
        }
        // The first of a name wins: built in, then the project's, then the user's.
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }
    }

    /// Those whose name starts with the prefix, then those containing it.
    /// For a file the name is its last path part, so `@chat` finds
    /// `Sources/AgentChat.swift` first, then any path containing it.
    static func matches(_ query: AgentChatCommandQuery, in commands: [AgentChatCommand],
                        limit: Int = 8) -> [AgentChatCommand] {
        let prefix = query.prefix.lowercased()
        let candidates = commands.filter { $0.trigger == query.trigger }
        guard !prefix.isEmpty else { return Array(candidates.prefix(limit)) }
        if query.trigger == "@" {
            let leaf = { (file: AgentChatCommand) in
                (file.name.hasSuffix("/") ? String(file.name.dropLast()) : file.name)
                    .split(separator: "/").last.map { $0.lowercased() } ?? ""
            }
            let starting = candidates.filter { $0.name.lowercased().hasPrefix(prefix) || leaf($0).hasPrefix(prefix) }
            var seen = Set(starting.map(\.id))
            var found = Array(starting.prefix(limit))
            for file in candidates where found.count < limit && !seen.contains(file.id)
            && file.name.lowercased().contains(prefix) {
                seen.insert(file.id)
                found.append(file)
            }
            return found
        }
        let starting = candidates.filter { $0.name.lowercased().hasPrefix(prefix) }
        let containing = candidates.filter {
            !$0.name.lowercased().hasPrefix(prefix) && $0.name.lowercased().contains(prefix)
        }
        return Array((starting + containing).prefix(limit))
    }

    /// The project's files and folders for `@`, as paths from
    /// `workingDirectory`: git's tracked and untracked-but-not-ignored files
    /// in a repository, else a walk that skips hidden folders. Folders end
    /// in `/`, as the TUI lists them. At most `limit` files are read.
    static func files(in workingDirectory: String?, limit: Int = 20_000) -> [AgentChatCommand] {
        guard let workingDirectory else { return [] }
        let root = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        let paths = Array((gitFiles(in: root) ?? walkedFiles(in: root, limit: limit)).prefix(limit))
        var folders = Set<String>()
        for path in paths {
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                guard folders.insert(parts.joined(separator: "/") + "/").inserted else { break }
                parts = parts.dropLast()
            }
        }
        // Shallow paths first, so an empty `@` starts at the top of the project.
        let depth = { (path: String) in path.dropLast(path.hasSuffix("/") ? 1 : 0).filter { $0 == "/" }.count }
        let all = (folders + paths).map { (path: $0, depth: depth($0)) }.sorted {
            $0.depth != $1.depth ? $0.depth < $1.depth : $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        return all.map { AgentChatCommand(trigger: "@", name: $0.path, detail: "", kind: .file) }
    }

    private static func gitFiles(in root: URL) -> [String]? {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", root.path, "ls-files", "--cached", "--others", "--exclude-standard", "-z"]
        let output = Pipe()
        git.standardOutput = output
        git.standardError = FileHandle.nullDevice
        do { try git.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).split(separator: "\0").map(String.init)
    }

    private static func walkedFiles(in root: URL, limit: Int) -> [String] {
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let base = root.standardizedFileURL.path + "/"
        var found: [String] = []
        for case let url as URL in walk {
            if url.lastPathComponent == "node_modules" { walk.skipDescendants(); continue }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(base) else { continue }
            found.append(String(path.dropFirst(base.count)))
            if found.count >= limit { break }
        }
        return found
    }

    // MARK: Reading

    /// `<name>.md` files, and one folder down as `<folder>:<name>`.
    static func commandFiles(in directory: URL, trigger: Character, namespace: String? = nil) -> [AgentChatCommand] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        var found: [AgentChatCommand] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if entry.pathExtension == "md" {
                let name = entry.deletingPathExtension().lastPathComponent
                found.append(command(at: entry, name: qualified(name, namespace), trigger: trigger, kind: .command))
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let inner = try? manager.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                for file in inner.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension == "md" {
                    let name = "\(entry.lastPathComponent):\(file.deletingPathExtension().lastPathComponent)"
                    found.append(command(at: file, name: qualified(name, namespace), trigger: trigger, kind: .command))
                }
            }
        }
        return found
    }

    /// Each `<skill>/SKILL.md`, named by its folder unless its front matter names it.
    static func skills(in directory: URL, trigger: Character, namespace: String? = nil) -> [AgentChatCommand] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).compactMap { folder in
            let file = folder.appendingPathComponent("SKILL.md")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let front = frontMatter(text)
            let name = front["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent
            return AgentChatCommand(trigger: trigger, name: qualified(name, namespace),
                                    detail: front["description"] ?? firstLine(text), kind: .skill)
        }
    }

    private static func command(at file: URL, name: String, trigger: Character,
                                kind: AgentChatCommand.Kind) -> AgentChatCommand {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return AgentChatCommand(trigger: trigger, name: name,
                                detail: frontMatter(text)["description"] ?? firstLine(text), kind: kind)
    }

    private static func qualified(_ name: String, _ namespace: String?) -> String {
        namespace.map { "\($0):\(name)" } ?? name
    }

    /// The `key: value` lines between a leading pair of `---` lines.
    static func frontMatter(_ text: String) -> [String: String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return [:] }
        var values: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.trimmingCharacters(in: .whitespaces) == "---" { break }
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" ") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                value = String(value.dropFirst().dropLast())
            }
            values[key] = value
        }
        return values
    }

    /// The first line of prose after any front matter, without a heading mark.
    static func firstLine(_ text: String) -> String {
        var lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            lines = Array(lines[(end + 1)...])
        }
        return lines.first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) ?? ""
    }

    /// Installed Claude Code plugins: their names and folders.
    static func claudePlugins(home: URL) -> [(name: String, path: URL)] {
        let file = home.appendingPathComponent(".claude/plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = json["plugins"] as? [String: Any] else { return [] }
        return plugins.keys.sorted().compactMap { key in
            guard let installs = plugins[key] as? [[String: Any]],
                  let path = installs.first?["installPath"] as? String else { return nil }
            let name = key.split(separator: "@").first.map(String.init) ?? key
            return (name, URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    // MARK: Built in

    private static func builtIn(_ trigger: Character, _ pairs: [(String, String)]) -> [AgentChatCommand] {
        pairs.map { AgentChatCommand(trigger: trigger, name: $0.0, detail: $0.1, kind: .builtIn) }
    }

    /// Claude Code's own commands.
    static let claudeBuiltIns = builtIn("/", [
        ("add-dir", "Add a working directory"),
        ("agents", "Manage subagents"),
        ("bug", "Report a bug"),
        ("clear", "Clear the conversation"),
        ("compact", "Compact the conversation, with optional focus instructions"),
        ("config", "Open settings"),
        ("context", "Show what is using the context window"),
        ("cost", "Show token usage"),
        ("doctor", "Check the Claude Code installation"),
        ("export", "Export the conversation"),
        ("help", "Show help"),
        ("hooks", "Manage hooks"),
        ("init", "Write a CLAUDE.md for the project"),
        ("login", "Sign in"),
        ("logout", "Sign out"),
        ("mcp", "Manage MCP servers"),
        ("memory", "Edit CLAUDE.md memory files"),
        ("model", "Choose the model"),
        ("permissions", "View or change permissions"),
        ("plugin", "Manage plugins"),
        ("pr-comments", "Show a pull request's comments"),
        ("release-notes", "Show release notes"),
        ("resume", "Resume a conversation"),
        ("review", "Review a pull request"),
        ("rewind", "Rewind the conversation or code"),
        ("security-review", "Review the pending changes for security"),
        ("status", "Show version, model, account and connectivity"),
        ("todos", "List the current to-dos"),
        ("usage", "Show plan usage limits"),
    ])

    /// Codex's own commands.
    static let codexBuiltIns = builtIn("/", [
        ("approvals", "Choose what Codex can do without asking"),
        ("compact", "Summarise the conversation to free context"),
        ("diff", "Show the git diff, including untracked files"),
        ("init", "Write an AGENTS.md for the project"),
        ("logout", "Sign out"),
        ("mcp", "List the configured MCP tools"),
        ("mention", "Mention a file"),
        ("model", "Choose the model and reasoning effort"),
        ("new", "Start a new conversation"),
        ("review", "Review the current changes"),
        ("status", "Show the session's configuration and token usage"),
        ("undo", "Undo the last turn's changes"),
    ])
}

/// The chat's read of the agent's commands, kept briefly so typing does not
/// read the folders on every key, and the list's highlighted row.
struct AgentChatCommandList {
    private(set) var all: [AgentChatCommand] = []
    /// The project's files, read only once `@` is typed.
    private(set) var files: [AgentChatCommand] = []
    var selected = 0
    private var loaded: (key: String, at: Date)?
    private var filesLoaded: (key: String, at: Date)?
    /// The draft Escape closed the list on; it stays closed until the draft changes.
    private var dismissedDraft: String?

    /// How long a read stands before a newly typed `/` or `$` reads again.
    static let freshFor: TimeInterval = 30

    mutating func loadIfStale(provider: GeneralConfig.AgentProvider, workingDirectory: String?, now: Date = Date()) {
        let key = "\(provider.rawValue)|\(workingDirectory ?? "")"
        if let loaded, loaded.key == key, now.timeIntervalSince(loaded.at) < Self.freshFor { return }
        all = AgentChatCommandCatalog.commands(provider: provider, workingDirectory: workingDirectory)
        loaded = (key, now)
    }

    mutating func loadFilesIfStale(workingDirectory: String?, now: Date = Date()) {
        let key = workingDirectory ?? ""
        if let filesLoaded, filesLoaded.key == key, now.timeIntervalSince(filesLoaded.at) < Self.freshFor { return }
        files = AgentChatCommandCatalog.files(in: workingDirectory)
        filesLoaded = (key, now)
    }

    /// What the list offers for `query`.
    func candidates(for query: AgentChatCommandQuery) -> [AgentChatCommand] {
        query.trigger == "@" ? files : all
    }

    func isDismissed(_ draft: String) -> Bool { dismissedDraft == draft }

    mutating func dismiss(_ draft: String) {
        dismissedDraft = draft
        selected = 0
    }
}

/// Up and Down in an empty text box step through the messages the user
/// typed to the agent, newest first, as the TUI's prompt history does.
struct AgentChatHistory: Equatable {
    /// Typed messages, oldest first.
    let entries: [String]
    /// Which entry is in the box, counted back from the newest; nil for none.
    private(set) var position: Int?

    init(_ messages: [AgentChatMessage]) {
        entries = messages.compactMap { message in
            guard message.role == .user, message.source == .chat || message.source == .terminal else { return nil }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : message.text
        }
    }

    /// Whether Up or Down belongs to the history: the box is empty or still
    /// holds the entry it last showed, unedited.
    func owns(_ draft: String) -> Bool {
        if let position { return draft == entries[entries.count - 1 - position] }
        return draft.isEmpty
    }

    /// The older entry, or nil at the oldest.
    mutating func older() -> String? {
        let next = (position ?? -1) + 1
        guard next < entries.count else { return nil }
        position = next
        return entries[entries.count - 1 - next]
    }

    /// The newer entry, or the empty box after the newest.
    mutating func newer() -> String? {
        guard let position else { return nil }
        if position == 0 {
            self.position = nil
            return ""
        }
        self.position = position - 1
        return entries[entries.count - position]
    }
}

/// Claude Code's permission mode, from the line it draws under its prompt
/// box ("⏸ plan mode on (shift+tab to cycle)"); nil in the default mode,
/// where it draws none. Shift-Tab steps through the modes, in the chat as
/// in the TUI.
enum AgentChatPermissionMode {
    /// Shift-Tab, as the terminal sends it.
    static let cycleKeys: [UInt8] = [27, 91, 90]

    static func parse(_ screen: AgentPromptScreen) -> String? {
        // Only below the prompt box's closing rule: the output above may quote anything.
        guard let rule = screen.rows.lastIndex(where: { $0.hasPrefix("─") }) else { return nil }
        for row in screen.rows[(rule + 1)...] {
            let text = row.trimmingCharacters(in: .whitespaces)
            guard let range = text.range(of: " on", options: []),
                  text[range.upperBound...].first.map({ $0 == " " || $0 == "(" }) ?? true else { continue }
            let label = text[..<range.lowerBound]
                .drop(while: { !$0.isLetter })
                .trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, label.count <= 30,
                  label.allSatisfy({ $0.isLetter || $0 == " " || $0 == "-" }) else { continue }
            return label.prefix(1).uppercased() + label.dropFirst()
        }
        return nil
    }
}

/// What a command the chat sent printed, for the chat to show it (user,
/// 2026-12-16: "all commands work as expected in chat").
enum AgentChatCommandOutput {
    /// Claude Code's output of a built-in command, as its session file keeps
    /// it: `<local-command-stdout>` with the terminal's colours; nil for the
    /// line naming the command, and for empty output.
    static func localCommand(_ content: String) -> String? {
        let tags = ["local-command-stdout", "local-command-stderr"]
        guard let tag = tags.first(where: { content.contains("<\($0)>") }),
              let open = content.range(of: "<\(tag)>") else { return nil }
        let close = content.range(of: "</\(tag)>", range: open.upperBound..<content.endIndex)
        // Claude Code starts the output with a space after the tag.
        let body = String(content[open.upperBound..<(close?.lowerBound ?? content.endIndex)].drop(while: { $0 == " " }))
        let text = trimmed(withoutEscapes(body).components(separatedBy: "\n"))
        return text.isEmpty ? nil : text
    }

    /// Claude Code's settings panel (`/usage`, `/status`, `/config`,
    /// `/stats`) when the screen shows it: its rows under the tab bar,
    /// without the scroll marks. Nil when no panel is open.
    static func settingsPanel(_ rows: [String]) -> String? {
        guard let header = rows.lastIndex(where: isTabBar) else { return nil }
        let body = rows[(header + 1)...].map { row -> String in
            var row = row
            while let last = row.last, last == "↓" || last == "↑" || last == " " { row.removeLast() }
            return row
        }
        let text = trimmed(Array(body))
        return text.isEmpty ? nil : text
    }

    private static func isTabBar(_ row: String) -> Bool {
        let words = row.split(separator: " ")
        return words.first == "Settings" && ["Status", "Config", "Usage"].allSatisfy { words.contains(Substring($0)) }
    }

    /// The lines without leading and trailing blank ones, runs of blank lines
    /// as one, and the indentation they all share.
    private static func trimmed(_ lines: [String]) -> String {
        var kept: [String] = []
        for line in lines {
            let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
            if blank, kept.last?.isEmpty ?? true { continue }
            kept.append(blank ? "" : line)
        }
        while kept.last?.isEmpty == true { kept.removeLast() }
        let indent = kept.filter { !$0.isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return kept.map { $0.isEmpty ? $0 : String($0.dropFirst(indent)) }.joined(separator: "\n")
    }

    private static func withoutEscapes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
