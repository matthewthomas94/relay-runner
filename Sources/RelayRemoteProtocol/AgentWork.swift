import Foundation

// The Mac chat's view of an agent's work, for the phone's chat to show as
// the Mac's does (user, 2026-12-20: the phone's agent view carries the
// Mac's newer chat): the tool calls of a turn, the to-do list, how much
// context the conversation fills and the 5-hour limit, and what a built-in
// command such as `/context` printed.

/// One line of a change a tool call made.
public struct ChatDiffLine: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case added, removed, context, header, more }
    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// One tool call of an agent's, as the Mac's chat lists it.
public struct WorkStep: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case running, done, failed }

    public var id: String
    /// What it did: "Ran", "Read", "Edited", "Searched"…
    public var verb: String
    /// What it did it to, relative to the project when inside it.
    public var target: String
    public var state: State
    /// A change's lines, capped.
    public var diff: [ChatDiffLine]?
    public var added: Int?
    public var removed: Int?

    public init(id: String, verb: String, target: String, state: State = .running, diff: [ChatDiffLine]? = nil,
                added: Int? = nil, removed: Int? = nil) {
        self.id = id
        self.verb = verb
        self.target = target
        self.state = state
        self.diff = diff
        self.added = added
        self.removed = removed
    }
}

/// One item of the agent's to-do list.
public struct WorkTodo: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pending, completed
        case inProgress = "in_progress"
    }

    public var text: String
    public var status: Status

    public init(text: String, status: Status) {
        self.text = text
        self.status = status
    }
}

/// `agent_work`: what one agent is doing now, sent to every phone whenever
/// it changes and to a phone when it connects. Each frame replaces the last
/// for its agent. A phone before it ignores the frame.
public struct AgentWork: Codable, Equatable, Sendable {
    public var agent: String
    /// The Mac's chat row of tool calls `steps` fill; a new id starts a new
    /// row under the messages since.
    public var rowId: String?
    /// The row's calls, at most `stepLimit`, the newest last.
    public var steps: [WorkStep]
    /// The agent's turn is under way.
    public var working: Bool
    /// When the turn started, in seconds since 1970.
    public var since: Double?
    /// What it is doing now: "running a command", "reading files", "thinking".
    public var activity: String?
    /// The to-do list while something on it is left.
    public var todos: [WorkTodo]?
    public var contextTokens: Int?
    /// The window the provider compacts in, when known.
    public var contextWindow: Int?
    /// Percent of the 5-hour usage limit used, 0 to 100.
    public var fiveHourUsed: Double?
    /// When the 5-hour limit resets, in seconds since 1970.
    public var fiveHourResetsAt: Double?
    /// The chat's newest compaction row: "Compacting the conversation…",
    /// then "Compacted the conversation"; `compactionId` names that row.
    public var compaction: String?
    public var compactionId: String?

    public static let stepLimit = 40
    public static let diffLimit = 24
    public static let targetLimit = 240

    public init(agent: String, rowId: String? = nil, steps: [WorkStep] = [], working: Bool = false,
                since: Double? = nil, activity: String? = nil, todos: [WorkTodo]? = nil, contextTokens: Int? = nil,
                contextWindow: Int? = nil, fiveHourUsed: Double? = nil, fiveHourResetsAt: Double? = nil,
                compaction: String? = nil, compactionId: String? = nil) {
        self.agent = agent
        self.rowId = rowId
        self.steps = steps
        self.working = working
        self.since = since
        self.activity = activity
        self.todos = todos
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.fiveHourUsed = fiveHourUsed
        self.fiveHourResetsAt = fiveHourResetsAt
        self.compaction = compaction
        self.compactionId = compactionId
    }

    /// "337k / 500k context", or "337k context" without the window.
    public var contextLabel: String? {
        guard let contextTokens else { return nil }
        if let contextWindow, contextWindow > 0 {
            return "\(Self.short(contextTokens)) / \(Self.short(contextWindow)) context"
        }
        return "\(Self.short(contextTokens)) context"
    }

    public static func short(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000
            return millions == millions.rounded() ? "\(Int(millions))M" : String(format: "%.1fM", millions)
        }
        return count >= 1000 ? "\(Int((Double(count) / 1000).rounded()))k" : "\(count)"
    }

    /// Small enough for one frame: the newest steps, each change's first
    /// lines, long targets cut in the middle.
    public func fitting() -> AgentWork {
        var work = self
        work.steps = steps.suffix(Self.stepLimit).map { step in
            var step = step
            if step.target.count > Self.targetLimit {
                let half = Self.targetLimit / 2
                step.target = String(step.target.prefix(half)) + "…" + String(step.target.suffix(half))
            }
            if let diff = step.diff, diff.count > Self.diffLimit {
                let more = diff.count - Self.diffLimit
                step.diff = Array(diff.prefix(Self.diffLimit)) + [ChatDiffLine(kind: .more, text: "\(more) more lines")]
            }
            step.diff = step.diff?.map {
                ChatDiffLine(kind: $0.kind, text: $0.text.count > 400 ? String($0.text.prefix(400)) + "…" : $0.text)
            }
            return step
        }
        return work
    }
}

/// RR-642: what a command that only prints (`/context`, `/cost`, `/status`,
/// `/diff`…) printed, as parts the chat draws with its own bars, tables and
/// Markdown instead of a copy of the terminal. The Mac reads it; a snippet
/// of a command the phone sent carries it.
public struct CommandReport: Codable, Equatable, Sendable {
    public enum Part: Codable, Equatable, Sendable {
        /// A share used, drawn as a bar.
        case meter(Meter)
        /// Name and value pairs, under an optional title.
        case fields(title: String?, fields: [Field])
        case table(title: String?, header: [String], rows: [[String]])
        /// Text the chat lays out as Markdown.
        case markdown(String)
        /// A long list, folded behind its title until opened.
        case list(title: String, groups: [Group])
        /// Text that is a picture, such as a heatmap, kept fixed-width.
        case picture(String)
        case diff([ChatDiffLine])
    }

    public struct Meter: Codable, Equatable, Sendable {
        public var title: String
        /// The figure as printed: "49.9k / 500k tokens", "55% left".
        public var value: String
        public var detail: String?
        /// The share used, 0…100, which the bar fills.
        public var used: Double

        public init(title: String, value: String, detail: String? = nil, used: Double) {
            self.title = title
            self.value = value
            self.detail = detail
            self.used = used
        }
    }

    public struct Field: Codable, Equatable, Sendable {
        public var name: String
        public var value: String

        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    public struct Group: Codable, Equatable, Sendable {
        public var name: String?
        public var items: [String]

        public init(name: String? = nil, items: [String]) {
            self.name = name
            self.items = items
        }
    }

    public var parts: [Part]

    public init(parts: [Part]) {
        self.parts = parts
    }
}
