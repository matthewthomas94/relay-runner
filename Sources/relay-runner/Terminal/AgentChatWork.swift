import Foundation
import RelayRemoteProtocol

/// One tool call of the agent's, as the chat shows it under the turn: what it
/// ran, read or changed, and, for a change, the lines it changed (user,
/// 2026-12-15: the chat mirrors the TUI's tool calls and diffs).
struct AgentChatToolStep: Codable, Equatable, Identifiable {
    enum State: String, Codable { case running, done, failed }

    /// The provider's id for the call, which ties its result to it.
    let id: String
    /// The tool's own name, such as `Bash` or `apply_patch`.
    let tool: String
    /// What it did, such as "Ran" or "Edited".
    let verb: String
    /// What it did it to: a command, a path, a pattern or a query.
    let target: String
    var state: State = .running
    /// A change's lines, at most `AgentChatDiff.lineLimit` of them.
    var diff: [AgentChatDiffLine]?
    var added: Int?
    var removed: Int?

    /// What the agent is doing while this call runs, as the working row
    /// says it: "Sky is reading files".
    var activity: String {
        switch verb {
        case "Ran": return "running a command"
        case "Read": return "reading files"
        case "Edited", "Wrote": return "editing files"
        case "Searched": return "searching the code"
        case "Searched the web": return "searching the web"
        case "Fetched": return "reading a web page"
        case "Asked": return "working with an agent"
        default: return "using a tool"
        }
    }

    var icon: LucideIcon {
        switch verb {
        case "Ran": return .squareTerminal
        case "Read": return .fileText
        case "Edited", "Wrote": return .squarePen
        case "Searched": return .search
        case "Fetched": return .link
        case "Searched the web": return .search
        case "Asked": return .sparkles
        default: return .zap
        }
    }
}

/// The phone's chat draws the same lines (`agent_work`).
typealias AgentChatDiffLine = ChatDiffLine

/// One item of the agent's to-do list (Claude Code's TodoWrite and task
/// tools, Codex's plan).
struct AgentChatTodo: Equatable, Identifiable {
    enum Status: String { case pending, inProgress, completed }
    var id: String
    var text: String
    /// What the item says while it is being done, such as "Running tests".
    var activeText: String?
    var status: Status

    static func status(_ raw: String?) -> Status? {
        switch raw {
        case "pending": return .pending
        case "in_progress": return .inProgress
        case "completed": return .completed
        default: return nil
        }
    }
}

/// How much of the model's context the conversation fills: tokens, and the
/// window when the provider says it (Codex does; Claude Code's transcript
/// does not).
struct AgentChatContextUse: Equatable {
    let tokens: Int
    var window: Int?

    /// "337k / 500k context" against the window the provider compacts in, so
    /// the person can see how close the compaction is.
    var label: String {
        if let window, window > 0 {
            return "\(Self.short(tokens)) / \(Self.short(window)) context"
        }
        return "\(Self.short(tokens)) context"
    }

    static func short(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000
            return millions == millions.rounded() ? "\(Int(millions))M" : String(format: "%.1fM", millions)
        }
        return count >= 1000 ? "\(Int((Double(count) / 1000).rounded()))k" : "\(count)"
    }
}

/// What Claude Code gives its status line, as the session's status line
/// command saves it in the spool (`provider_status.json`): the context
/// window, and how much of the 5-hour usage limit is used.
struct AgentChatProviderStatus: Equatable {
    /// The window the provider compacts in: the auto-compact window when one
    /// is set, else the model's whole window.
    var contextWindow: Int?
    /// Percent of the 5-hour limit used, 0 to 100.
    var fiveHourUsed: Double?
    var fiveHourResetsAt: Date?

    static let fileName = "provider_status.json"

    /// `{"auto_compact_window": "500000", "status": {…}}`; a bare status is read too.
    static func parse(_ data: Data) -> AgentChatProviderStatus? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let status = root["status"] as? [String: Any] ?? root
        let compactWindow = (root["auto_compact_window"] as? String)
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let modelWindow = ((status["context_window"] as? [String: Any])?["context_window_size"] as? NSNumber)?.intValue
        var result = AgentChatProviderStatus()
        result.contextWindow = [compactWindow, modelWindow].compactMap { $0 }.filter { $0 > 0 }.min()
        if let five = (status["rate_limits"] as? [String: Any])?["five_hour"] as? [String: Any] {
            result.fiveHourUsed = (five["used_percentage"] as? NSNumber).map { min(100, max(0, $0.doubleValue)) }
            result.fiveHourResetsAt = (five["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        }
        return result
    }

    /// The share used now: none once the limit has reset.
    func fiveHourUsed(at now: Date) -> Double? {
        guard let used = fiveHourUsed else { return nil }
        if let resets = fiveHourResetsAt, resets <= now { return 0 }
        return used
    }
}

/// Reads the status file again only when it changed.
struct AgentChatProviderStatusReader {
    private var path: String?
    private var modified: Date?
    private var size: Int?
    private(set) var status: AgentChatProviderStatus?

    mutating func read(_ path: String?) -> AgentChatProviderStatus? {
        guard let path else {
            self = AgentChatProviderStatusReader()
            return nil
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let modified = attributes?[.modificationDate] as? Date
        let size = (attributes?[.size] as? NSNumber)?.intValue
        guard path != self.path || modified != self.modified || size != self.size else { return status }
        self.path = path
        self.modified = modified
        self.size = size
        if attributes != nil, let data = FileManager.default.contents(atPath: path),
           let parsed = AgentChatProviderStatus.parse(data) {
            status = parsed
        } else if attributes == nil {
            status = nil
        }
        return status
    }
}

/// What a line of the provider's own session file says happened.
enum AgentChatWorkEvent: Equatable {
    case toolStarted(AgentChatToolStep, date: Date)
    case toolFinished(id: String, failed: Bool, date: Date)
    /// The whole list, as TodoWrite and Codex's plan send it.
    case todos([AgentChatTodo])
    /// Claude Code's task tools change one item at a time.
    case todoCreated(AgentChatTodo)
    case todoUpdated(id: String, status: String?, text: String?)
    /// A created task's id, once the provider's result names it.
    case todoIdentified(provisional: String, id: String)
    case context(AgentChatContextUse)
    /// What a built-in command printed, such as `/context`.
    case commandOutput(String, date: Date)
}

enum AgentChatDiff {
    static let lineLimit = 60

    /// The lines from `old` to `new`, without the lines both share at the
    /// start and the end, which an edit's strings usually carry for context.
    static func lines(old: String, new: String) -> [AgentChatDiffLine] {
        let before = old.components(separatedBy: "\n")
        let after = new.components(separatedBy: "\n")
        var head = 0
        while head < before.count, head < after.count, before[head] == after[head] { head += 1 }
        var tail = 0
        while tail < before.count - head, tail < after.count - head,
              before[before.count - 1 - tail] == after[after.count - 1 - tail] { tail += 1 }
        let removed = before[head..<(before.count - tail)].map { AgentChatDiffLine(kind: .removed, text: $0) }
        let added = after[head..<(after.count - tail)].map { AgentChatDiffLine(kind: .added, text: $0) }
        return removed + added
    }

    /// At most `lineLimit` lines, then one that says how many more there are.
    static func capped(_ lines: [AgentChatDiffLine]) -> [AgentChatDiffLine] {
        guard lines.count > lineLimit else { return lines }
        return Array(lines.prefix(lineLimit)) + [AgentChatDiffLine(kind: .more, text: "\(lines.count - lineLimit) more lines")]
    }

    /// A Codex `apply_patch` body: its files, and its lines with a header per file.
    static func patch(_ text: String) -> (files: [String], lines: [AgentChatDiffLine]) {
        var files: [String] = []
        var lines: [AgentChatDiffLine] = []
        for line in text.components(separatedBy: "\n") {
            for marker in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where line.hasPrefix(marker) {
                let path = String(line.dropFirst(marker.count))
                files.append(path)
                lines.append(AgentChatDiffLine(kind: .header, text: path))
            }
            if line.hasPrefix("***") || line.hasPrefix("@@") { continue }
            if line.hasPrefix("+") {
                lines.append(AgentChatDiffLine(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-") {
                lines.append(AgentChatDiffLine(kind: .removed, text: String(line.dropFirst())))
            } else if line.hasPrefix(" ") {
                lines.append(AgentChatDiffLine(kind: .context, text: String(line.dropFirst())))
            }
        }
        return (files, lines)
    }
}

/// Reads one line of the provider's session file: Claude Code's transcript
/// or Codex's rollout. Keeps which call is which, so a result finds its call.
struct AgentChatProviderLog {
    private var calls: [String: String] = [:]
    private var createdTodos = 0
    /// TaskCreate calls waiting for their result, and the id they were given meanwhile.
    private var created: [String: String] = [:]

    mutating func events(_ line: Data) -> [AgentChatWorkEvent] {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return [] }
        let date = (json["timestamp"] as? String).flatMap(Self.date) ?? Date()
        if let payload = json["payload"] as? [String: Any] {
            return codex(json["type"] as? String, payload, date: date)
        }
        return claude(json, date: date)
    }

    // MARK: Claude Code

    private mutating func claude(_ json: [String: Any], date: Date) -> [AgentChatWorkEvent] {
        if json["type"] as? String == "system", json["subtype"] as? String == "local_command",
           let output = (json["content"] as? String).flatMap(AgentChatCommandOutput.localCommand) {
            return [.commandOutput(output, date: date)]
        }
        // A subagent's own steps are its, not the agent's.
        guard json["isSidechain"] as? Bool != true, let message = json["message"] as? [String: Any] else { return [] }
        // Claude Code files the output of a command that changed something,
        // such as `/model`, as a user message instead (user, 2026-12-26:
        // the phone never said the model had changed).
        if json["type"] as? String == "user",
           let output = (message["content"] as? String).flatMap(AgentChatCommandOutput.userCommand) {
            return [.commandOutput(output, date: date)]
        }
        var events: [AgentChatWorkEvent] = []
        switch json["type"] as? String {
        case "assistant":
            for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                calls[id] = name
                let input = block["input"] as? [String: Any] ?? [:]
                events += claudeTool(id: id, name: name, input: input, date: date)
            }
            if let usage = message["usage"] as? [String: Any] {
                let tokens = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"]
                    .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
                if tokens > 0 { events.append(.context(AgentChatContextUse(tokens: tokens))) }
            }
        case "user":
            for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String, let name = calls.removeValue(forKey: id) else { continue }
                if name == "TaskCreate" {
                    // "Task #3 created successfully: …" names the new task's id.
                    let text = Self.text(block["content"])
                    if let provisional = created.removeValue(forKey: id),
                       let range = text.range(of: #"#\d+"#, options: .regularExpression) {
                        events.append(.todoIdentified(provisional: provisional, id: String(text[range].dropFirst())))
                    }
                } else if !Self.listTools.contains(name) {
                    events.append(.toolFinished(id: id, failed: block["is_error"] as? Bool == true, date: date))
                }
            }
        default:
            break
        }
        return events
    }

    private static let listTools: Set<String> = ["TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet"]

    private mutating func claudeTool(id: String, name: String, input: [String: Any],
                                     date: Date) -> [AgentChatWorkEvent] {
        func text(_ key: String) -> String { input[key] as? String ?? "" }
        switch name {
        case "TodoWrite":
            let todos = (input["todos"] as? [[String: Any]] ?? []).enumerated().compactMap { index, item -> AgentChatTodo? in
                guard let content = item["content"] as? String, let status = AgentChatTodo.status(item["status"] as? String)
                else { return nil }
                return AgentChatTodo(id: "\(index)", text: content, activeText: item["activeForm"] as? String, status: status)
            }
            return [.todos(todos)]
        case "TaskCreate":
            createdTodos += 1
            created[id] = "\(createdTodos)"
            return [.todoCreated(AgentChatTodo(id: "\(createdTodos)", text: text("subject"),
                                               activeText: input["activeForm"] as? String, status: .pending))]
        case "TaskUpdate":
            let taskID = input["taskId"].map { "\($0)" } ?? ""
            return [.todoUpdated(id: taskID, status: input["status"] as? String, text: input["subject"] as? String)]
        case "TaskList", "TaskGet":
            return []
        default:
            break
        }
        var step: AgentChatToolStep
        switch name {
        case "Bash":
            step = AgentChatToolStep(id: id, tool: name, verb: "Ran", target: Self.firstLine(text("command")))
        case "Read":
            step = AgentChatToolStep(id: id, tool: name, verb: "Read", target: text("file_path"))
        case "Edit":
            step = AgentChatToolStep(id: id, tool: name, verb: "Edited", target: text("file_path"))
            step.setDiff(AgentChatDiff.lines(old: text("old_string"), new: text("new_string")))
        case "MultiEdit":
            step = AgentChatToolStep(id: id, tool: name, verb: "Edited", target: text("file_path"))
            let edits = input["edits"] as? [[String: Any]] ?? []
            step.setDiff(edits.flatMap {
                AgentChatDiff.lines(old: $0["old_string"] as? String ?? "", new: $0["new_string"] as? String ?? "")
            })
        case "Write":
            step = AgentChatToolStep(id: id, tool: name, verb: "Wrote", target: text("file_path"))
            step.setDiff(text("content").components(separatedBy: "\n").map { AgentChatDiffLine(kind: .added, text: $0) })
        case "NotebookEdit":
            step = AgentChatToolStep(id: id, tool: name, verb: "Edited", target: text("notebook_path"))
        case "Grep", "Glob":
            step = AgentChatToolStep(id: id, tool: name, verb: "Searched", target: text("pattern"))
        case "WebFetch":
            step = AgentChatToolStep(id: id, tool: name, verb: "Fetched", target: text("url"))
        case "WebSearch":
            step = AgentChatToolStep(id: id, tool: name, verb: "Searched the web", target: text("query"))
        case "Agent", "Task":
            step = AgentChatToolStep(id: id, tool: name, verb: "Asked", target: "an agent to \(text("description"))")
        default:
            step = AgentChatToolStep(id: id, tool: name, verb: "Used", target: Self.toolName(name))
        }
        return [.toolStarted(step, date: date)]
    }

    // MARK: Codex

    private mutating func codex(_ type: String?, _ payload: [String: Any], date: Date) -> [AgentChatWorkEvent] {
        switch (type, payload["type"] as? String) {
        case ("event_msg", "token_count"?):
            guard let info = payload["info"] as? [String: Any],
                  let last = info["last_token_usage"] as? [String: Any],
                  let tokens = last["total_tokens"] as? Int else { return [] }
            return [.context(AgentChatContextUse(tokens: tokens, window: info["model_context_window"] as? Int))]
        case ("response_item", "function_call"?), ("response_item", "custom_tool_call"?):
            guard let id = payload["call_id"] as? String, let name = payload["name"] as? String else { return [] }
            let raw = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
            let arguments = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
            if name == "update_plan" {
                let plan = (arguments["plan"] as? [[String: Any]] ?? []).enumerated().compactMap { index, item -> AgentChatTodo? in
                    guard let step = item["step"] as? String, let status = AgentChatTodo.status(item["status"] as? String)
                    else { return nil }
                    return AgentChatTodo(id: "\(index)", text: step, status: status)
                }
                return [.todos(plan)]
            }
            calls[id] = name
            var step: AgentChatToolStep
            switch name {
            case "shell", "exec_command", "container.exec", "local_shell":
                step = AgentChatToolStep(id: id, tool: name, verb: "Ran", target: Self.firstLine(Self.command(arguments)))
            case "apply_patch":
                let patch = arguments["input"] as? String ?? raw
                let parsed = AgentChatDiff.patch(patch)
                step = AgentChatToolStep(id: id, tool: name, verb: "Edited", target: parsed.files.joined(separator: ", "))
                step.setDiff(parsed.lines)
            default:
                step = AgentChatToolStep(id: id, tool: name, verb: "Used", target: Self.toolName(name))
            }
            return [.toolStarted(step, date: date)]
        case ("response_item", "local_shell_call"?):
            guard let id = payload["call_id"] as? String ?? payload["id"] as? String else { return [] }
            calls[id] = "local_shell"
            let action = payload["action"] as? [String: Any] ?? [:]
            return [.toolStarted(AgentChatToolStep(id: id, tool: "local_shell", verb: "Ran",
                                                   target: Self.firstLine(Self.command(action))), date: date)]
        case ("response_item", "web_search_call"?):
            let action = payload["action"] as? [String: Any] ?? [:]
            let step = AgentChatToolStep(id: payload["id"] as? String ?? UUID().uuidString, tool: "web_search",
                                         verb: "Searched the web", target: action["query"] as? String ?? "",
                                         state: .done)
            return [.toolStarted(step, date: date)]
        case ("response_item", "function_call_output"?), ("response_item", "custom_tool_call_output"?):
            guard let id = payload["call_id"] as? String, calls.removeValue(forKey: id) != nil else { return [] }
            return [.toolFinished(id: id, failed: Self.codexFailed(payload["output"]), date: date)]
        default:
            return []
        }
    }

    /// A shell call's command line: `cmd`, or the script of `bash -lc`.
    private static func command(_ arguments: [String: Any]) -> String {
        if let cmd = arguments["cmd"] as? String { return cmd }
        guard let parts = arguments["command"] as? [String] else { return arguments["command"] as? String ?? "" }
        if parts.count >= 3, ["-lc", "-c"].contains(parts[parts.count - 2]) { return parts[parts.count - 1] }
        return parts.joined(separator: " ")
    }

    private static func codexFailed(_ output: Any?) -> Bool {
        var text = Self.text(output)
        if let data = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let code = (json["metadata"] as? [String: Any])?["exit_code"] as? Int { return code != 0 }
            text = json["output"] as? String ?? text
        }
        guard let range = text.range(of: #"(?:Exit code:|exited with code) (-?\d+)"#, options: .regularExpression) else {
            return false
        }
        return !text[range].hasSuffix(" 0")
    }

    // MARK: Helpers

    /// `mcp__relay-app__send_snippet` as "relay-app send_snippet".
    static func toolName(_ name: String) -> String {
        guard name.hasPrefix("mcp__") else { return name }
        return name.dropFirst(5).components(separatedBy: "__").joined(separator: " ")
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? text
        let more = text.contains("\n") && line != text.trimmingCharacters(in: .newlines)
        return line + (more ? " …" : "")
    }

    private static func text(_ content: Any?) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func date(_ text: String) -> Date? {
        fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

extension AgentChatToolStep {
    fileprivate mutating func setDiff(_ lines: [AgentChatDiffLine]) {
        diff = AgentChatDiff.capped(lines)
        added = lines.filter { $0.kind == .added }.count
        removed = lines.filter { $0.kind == .removed }.count
    }
}

/// The agent's to-do list as the session file's events change it.
struct AgentChatTodoList: Equatable {
    private(set) var items: [AgentChatTodo] = []

    mutating func apply(_ event: AgentChatWorkEvent) {
        switch event {
        case .todos(let todos):
            items = todos
        case .todoCreated(let todo):
            items.append(todo)
        case .todoIdentified(let provisional, let id):
            guard provisional != id, let index = items.firstIndex(where: { $0.id == provisional }) else { return }
            items[index].id = id
        case .todoUpdated(let id, let status, let text):
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            if status == "deleted" {
                items.remove(at: index)
                return
            }
            if let status = AgentChatTodo.status(status) { items[index].status = status }
            if let text { items[index].text = text }
        default:
            break
        }
    }

    /// The list shows while something on it is still to do.
    var isOpen: Bool { items.contains { $0.status != .completed } }
}

/// Follows the provider's session file of one agent. The file is named in
/// the session's native binding, which the provider hook writes; a file
/// seen for the first time is read from its last part only, since a long
/// session's transcript runs to many megabytes.
struct AgentChatProviderLogReader {
    private(set) var path: String?
    private var bindingPath: String?
    private var resolvedAt: Date?
    private var offset: UInt64 = 0
    private(set) var log = AgentChatProviderLog()
    private(set) var isNewFile = false

    static let tailBytes: UInt64 = 2_000_000
    static let resolveEvery: TimeInterval = 5

    /// The new complete lines; `isNewFile` says they start a file not read before.
    mutating func read(bindingPath: String?, now: Date = Date()) -> [Data] {
        if bindingPath != self.bindingPath {
            self.bindingPath = bindingPath
            resolvedAt = nil
        }
        if resolvedAt.map({ now.timeIntervalSince($0) >= Self.resolveEvery }) ?? true {
            resolvedAt = now
            let resolved = bindingPath.flatMap { Self.transcriptPath(bindingPath: $0) }
            if resolved != path {
                path = resolved
                offset = 0
                log = AgentChatProviderLog()
                isNewFile = true
            }
        }
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { offset = 0 }
        var skipFirst = false
        if offset == 0, size > Self.tailBytes {
            offset = size - Self.tailBytes
            skipFirst = true
        }
        guard size > offset, (try? handle.seek(toOffset: offset)) != nil,
              let data = try? handle.readToEnd(), let end = data.lastIndex(of: 0x0A) else { return [] }
        offset += UInt64(end - data.startIndex + 1)
        var lines = data[data.startIndex..<end].split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        if skipFirst, !lines.isEmpty { lines.removeFirst() }
        return lines.filter { !$0.isEmpty }
    }

    /// Parses `lines` with the reader's own call table.
    mutating func events(_ lines: [Data]) -> [AgentChatWorkEvent] {
        isNewFile = false
        return lines.flatMap { log.events($0) }
    }

    static func transcriptPath(bindingPath: String) -> String? {
        guard let data = FileManager.default.contents(atPath: bindingPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = json["transcript_path"] as? String, !path.isEmpty else { return nil }
        return path
    }
}
