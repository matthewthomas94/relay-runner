import Foundation
import RelayRemoteProtocol

/// The Mac chat's view of each agent's work, sent to the phones as
/// `agent_work` whenever it changes (user, 2026-12-20: the phone's agent
/// view carries the Mac's newer chat): the newest row of tool calls, the
/// working row, the to-do list, context and the 5-hour limit, and the
/// newest compaction row.
final class AgentWorkRemotePublisher {
    /// Sends a frame to every phone connected now.
    var broadcast: (Frame) -> Void = { _ in }
    weak var chat: AgentChatModel?
    /// The agent's project folder, which tool targets are shown relative to.
    var workingDirectory: (SessionAgent) -> String? = { _ in nil }
    var now: () -> Date = Date.init

    private var sent: [SessionAgent: AgentWork] = [:]
    private let lock = NSLock()
    private var lines: [SessionAgent: Data] = [:]

    /// Compares each agent's work with what the phones have and sends what changed.
    func refresh() {
        guard let chat else { return }
        for agent in SessionAgent.allCases {
            let work = Self.work(for: agent, in: chat, workingDirectory: workingDirectory(agent), now: now())
            guard work != sent[agent] else { continue }
            sent[agent] = work
            guard let line = try? FrameCodec.encode(.agentWork(work)) else { continue }
            lock.lock()
            lines[agent] = line
            lock.unlock()
            broadcast(.agentWork(work))
        }
    }

    /// Every agent's work now, for a phone that just connected.
    var currentLines: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return SessionAgent.allCases.compactMap { lines[$0] }
    }

    static func work(for agent: SessionAgent, in chat: AgentChatModel, workingDirectory: String?,
                     now: Date) -> AgentWork {
        let messages = chat.messages(agent)
        var work = AgentWork(agent: agent.slug)
        if let row = messages.last(where: { $0.tools?.isEmpty == false }), let tools = row.tools {
            work.rowId = row.id.uuidString.lowercased()
            work.steps = tools.map { step in
                WorkStep(id: step.id, verb: step.verb,
                         target: AgentChatToolSummary.relative(step.target, to: workingDirectory),
                         state: WorkStep.State(rawValue: step.state.rawValue) ?? .done,
                         diff: step.diff, added: step.added, removed: step.removed)
            }
        }
        work.working = chat.working.contains(agent)
        if work.working {
            work.since = chat.workingSince[agent]?.timeIntervalSince1970
            work.activity = chat.activity(agent)
        }
        if let list = chat.todos[agent], list.isOpen {
            work.todos = list.items.map { todo in
                let status: WorkTodo.Status = switch todo.status {
                case .pending: .pending
                case .inProgress: .inProgress
                case .completed: .completed
                }
                return WorkTodo(text: todo.status == .inProgress ? todo.activeText ?? todo.text : todo.text,
                                status: status)
            }
        }
        if let use = chat.contextUse[agent] {
            work.contextTokens = use.tokens
            work.contextWindow = use.window
        }
        if let status = chat.providerStatus[agent], let used = status.fiveHourUsed(at: now) {
            work.fiveHourUsed = used.rounded()
            work.fiveHourResetsAt = status.fiveHourResetsAt?.timeIntervalSince1970.rounded()
        }
        if let row = messages.last(where: { $0.status == .compaction }) {
            work.compaction = row.text
            work.compactionId = row.id.uuidString.lowercased()
        }
        return work.fitting()
    }
}
