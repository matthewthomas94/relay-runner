import RelayRemoteProtocol

/// What the phone's session controls show (RR-456): the project picker, Start
/// and Stop, derived from the channel and the Mac's latest `session_state`.
public struct MacSessionStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// SSH did not get through: asleep, offline or Remote Login off.
        case unreachable
        case connecting
        /// The Mac answered, but Relay Runner is not running there.
        case appNotRunning
        case noSession
        case starting
        /// Attached to the session's voice bridge, or about to attach.
        case ready
        case failed
    }

    public let phase: Phase
    public let projectName: String?
    /// Why the last command was refused or the session failed.
    public let error: String?
    /// The Mac's registered projects, kept from the last list it sent.
    public let projects: [ProjectSummary]
    /// RR-523: the Mac's active agent and its running agents, by slug, while
    /// a session runs.
    public let activeAgent: String?
    public let runningAgents: [String]
    /// RR-532: every agent's state, in table order, while the Mac is reached
    /// and reports it; empty otherwise.
    public let agents: [AgentStatus]
    /// RR-555: unreachable because no address answered (`RemoteFailure.unreachable`),
    /// the case Tailscale fixes away from home.
    public let noRoute: Bool

    public init(connection: RemoteSession.State, appUnavailable: Bool, mac: SessionState?, error: String?,
                lastDisconnect: String? = nil) {
        projects = mac?.projects ?? []
        agents = connection == .connected || connection == .connectedToApp ? mac?.agents ?? [] : []
        let running = mac?.session == .ready || mac?.session == .starting
        activeAgent = running ? mac?.activeAgent : nil
        runningAgents = running ? mac?.runningAgents ?? [] : []
        self.error = error
        let macPhase = mac?.session
        let macProject = mac?.projectName
        switch connection {
        case .connected:
            phase = .ready
            projectName = macPhase == .ready || macPhase == .starting ? macProject : nil
        case .connectedToApp:
            switch macPhase ?? .noSession {
            case .noSession: phase = .noSession
            case .starting: phase = .starting
            case .ready: phase = .ready
            case .failed: phase = .failed
            }
            projectName = macPhase == .noSession ? nil : macProject
        case .connecting, .idle, .waiting, .failed:
            if appUnavailable {
                phase = .appNotRunning
            } else if connection == .connecting {
                phase = .connecting
            } else {
                phase = .unreachable
            }
            projectName = nil
        }
        noRoute = phase == .unreachable && lastDisconnect == RemoteFailure.unreachable.code
    }

    @MainActor
    public init(_ session: RemoteSession) {
        self.init(connection: session.state, appUnavailable: session.appUnavailable, mac: session.macSession,
                  error: session.sessionError, lastDisconnect: session.lastDisconnect)
    }

    /// Start needs Relay Runner and no session, and a project that can start.
    public func canStart(chosen: String?) -> Bool {
        (phase == .noSession || phase == .failed) && startProject(chosen: chosen) != nil
    }

    /// RR-532: one agent's state by slug, when the Mac reports it.
    public func agent(_ slug: String) -> AgentStatus? {
        agents.first { $0.agent == slug }
    }

    /// Stop ends a session that is starting or running.
    public var canStop: Bool { phase == .starting || phase == .ready }

    /// The project Start uses: the chosen one while it is listed and
    /// available, otherwise the first available one.
    public func startProject(chosen: String?) -> String? {
        let available = projects.filter(\.isAvailable)
        if let chosen, available.contains(where: { $0.projectId == chosen }) { return chosen }
        return available.first?.projectId
    }
}
