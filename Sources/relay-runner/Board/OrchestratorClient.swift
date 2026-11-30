import Foundation

private struct ProgramDashboardResponse: Decodable {
    let summary: ProgramStatusResponse
    let backlog: ProgramStatusResponse
    let ready: ProgramStatusResponse
    let inProgress: ProgramStatusResponse
    let done: ProgramStatusResponse
    let awaitingMerge: ProgramStatusResponse

    var snapshot: ProgramDashboardSnapshot {
        ProgramDashboardSnapshot(
            summary: summary,
            backlogWork: backlog,
            readyWork: ready,
            inProgressWork: inProgress,
            doneWork: done,
            awaitingMerge: awaitingMerge
        )
    }

    private enum CodingKeys: String, CodingKey {
        case summary
        case backlog
        case ready
        case inProgress = "in_progress"
        case done
        case awaitingMerge = "awaiting_merge"
    }
}

private struct SpikeFollowupBatchResponse: Decodable {
    let batch: SpikeFollowupBatch
}

private struct ArtifactBoardClaimResponse: Decodable {
    let prefix: String
    let id: Int
}

private struct ArtifactBoardTicketResponse: Decodable {
    let markdownBase64: String

    private enum CodingKeys: String, CodingKey {
        case markdownBase64 = "markdown_base64"
    }
}

private final class BlockingHTTPResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<(Data, URLResponse), Error>?

    func set(_ value: Result<(Data, URLResponse), Error>) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Result<(Data, URLResponse), Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

struct SpikeFollowupBatch: Decodable, Equatable, Identifiable {
    let id: String
    let originRepoPath: String
    let originTicketID: String
    let originRunID: Int
    let proposals: [SpikeFollowupProposal]

    private enum CodingKeys: String, CodingKey {
        case id
        case originRepoPath = "origin_repo_path"
        case originTicketID = "origin_ticket_id"
        case originRunID = "origin_run_id"
        case proposals
    }
}

struct SpikeFollowupProposal: Decodable, Equatable, Identifiable {
    let id: String
    let state: String
    let draft: SpikeFollowupDraft
    let ticketID: String?
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case id, state, draft, error
        case ticketID = "ticket_id"
    }
}

struct SpikeFollowupDraft: Decodable, Equatable {
    let title: String
    let description: String
    let acceptanceCriteria: [String]
    let priority: String
    let dependsOn: [String]
    let workerModel: String
    let workerEffort: String
    let workerSizingRationale: String
    let workerProviderNotes: String
    let targetRepoPath: String

    private enum CodingKeys: String, CodingKey {
        case title, description, priority
        case acceptanceCriteria = "acceptance_criteria"
        case dependsOn = "depends_on"
        case workerModel = "worker_model"
        case workerEffort = "worker_effort"
        case workerSizingRationale = "worker_sizing_rationale"
        case workerProviderNotes = "worker_provider_notes"
        case targetRepoPath = "target_repo_path"
    }
}

/// Fire-and-forget HTTP client for triggering orchestrator dispatches from
/// the menu-bar app. Mirrors the port-discovery logic in the relay-orchestrator-mcp
/// target's HTTPClient — they live in separate Swift modules and can't share
/// code without restructuring the package.
///
/// The daemon writes its bound port to `/tmp/relay_orchestrator-<uid>.port` at startup.
/// We re-read on every request so a daemon restart on a different port doesn't
/// strand us. Failures are logged via NSLog; the board never blocks on them.
enum OrchestratorClient {

    private static let portFile = RelayRuntimePath.orchestratorPortFile
    private static let defaultPort = 7634
    private static let artifactReadTimeout: TimeInterval = 120
    private static let artifactMutationTimeout: TimeInterval = 600
    static let programDashboardRetryDelaysNanoseconds: [UInt64] = [
        150_000_000,
        300_000_000,
        600_000_000,
        1_000_000_000,
        1_500_000_000,
        2_000_000_000,
        2_000_000_000,
        2_000_000_000,
        3_000_000_000,
        3_000_000_000,
        5_000_000_000,
    ]

    /// Dispatch a ticket. Returns immediately; the request runs on URLSession's
    /// own queue. The daemon's `find_active` makes this idempotent — re-dispatching
    /// a ticket that's already running just returns `already_active: true`.
    static func dispatchTicket(
        ticketId: String,
        repoPath: String,
        source: String = "board-ready-transition",
        projectScopeToken: String? = nil
    ) {
        guard let req = dispatchRequest(
            ticketId: ticketId,
            repoPath: repoPath,
            source: source,
            port: readPort(),
            projectScopeToken: projectScopeToken
        ) else {
            NSLog("[orchestrator-client] could not build dispatch request for \(ticketId)")
            return
        }
        post(req, label: "dispatch \(ticketId)")
    }

    static func claimArtifactTicketID(
        repoPath: String,
        projectScopeToken: String?
    ) throws -> (prefix: String, id: Int) {
        let payload = artifactPayload(
            repoPath: repoPath,
            projectScopeToken: projectScopeToken
        )
        let data = try synchronousPost(
            path: "/v1/artifacts/tickets/claim-next-id",
            payload: payload
        )
        let response = try decode(ArtifactBoardClaimResponse.self, from: data)
        return (response.prefix, response.id)
    }

    static func writeArtifactTicket(
        repoPath: String,
        ticketID: String,
        markdown: String,
        projectScopeToken: String?
    ) throws -> String {
        var payload = artifactPayload(
            repoPath: repoPath,
            projectScopeToken: projectScopeToken
        )
        payload["ticket_id"] = ticketID
        payload["markdown_base64"] = Data(markdown.utf8).base64EncodedString()
        let data = try synchronousPost(
            path: "/v1/artifacts/tickets/write",
            payload: payload
        )
        let response = try decode(ArtifactBoardTicketResponse.self, from: data)
        guard let stored = Data(base64Encoded: response.markdownBase64),
              let value = String(data: stored, encoding: .utf8) else {
            throw OrchestratorClientError.decodeFailed("Artifact ticket bytes are not UTF-8.")
        }
        return value
    }

    static func deleteArtifactTicket(
        repoPath: String,
        ticketID: String,
        projectScopeToken: String?
    ) throws {
        var payload = artifactPayload(
            repoPath: repoPath,
            projectScopeToken: projectScopeToken
        )
        payload["ticket_id"] = ticketID
        _ = try synchronousPost(path: "/v1/artifacts/tickets/delete", payload: payload)
    }

    static func writeArtifactAttachment(
        repoPath: String,
        ticketID: String,
        filename: String,
        mimeType: String,
        content: Data,
        projectScopeToken: String?
    ) throws {
        var payload = artifactPayload(
            repoPath: repoPath,
            projectScopeToken: projectScopeToken
        )
        payload["ticket_id"] = ticketID
        payload["filename"] = filename
        payload["mime_type"] = mimeType
        payload["content_base64"] = content.base64EncodedString()
        _ = try synchronousPost(path: "/v1/artifacts/attachments/write", payload: payload)
    }

    static func projectNoteCreateRequest(
        _ noteRequest: RelayProjectNoteCreateRequest,
        repoPath: String,
        projectScopeToken: String?,
        port: Int
    ) -> URLRequest? {
        guard let values = encodedObject(noteRequest) else { return nil }
        var payload = artifactPayload(
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken
        )
        for (key, value) in values { payload[key] = value }
        return postRequest(
            path: "/v1/artifacts/notes/create",
            payload: payload,
            port: port,
            timeout: artifactMutationTimeout
        )
    }

    static func projectNoteUpdateRequest(
        _ checkpoint: RelayProjectNoteCheckpointRequest,
        repoPath: String,
        projectScopeToken: String?,
        port: Int
    ) -> URLRequest? {
        guard let values = encodedObject(checkpoint) else { return nil }
        var payload = artifactPayload(
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken
        )
        for (key, value) in values { payload[key] = value }
        return postRequest(
            path: "/v1/artifacts/notes/\(pathComponent(checkpoint.update.identity.noteID))/update",
            payload: payload,
            port: port,
            timeout: artifactMutationTimeout
        )
    }

    static func createProjectNote(
        _ noteRequest: RelayProjectNoteCreateRequest,
        repoPath: String,
        projectScopeToken: String?
    ) async throws -> RelayProjectNoteResponse {
        guard let request = projectNoteCreateRequest(
            noteRequest,
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await response(RelayProjectNoteResponse.self, for: request)
    }

    static func updateProjectNote(
        _ checkpoint: RelayProjectNoteCheckpointRequest,
        repoPath: String,
        projectScopeToken: String?
    ) async throws -> RelayProjectNoteResponse {
        guard let request = projectNoteUpdateRequest(
            checkpoint,
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await response(RelayProjectNoteResponse.self, for: request)
    }

    static func retryProjectNoteMetadata(
        _ noteID: String, repoPath: String, projectScopeToken: String?
    ) async throws -> RelayProjectNoteResponse {
        guard let request = artifactRequest(
            path: "/v1/artifacts/notes/\(pathComponent(noteID))/retry-metadata",
            repoPath: GlobalNoteStore.requestPath(repoPath), projectScopeToken: projectScopeToken, port: readPort()
        ) else { throw OrchestratorClientError.invalidRequest }
        return try await response(RelayProjectNoteResponse.self, for: request)
    }

    private struct NoteDeleteResponse: Decodable {
        let deleted: Bool
    }

    static func deleteProjectNote(
        _ noteID: String, artifactID: String, repoPath: String, projectScopeToken: String?
    ) async throws {
        guard let request = artifactRequest(
            path: "/v1/artifacts/notes/\(pathComponent(noteID))/delete",
            repoPath: GlobalNoteStore.requestPath(repoPath), projectScopeToken: projectScopeToken,
            values: ["artifact_id": artifactID, "request_id": UUID().uuidString], port: readPort()
        ) else { throw OrchestratorClientError.invalidRequest }
        _ = try await response(NoteDeleteResponse.self, for: request)
    }

    static func cancelProjectNote(
        _ identity: RelayProjectNoteIdentity, requestID: String,
        repoPath: String, projectScopeToken: String?
    ) async throws {
        guard let request = artifactRequest(
            path: "/v1/artifacts/notes/\(pathComponent(identity.noteID))/cancel",
            repoPath: GlobalNoteStore.requestPath(repoPath), projectScopeToken: projectScopeToken,
            values: ["artifact_id": identity.artifactID, "request_id": requestID], port: readPort()
        ) else { throw OrchestratorClientError.invalidRequest }
        _ = try await response(NoteDeleteResponse.self, for: request)
    }

    static func fetchProjectNotes(
        repoPath: String,
        projectScopeToken: String?,
        limit: Int = 50,
        after: String? = nil
    ) async throws -> RelayProjectNoteListResponse {
        var values = [URLQueryItem(name: "limit", value: String(limit))]
        if let after, !after.isEmpty {
            values.append(URLQueryItem(name: "after", value: after))
        }
        return try await artifactGet(
            RelayProjectNoteListResponse.self,
            path: "/v1/artifacts/notes",
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken,
            values: values
        )
    }

    static func fetchProjectNote(
        _ identity: String,
        repoPath: String,
        projectScopeToken: String?
    ) async throws -> RelayProjectNoteResponse {
        try await artifactGet(
            RelayProjectNoteResponse.self,
            path: "/v1/artifacts/notes/\(pathComponent(identity))",
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken
        )
    }

    struct NoteChatResponse: Decodable, Equatable {
        let reply: String
        let noteIDs: [String]

        private enum CodingKeys: String, CodingKey {
            case reply
            case noteIDs = "note_ids"
        }
    }

    /// RR-548's chat route allows the provider 120 seconds.
    private static let noteChatTimeout: TimeInterval = 150

    /// RR-549: the request for one chat question; `note` nil asks the whole library.
    static func noteChatRequest(
        note: String?,
        messages: [NoteChatMessage],
        repoPath: String,
        projectScopeToken: String?,
        port: Int
    ) -> URLRequest? {
        var payload = artifactPayload(
            repoPath: GlobalNoteStore.requestPath(repoPath),
            projectScopeToken: projectScopeToken
        )
        if let note { payload["note"] = note }
        payload["messages"] = messages.map { ["role": $0.role.rawValue, "text": $0.text] }
        return postRequest(
            path: "/v1/artifacts/notes/chat",
            payload: payload,
            port: port,
            timeout: noteChatTimeout
        )
    }

    static func chatAboutNotes(
        note: String?,
        messages: [NoteChatMessage],
        repoPath: String,
        projectScopeToken: String?
    ) async throws -> NoteChatResponse {
        guard let request = noteChatRequest(
            note: note,
            messages: messages,
            repoPath: repoPath,
            projectScopeToken: projectScopeToken,
            port: readPort()
        ) else { throw OrchestratorClientError.invalidRequest }
        return try await response(NoteChatResponse.self, for: request)
    }

    struct HistoryChatResponse: Decodable, Equatable {
        let reply: String
        let artifactIDs: [String]

        private enum CodingKeys: String, CodingKey {
            case reply
            case artifactIDs = "artifact_ids"
        }
    }

    /// RR-550: one Workspace History chat question; `artifactID` nil asks
    /// about the repository's whole history. The route reads tickets offline
    /// only, so the request carries no online or GitHub exposure flags.
    static func historyChatRequest(
        artifactID: String?,
        messages: [NoteChatMessage],
        repoPath: String,
        projectScopeToken: String?,
        port: Int
    ) -> URLRequest? {
        var payload = artifactPayload(repoPath: repoPath, projectScopeToken: projectScopeToken)
        if let artifactID { payload["artifact_id"] = artifactID }
        payload["messages"] = messages.map { ["role": $0.role.rawValue, "text": $0.text] }
        return postRequest(
            path: "/v1/artifacts/history/chat",
            payload: payload,
            port: port,
            timeout: noteChatTimeout
        )
    }

    static func chatAboutHistory(
        artifactID: String?,
        messages: [NoteChatMessage],
        repoPath: String,
        projectScopeToken: String?
    ) async throws -> HistoryChatResponse {
        guard let request = historyChatRequest(
            artifactID: artifactID,
            messages: messages,
            repoPath: repoPath,
            projectScopeToken: projectScopeToken,
            port: readPort()
        ) else { throw OrchestratorClientError.invalidRequest }
        return try await response(HistoryChatResponse.self, for: request)
    }

    static func artifactRequest(
        path: String,
        repoPath: String,
        projectScopeToken: String?,
        values: [String: Any] = [:],
        port: Int
    ) -> URLRequest? {
        var payload = artifactPayload(
            repoPath: path.hasPrefix("/v1/artifacts/notes") ? GlobalNoteStore.requestPath(repoPath) : repoPath,
            projectScopeToken: projectScopeToken
        )
        for (key, value) in values { payload[key] = value }
        return postRequest(path: path, payload: payload, port: port)
    }

    static func artifactGetRequest(
        path: String,
        repoPath: String,
        projectScopeToken: String?,
        values: [URLQueryItem] = [],
        port: Int
    ) -> URLRequest? {
        var query = [URLQueryItem(name: "repo_path", value: path.hasPrefix("/v1/artifacts/notes") ? GlobalNoteStore.requestPath(repoPath) : repoPath)]
        if let projectScopeToken, !projectScopeToken.isEmpty {
            query.append(URLQueryItem(name: "project_scope_token", value: projectScopeToken))
        }
        query.append(contentsOf: values)
        return getRequest(
            path: path,
            query: query,
            port: port,
            timeout: artifactReadTimeout
        )
    }

    static func artifactPostRequest(
        path: String,
        payload: [String: Any],
        port: Int
    ) -> URLRequest? {
        postRequest(
            path: path,
            payload: payload,
            port: port,
            timeout: artifactMutationTimeout
        )
    }

    static func fetchArtifactHistory(
        repoPath: String,
        query: String,
        projectScopeToken: String?
    ) async throws -> ArtifactHistorySearchResponse {
        try await artifactGet(
            ArtifactHistorySearchResponse.self,
            path: "/v1/artifacts/history/search",
            repoPath: repoPath,
            projectScopeToken: projectScopeToken,
            values: [URLQueryItem(name: "query", value: query)]
        )
    }

    static func fetchArtifactHistoryDetail(
        repoPath: String,
        artifactID: String,
        online: Bool,
        confirmGitHubExposure: Bool,
        projectScopeToken: String?
    ) async throws -> ArtifactHistoryDetailResponse {
        try await artifactGet(
            ArtifactHistoryDetailResponse.self,
            path: "/v1/artifacts/history/\(pathComponent(artifactID))",
            repoPath: repoPath,
            projectScopeToken: projectScopeToken,
            values: [
                URLQueryItem(name: "online", value: online ? "true" : "false"),
                URLQueryItem(
                    name: "confirm_github_exposure",
                    value: confirmGitHubExposure ? "true" : "false"
                ),
            ]
        )
    }

    static func fetchArtifactDependencySummary(
        repoPath: String,
        ticketID: String,
        projectScopeToken: String?
    ) async throws -> ArtifactDependencySummary {
        try await artifactGet(
            ArtifactDependencySummary.self,
            path: "/v1/artifacts/dependencies/\(pathComponent(ticketID))",
            repoPath: repoPath,
            projectScopeToken: projectScopeToken
        )
    }

    static func restoreArtifactHistory(
        repoPath: String,
        artifactID: String,
        reopen: Bool,
        online: Bool,
        confirmGitHubExposure: Bool,
        projectScopeToken: String?
    ) async throws -> ArtifactOperationResponse {
        var values: [String: Any] = [
            "artifact_id": artifactID,
            "request_id": UUID().uuidString,
            "online": online,
            "confirm_github_exposure": confirmGitHubExposure,
        ]
        if let projectScopeToken, !projectScopeToken.isEmpty {
            values["project_scope_token"] = projectScopeToken
        }
        values["repo_path"] = repoPath
        return try await artifactPost(
            ArtifactOperationResponse.self,
            path: "/v1/artifacts/history/\(pathComponent(artifactID))/\(reopen ? "reopen" : "restore")",
            payload: values
        )
    }

    /// Ask the daemon to scan the active repo and dispatch eligible queued tickets.
    /// This is intentionally repo-scoped and provider-neutral: the daemon still
    /// creates workers through the same dispatch path as board drag/save.
    static func sweepReadyTickets(
        repoPath: String,
        trigger: String,
        projectScopeToken: String? = nil
    ) {
        guard let req = readySweepRequest(
            repoPath: repoPath,
            trigger: trigger,
            port: readPort(),
            projectScopeToken: projectScopeToken
        ) else {
            NSLog("[orchestrator-client] could not build ready-sweep request for \(repoPath)")
            return
        }
        post(req, label: "ready-sweep")
    }

    /// Ask the daemon to scan every registered project and dispatch eligible
    /// queued tickets without opening each repo individually.
    static func sweepProgramReadyTickets(trigger: String) {
        guard let req = programReadySweepRequest(trigger: trigger, port: readPort()) else {
            NSLog("[orchestrator-client] could not build program ready-sweep request")
            return
        }
        post(req, label: "program-ready-sweep")
    }

    /// RR-508: run one daemon leftover cleanup pass now. Returns how many
    /// processes it stopped, or nil when the daemon was unreachable or failed.
    /// The pass can take a scan plus a 5-second grace period, so callers run
    /// it in the background.
    static func cleanLeftovers() async -> Int? {
        guard let request = cleanLeftoversRequest(port: readPort()) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let body = String(data: data, encoding: .utf8) ?? "(no body)"
                NSLog("[orchestrator-client] leftover cleanup HTTP \(status): \(body.prefix(200))")
                return nil
            }
            return stoppedLeftoverCount(from: data)
        } catch {
            NSLog("[orchestrator-client] leftover cleanup failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func cleanLeftoversRequest(port: Int) -> URLRequest? {
        postRequest(path: "/v1/maintenance/leftovers/clean", payload: [:], port: port, timeout: 60)
    }

    /// The `stopped` entries that were terminated or killed; `gone` and
    /// `survived` were not stopped by this pass.
    static func stoppedLeftoverCount(from data: Data) -> Int {
        struct Response: Decodable {
            struct Entry: Decodable { let outcome: String }
            let stopped: [Entry]?
        }
        let entries = (try? JSONDecoder().decode(Response.self, from: data))?.stopped ?? []
        return entries.filter { $0.outcome == "terminated" || $0.outcome == "killed" }.count
    }

    static func dispatchRequest(
        ticketId: String,
        repoPath: String,
        source: String,
        port: Int,
        projectScopeToken: String? = nil
    ) -> URLRequest? {
        var payload: [String: Any] = [
            "ticket_id": ticketId,
            "repo_path": repoPath,
            "source": source,
        ]
        if let projectScopeToken, !projectScopeToken.isEmpty {
            payload["project_scope_token"] = projectScopeToken
        }
        return postRequest(path: "/v1/runs", payload: payload, port: port)
    }

    static func readySweepRequest(
        repoPath: String,
        trigger: String,
        port: Int,
        projectScopeToken: String? = nil
    ) -> URLRequest? {
        var payload: [String: Any] = [
            "repo_path": repoPath,
            "trigger": trigger,
        ]
        if let projectScopeToken, !projectScopeToken.isEmpty {
            payload["project_scope_token"] = projectScopeToken
        }
        return postRequest(path: "/v1/ready-sweep", payload: payload, port: port)
    }

    static func programReadySweepRequest(trigger: String, port: Int) -> URLRequest? {
        postRequest(
            path: "/v1/program/ready-sweep",
            payload: ["trigger": trigger],
            port: port
        )
    }

    static func proposeSpikeFollowupsRequest(
        originRepoPath: String,
        originTicketID: String,
        originRunID: Int,
        port: Int
    ) -> URLRequest? {
        postRequest(
            path: "/v1/spikes/follow-ups/propose",
            payload: [
                "origin_repo_path": originRepoPath,
                "origin_ticket_id": originTicketID,
                "origin_run_id": originRunID,
            ],
            port: port
        )
    }

    static func reviewSpikeFollowupRequest(
        batchID: String,
        proposalID: String,
        decision: String,
        updates: [String: Any]? = nil,
        port: Int
    ) -> URLRequest? {
        var payload: [String: Any] = ["decision": decision]
        if let updates { payload["updates"] = updates }
        return postRequest(
            path: "/v1/spikes/follow-ups/\(batchID)/proposals/\(proposalID)/review",
            payload: payload,
            port: port
        )
    }

    static func proposeSpikeFollowups(
        originRepoPath: String,
        originTicketID: String,
        originRunID: Int
    ) async throws -> SpikeFollowupBatch {
        guard let request = proposeSpikeFollowupsRequest(
            originRepoPath: originRepoPath,
            originTicketID: originTicketID,
            originRunID: originRunID,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await followupBatch(for: request)
    }

    static func reviewSpikeFollowup(
        batchID: String,
        proposalID: String,
        decision: String,
        updates: [String: Any]? = nil
    ) async throws -> SpikeFollowupBatch {
        guard let request = reviewSpikeFollowupRequest(
            batchID: batchID,
            proposalID: proposalID,
            decision: decision,
            updates: updates,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await followupBatch(for: request)
    }

    private static func followupBatch(for request: URLRequest) async throws -> SpikeFollowupBatch {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OrchestratorClientError.badStatus(status, body)
        }
        do {
            return try JSONDecoder().decode(SpikeFollowupBatchResponse.self, from: data).batch
        } catch {
            throw OrchestratorClientError.decodeFailed(error.localizedDescription)
        }
    }

    /// `sweepsReadyTickets: false` is the refresh for a board write that just
    /// landed: the daemon skips its ready sweep, which its queue-drain monitor
    /// runs for every project every 5 s anyway (RR-471).
    static func fetchProgramDashboard(
        limit: Int = 0,
        repoPaths: [String] = [],
        sweepsReadyTickets: Bool = true
    ) async throws -> ProgramDashboardSnapshot {
        try await fetchProgramDashboardEnsuringDaemon(
            fetchDashboard: {
                try await fetchProgramDashboardRefreshingStaleDaemon(
                    limit: limit,
                    fetchDashboard: { limit in
                        try await fetchProgramDashboardSnapshot(
                            limit: limit,
                            trigger: "program-board-refresh",
                            repoPaths: repoPaths,
                            sweepsReadyTickets: sweepsReadyTickets
                        )
                    },
                    refreshDaemon: {
                        await restartOrchestratorDaemonIfIdle()
                    }
                )
            },
            ensureDaemon: {
                await ensureOrchestratorDaemonInstalled()
            }
        )
    }

    static func fetchProgramDashboardEnsuringDaemon(
        retryDelaysNanoseconds: [UInt64] = programDashboardRetryDelaysNanoseconds,
        fetchDashboard: @escaping () async throws -> ProgramDashboardSnapshot,
        ensureDaemon: @escaping () async -> OrchestratorDaemonEnsureResult,
        sleep: @escaping (UInt64) async throws -> Void = { delay in
            try await Task.sleep(nanoseconds: delay)
        }
    ) async throws -> ProgramDashboardSnapshot {
        var didEnsureDaemon = false
        return try await fetchProgramDashboardRetryingTransientFailure(
            retryDelaysNanoseconds: retryDelaysNanoseconds,
            fetchDashboard: {
                do {
                    return try await fetchDashboard()
                } catch {
                    guard isTransientDaemonConnectionError(error), !didEnsureDaemon else {
                        throw error
                    }
                }

                try Task.checkCancellation()
                didEnsureDaemon = true
                switch await ensureDaemon() {
                case .ready:
                    try Task.checkCancellation()
                    return try await fetchDashboard()
                case .failed(let message):
                    throw OrchestratorClientError.daemonRefreshFailed(message)
                }
            },
            sleep: sleep
        )
    }

    static func fetchProgramDashboardRetryingTransientFailure(
        retryDelaysNanoseconds: [UInt64] = programDashboardRetryDelaysNanoseconds,
        fetchDashboard: @escaping () async throws -> ProgramDashboardSnapshot,
        sleep: @escaping (UInt64) async throws -> Void = { delay in
            try await Task.sleep(nanoseconds: delay)
        }
    ) async throws -> ProgramDashboardSnapshot {
        var retryDelays = retryDelaysNanoseconds.makeIterator()
        while true {
            try Task.checkCancellation()
            do {
                return try await fetchDashboard()
            } catch {
                let serviceIsBusy = (error as? OrchestratorClientError)?.isRetryableServiceUnavailable == true
                guard isTransientDaemonConnectionError(error) || serviceIsBusy,
                      let retryDelay = retryDelays.next() else {
                    throw error
                }
                try Task.checkCancellation()
                try await sleep(retryDelay)
                try Task.checkCancellation()
            }
        }
    }

    static func isTransientDaemonConnectionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: nsError.code) {
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .timedOut:
            return true
        default:
            return false
        }
    }

    static func fetchProgramDashboardSnapshot(
        limit: Int = 0,
        trigger: String = "program-board-refresh",
        repoPaths: [String] = [],
        sweepsReadyTickets: Bool = true
    ) async throws -> ProgramDashboardSnapshot {
        guard let req = programDashboardRequest(
            limit: limit,
            trigger: trigger,
            repoPaths: repoPaths,
            sweepsReadyTickets: sweepsReadyTickets,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OrchestratorClientError.badStatus(status, body)
        }
        do {
            return try JSONDecoder().decode(ProgramDashboardResponse.self, from: data).snapshot
        } catch {
            throw OrchestratorClientError.decodeFailed(error.localizedDescription)
        }
    }

    static func fetchProgramDashboardRefreshingStaleDaemon(
        limit: Int = 0,
        fetchDashboard: @escaping (_ limit: Int) async throws -> ProgramDashboardSnapshot,
        refreshDaemon: @escaping () async -> OrchestratorDaemonRefreshResult
    ) async throws -> ProgramDashboardSnapshot {
        do {
            return try await fetchDashboard(limit)
        } catch {
            guard shouldRefreshDaemon(for: error) else { throw error }
            switch await refreshDaemon() {
            case .restarted:
                do {
                    return try await fetchDashboard(limit)
                } catch {
                    if shouldRefreshDaemon(for: error) {
                        throw OrchestratorClientError.daemonRefreshFailed(
                            "Relay Runner restarted the orchestrator, but it still reports an older Program Workspace schema."
                        )
                    }
                    throw error
                }
            case .deferredActiveRuns:
                throw OrchestratorClientError.daemonRefreshDeferred
            case .notInstalled:
                throw OrchestratorClientError.daemonRefreshFailed(
                    "Relay Runner could not find the installed orchestrator launch agent."
                )
            case .failed(let message):
                throw OrchestratorClientError.daemonRefreshFailed(message)
            }
        }
    }

    static func fetchProgramDashboardRefreshingStaleDaemon(
        limit: Int = 0,
        fetch: @escaping (_ query: String, _ limit: Int) async throws -> ProgramStatusResponse,
        refreshDaemon: @escaping () async -> OrchestratorDaemonRefreshResult
    ) async throws -> ProgramDashboardSnapshot {
        return try await fetchProgramDashboardRefreshingStaleDaemon(
            limit: limit,
            fetchDashboard: { limit in
                try await buildProgramDashboard(limit: limit, fetch: fetch)
            },
            refreshDaemon: refreshDaemon
        )
    }

    static func fetchProgramStatusOverlay(limit: Int = 6) async throws -> ProgramStatusOverlayMessage {
        try await buildProgramStatusOverlay(limit: limit) { query, limit in
            try await fetchProgramStatus(query: query, limit: limit)
        }
    }

    static func refreshBundledOrchestratorDaemonIfIdle() async -> OrchestratorDaemonRefreshResult {
        guard orchestratorDaemonInstalled() else {
            return .notInstalled
        }
        return await restartOrchestratorDaemonIfIdle()
    }

    static func buildProgramDashboard(
        limit: Int = 0,
        fetch: @escaping (_ query: String, _ limit: Int) async throws -> ProgramStatusResponse
    ) async throws -> ProgramDashboardSnapshot {
        async let summary = fetch("summary", limit)
        async let backlog = fetch("backlog_lane", limit)
        async let ready = fetch("ready_lane", limit)
        async let inProgress = fetch("in_progress_lane", limit)
        async let done = fetch("done_lane", limit)
        async let awaitingMerge = fetch("awaiting_merge", limit)
        let summaryResponse = try await summary
        return try await ProgramDashboardSnapshot(
            summary: summaryResponse,
            backlogWork: backlog,
            readyWork: ready,
            inProgressWork: inProgress,
            doneWork: done,
            awaitingMerge: awaitingMerge
        )
    }

    static func buildProgramStatusOverlay(
        limit: Int = 6,
        fetch: @escaping (_ query: String, _ limit: Int) async throws -> ProgramStatusResponse
    ) async throws -> ProgramStatusOverlayMessage {
        async let active = fetch("in_progress_lane", limit)
        async let awaitingMerge = fetch("awaiting_merge", limit)
        return try await ProgramStatusOverlayFormatter.message(
            active: active,
            awaitingMerge: awaitingMerge
        )
    }

    static func fetchProgramStatus(query: String, limit: Int = 20) async throws -> ProgramStatusResponse {
        guard let req = programStatusRequest(query: query, limit: limit, port: readPort()) else {
            throw OrchestratorClientError.invalidRequest
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OrchestratorClientError.badStatus(status, body)
        }
        do {
            return try JSONDecoder().decode(ProgramStatusResponse.self, from: data)
        } catch {
            throw OrchestratorClientError.decodeFailed(error.localizedDescription)
        }
    }

    static func programStatusRequest(query: String, limit: Int, port: Int) -> URLRequest? {
        getRequest(
            path: "/v1/program/status",
            query: [
                URLQueryItem(name: "query", value: query),
                URLQueryItem(name: "limit", value: "\(limit)"),
            ],
            port: port
        )
    }

    static func programDashboardRequest(
        limit: Int,
        trigger: String,
        repoPaths: [String] = [],
        sweepsReadyTickets: Bool = true,
        port: Int
    ) -> URLRequest? {
        getRequest(
            path: "/v1/program/dashboard",
            query: [
                URLQueryItem(name: "limit", value: "\(limit)"),
                URLQueryItem(name: "trigger", value: trigger),
            ] + (sweepsReadyTickets ? [] : [URLQueryItem(name: "sweep", value: "0")])
                + repoPaths.map { URLQueryItem(name: "repo_path", value: $0) },
            port: port,
            timeout: artifactReadTimeout
        )
    }

    private static func artifactPayload(
        repoPath: String,
        projectScopeToken: String?
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "repo_path": repoPath,
            "request_id": UUID().uuidString,
        ]
        if let projectScopeToken, !projectScopeToken.isEmpty {
            payload["project_scope_token"] = projectScopeToken
        }
        return payload
    }

    private static func encodedObject<Value: Encodable>(_ value: Value) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let payload = object as? [String: Any] else {
            return nil
        }
        return payload
    }

    private static func synchronousPost(
        path: String,
        payload: [String: Any],
        timeout: TimeInterval = 15
    ) throws -> Data {
        guard let request = artifactPostRequest(
            path: path,
            payload: payload,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        let result = BlockingHTTPResult()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result.set(.failure(error))
            } else if let data, let response {
                result.set(.success((data, response)))
            } else {
                result.set(.failure(OrchestratorClientError.decodeFailed("Empty daemon response.")))
            }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            throw OrchestratorClientError.timedOut
        }
        guard let outcome = result.get() else {
            throw OrchestratorClientError.decodeFailed("Missing daemon response.")
        }
        let (data, response) = try outcome.get()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OrchestratorClientError.badStatus(status, body)
        }
        return data
    }

    private static func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data
    ) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw OrchestratorClientError.decodeFailed(error.localizedDescription)
        }
    }

    private static func artifactGet<Value: Decodable>(
        _ type: Value.Type,
        path: String,
        repoPath: String,
        projectScopeToken: String?,
        values: [URLQueryItem] = []
    ) async throws -> Value {
        guard let request = artifactGetRequest(
            path: path,
            repoPath: repoPath,
            projectScopeToken: projectScopeToken,
            values: values,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await response(type, for: request)
    }

    private static func artifactPost<Value: Decodable>(
        _ type: Value.Type,
        path: String,
        payload: [String: Any]
    ) async throws -> Value {
        guard let request = artifactPostRequest(
            path: path,
            payload: payload,
            port: readPort()
        ) else {
            throw OrchestratorClientError.invalidRequest
        }
        return try await response(type, for: request)
    }

    private static func response<Value: Decodable>(
        _ type: Value.Type,
        for request: URLRequest
    ) async throws -> Value {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw OrchestratorClientError.badStatus(status, body)
        }
        return try decode(type, from: data)
    }

    private static func pathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }

    private static func postRequest(
        path: String,
        payload: [String: Any],
        port: Int,
        timeout: TimeInterval = 10
    ) -> URLRequest? {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)"),
              let body = try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        return req
    }

    private static func getRequest(
        path: String,
        query: [URLQueryItem],
        port: Int,
        timeout: TimeInterval = 10
    ) -> URLRequest? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = port
        components.path = path
        components.queryItems = query
        guard let url = components.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        return req
    }

    private static func post(_ req: URLRequest, label: String) {
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error {
                NSLog("[orchestrator-client] \(label) failed: \(error.localizedDescription)")
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status >= 400 {
                let msg = data.flatMap { String(data: $0, encoding: .utf8) } ?? "(no body)"
                NSLog("[orchestrator-client] \(label) HTTP \(status): \(msg.prefix(200))")
            }
        }.resume()
    }

    private static func shouldRefreshDaemon(for error: Error) -> Bool {
        guard let clientError = error as? OrchestratorClientError,
              case OrchestratorClientError.badStatus(let status, let body) = clientError else { return false }
        let lower = body.lowercased()
        if status == 404 {
            return lower.contains("/v1/program/dashboard")
                || lower.contains("program/dashboard")
        }
        guard status == 400 else { return false }
        guard lower.contains("unknown program status query") else { return false }
        return lower.contains("backlog_lane")
            || lower.contains("ready_lane")
            || lower.contains("in_progress_lane")
            || lower.contains("done_lane")
    }

    private static func restartOrchestratorDaemonIfIdle() async -> OrchestratorDaemonRefreshResult {
        await Task.detached {
            let script = relayOrchestratorScript()
            guard FileManager.default.isExecutableFile(atPath: script.path) else {
                return .failed("Relay Runner could not find the bundled relay-orchestrator launcher.")
            }

            let proc = Process()
            proc.executableURL = script
            proc.arguments = ["--restart-if-idle"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                return .failed("Relay Runner could not restart the orchestrator: \(error.localizedDescription)")
            }

            switch proc.terminationStatus {
            case 0:
                return .restarted
            case 75:
                return .deferredActiveRuns
            default:
                return .failed(
                    "relay-orchestrator --restart-if-idle failed with exit code \(proc.terminationStatus)."
                )
            }
        }.value
    }

    /// RR-566: the launcher mode the Workspace runs when the daemon's
    /// LaunchAgent has gone. It reinstalls only that service, with no
    /// downloads or provider setup; first-run setup stays with onboarding.
    static let launchAgentRepairArguments = ["--install-service"]

    static let serviceStartFailureMessage =
        "Relay's task board couldn't start because its background service couldn't be started."

    private static func ensureOrchestratorDaemonInstalled() async -> OrchestratorDaemonEnsureResult {
        guard !orchestratorLaunchAgentInstalled() else { return .ready }

        return await Task.detached {
            let script = relayOrchestratorScript()
            guard FileManager.default.isExecutableFile(atPath: script.path) else {
                return .failed(serviceStartFailureMessage)
            }

            let proc = Process()
            proc.executableURL = script
            proc.arguments = launchAgentRepairArguments
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                return .failed(serviceStartFailureMessage)
            }

            // 75: installed, with the restart deferred for running workers.
            guard proc.terminationStatus == 0 || proc.terminationStatus == 75 else {
                return .failed(serviceStartFailureMessage)
            }
            return .ready
        }.value
    }

    private static func relayOrchestratorScript() -> URL {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/SharedSupport/scripts/relay-orchestrator")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/relay-orchestrator")
    }

    private static func orchestratorDaemonInstalled() -> Bool {
        if FileManager.default.fileExists(atPath: portFile) {
            return true
        }
        return orchestratorLaunchAgentInstalled()
    }

    private static func orchestratorLaunchAgentInstalled() -> Bool {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.relay.orchestrator.plist")
        return FileManager.default.fileExists(atPath: plist.path)
    }

    /// RR-525: the other agents' presence, for a starting session's
    /// instructions. Empty when the daemon does not answer within `timeout`,
    /// so a session never waits long to start.
    static func agentPresenceStartupText(excludingAgent agent: String, timeout: TimeInterval = 1) -> String {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = readPort()
        components.path = "/v1/agent-presence"
        components.queryItems = [URLQueryItem(name: "exclude_agent", value: agent)]
        guard let url = components.url else { return "" }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let result = BlockingHTTPResult()
        let semaphore = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result.set(.failure(error))
            } else if let data, let response {
                result.set(.success((data, response)))
            }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + timeout) == .success,
              case .success(let (data, response))? = result.get(),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = object["startup_text"] as? String else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// RR-535: the daemon's `GET /v1/agent-presence` body, which names the
    /// tickets each running agent wrote or dispatched. Throws on a connection
    /// failure or a non-200 answer.
    static func fetchAgentPresence() async throws -> Data {
        guard let request = getRequest(path: "/v1/agent-presence", query: [], port: readPort(), timeout: 5) else {
            throw OrchestratorClientError.invalidRequest
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw OrchestratorClientError.badStatus(status, "") }
        return data
    }

    private static func readPort() -> Int {
        if let raw = try? String(contentsOfFile: portFile, encoding: .utf8),
           let port = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           port > 0 {
            return port
        }
        return defaultPort
    }
}

enum OrchestratorDaemonRefreshResult: Equatable {
    case restarted
    case deferredActiveRuns
    case notInstalled
    case failed(String)
}

enum OrchestratorDaemonEnsureResult: Equatable {
    case ready
    case failed(String)
}

enum OrchestratorClientError: Error, LocalizedError, Equatable {
    case invalidRequest
    case badStatus(Int, String)
    case decodeFailed(String)
    case timedOut
    case daemonRefreshDeferred
    case daemonRefreshFailed(String)

    var isRetryableServiceUnavailable: Bool {
        guard case .badStatus(503, let body) = self else { return false }
        struct ServiceError: Decodable {
            let retryable: Bool
        }
        return (try? JSONDecoder().decode(ServiceError.self, from: Data(body.utf8)))?.retryable == true
    }

    var isStaleProjectScope: Bool {
        guard case .badStatus(422, let body) = self,
              let data = body.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return payload["error"] as? String == "confirmed project scope token is stale"
    }

    /// The daemon's own `error` text when a failed response carries its JSON
    /// error envelope, so the UI can show the cause instead of a status code.
    var daemonErrorMessage: String? {
        guard case .badStatus(_, let body) = self,
              let data = body.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = payload["error"] as? String
        else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var errorDescription: String? {
        switch self {
        case .invalidRequest:
            return "Could not build orchestrator request."
        case .badStatus(let status, let body):
            let detail = body.isEmpty ? "No response body." : body
            return "Orchestrator returned HTTP \(status). \(detail)"
        case .decodeFailed(let message):
            return "Could not decode orchestrator response: \(message)"
        case .timedOut:
            return "The local artifact writer did not respond before the board save timed out."
        case .daemonRefreshDeferred:
            return (
                "Relay Runner needs to restart the orchestrator to load the bundled Program Workspace schema, "
                + "but active workers are running. Refresh again after those workers finish."
            )
        case .daemonRefreshFailed(let message):
            return message.isEmpty
                ? "Relay Runner could not restart the orchestrator."
                : message
        }
    }
}
