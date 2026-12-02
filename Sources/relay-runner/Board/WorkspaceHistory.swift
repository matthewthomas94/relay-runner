import Foundation
import Observation

struct ArtifactHistorySearchResponse: Decodable, Equatable {
    let history: [ArtifactHistoryCard]
    let recovery: String?
}

struct ArtifactHistoryCard: Decodable, Equatable, Identifiable {
    let artifactID: String
    let ticketID: String
    let title: String
    let status: String
    let activityAt: String
    let state: String
    let attachmentCount: Int
    let attachmentBytes: Int

    var id: String { artifactID }

    private enum CodingKeys: String, CodingKey {
        case title, status, state
        case artifactID = "artifact_id"
        case ticketID = "ticket_id"
        case activityAt = "activity_at"
        case attachmentCount = "attachment_count"
        case attachmentBytes = "attachment_bytes"
    }
}

struct ArtifactHistoryDetailResponse: Decodable, Equatable {
    let availability: String
    let card: ArtifactHistoryDetailCard?
    let markdownBase64: String?
    let attachments: [ArtifactHistoryAttachment]
    let recovery: String?
    let materialized: Bool

    var markdown: String? {
        guard let markdownBase64,
              let data = Data(base64Encoded: markdownBase64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private enum CodingKeys: String, CodingKey {
        case availability, card, attachments, recovery, materialized
        case markdownBase64 = "markdown_base64"
    }
}

struct ArtifactHistoryDetailCard: Decodable, Equatable {
    let artifactID: String
    let ticketID: String
    let title: String
    let status: String
    let state: String
    let activityAt: String

    private enum CodingKeys: String, CodingKey {
        case title, status, state
        case artifactID = "artifact_id"
        case ticketID = "ticket_id"
        case activityAt = "activity_at"
    }
}

struct ArtifactHistoryAttachment: Decodable, Equatable, Identifiable {
    let path: String?
    let filename: String?
    let mimeType: String?
    let size: Int?

    var id: String { path ?? filename ?? "attachment-\(mimeType ?? "unknown")-\(size ?? 0)" }
    var displayName: String { filename ?? path ?? "Attachment" }

    private enum CodingKeys: String, CodingKey {
        case path, filename, size
        case mimeType = "mime_type"
    }
}

struct ArtifactDependencySummary: Decodable, Equatable {
    let ticketID: String
    let satisfied: Bool
    let dependencies: [ArtifactDependencyItem]

    private enum CodingKeys: String, CodingKey {
        case satisfied, dependencies
        case ticketID = "ticket_id"
    }
}

struct ArtifactDependencyItem: Decodable, Equatable, Identifiable {
    let ticketID: String
    let satisfied: Bool
    let availability: String
    let recovery: String?

    var id: String { ticketID }

    private enum CodingKeys: String, CodingKey {
        case satisfied, availability, recovery
        case ticketID = "ticket_id"
    }
}

struct ArtifactOperationResponse: Decodable, Equatable {
    let state: String
    let ticketIDs: [String]
    let warnings: [String]?
    let recovery: String?

    private enum CodingKeys: String, CodingKey {
        case state, warnings, recovery
        case ticketIDs = "ticket_ids"
    }
}

struct WorkspaceHistoryBadge: Equatable {
    let label: String
    let isWarning: Bool

    static func resolve(state: String, availability: String? = nil) -> WorkspaceHistoryBadge {
        switch availability?.lowercased() {
        case "needs_network":
            return WorkspaceHistoryBadge(label: "Needs Network", isWarning: true)
        case "tampered":
            return WorkspaceHistoryBadge(label: "Tampered", isWarning: true)
        case "not_found":
            return WorkspaceHistoryBadge(label: "Missing", isWarning: true)
        default:
            break
        }
        switch state.lowercased() {
        case "materialized_recent":
            return WorkspaceHistoryBadge(label: "Materialized", isWarning: false)
        case "materialized_exempt":
            return WorkspaceHistoryBadge(label: "Temporary Safety Overage", isWarning: true)
        case "archive_pending_sync", "restore_pending_sync":
            return WorkspaceHistoryBadge(label: "Local Archive Only", isWarning: true)
        case "archived", "deleted_tombstone":
            return WorkspaceHistoryBadge(
                label: "GitHub-backed • Locally Reachable Through Git",
                isWarning: false
            )
        case "restore_pending_fetch":
            return WorkspaceHistoryBadge(label: "Needs Network", isWarning: true)
        case "conflict":
            return WorkspaceHistoryBadge(label: "Tampered", isWarning: true)
        default:
            return WorkspaceHistoryBadge(label: "Archive State Unavailable", isWarning: true)
        }
    }
}

/// RR-550: what a Workspace History chat asks about — one repository's
/// whole history (`artifactID` nil), or one of its historical tickets.
struct WorkspaceHistoryChatScope: Hashable {
    let repoPath: String
    let artifactID: String?
}

/// One in-memory conversation per repository and per historical ticket.
typealias WorkspaceHistoryChatModel = ChatThreadModel<WorkspaceHistoryChatScope>

@Observable
final class WorkspaceHistoryViewModel {
    let repoPath: String
    let projectName: String
    let projectScopeToken: String?
    var query = ""
    /// The query the shown cards answer; the field can change before the next search.
    private(set) var searchedQuery = ""
    var cards: [ArtifactHistoryCard] = []
    var selectedCard: ArtifactHistoryCard?
    var detail: ArtifactHistoryDetailResponse?
    var dependencies: ArtifactDependencySummary?
    /// RR-595: the open ticket shown in the ticket modal by View ticket.
    var viewedTicket: ProgramTicketDetail?
    var isLoading = false
    /// False until the first history fetch finishes, so History shows a
    /// skeleton rather than an empty list while it loads.
    var historyLoaded = false
    /// The skeleton stays at least this long on the first load, so a fast
    /// fetch settles into the list once rather than flashing past it.
    static let minimumSkeletonDuration: TimeInterval = 0.6
    var errorMessage: String?
    /// Shown inside the open ticket, as the Notes detail shows its errors.
    var detailErrorMessage: String?
    var notice: String?

    init(repoPath: String, projectName: String, projectScopeToken: String?) {
        self.repoPath = repoPath
        self.projectName = projectName
        self.projectScopeToken = projectScopeToken
    }

    /// RR-550: the conversation History shows — the open ticket's, or this
    /// repository's when no ticket is open.
    var chatScope: WorkspaceHistoryChatScope {
        WorkspaceHistoryChatScope(repoPath: repoPath, artifactID: selectedCard?.artifactID)
    }

    /// RR-595: View ticket. Does nothing until the ticket's text has loaded.
    func viewTicket() {
        viewedTicket = ticketDetail
    }

    /// RR-595: the open ticket as the board's ticket modal shows it. Nil
    /// until its verified text has loaded on this Mac.
    var ticketDetail: ProgramTicketDetail? {
        guard let card = selectedCard, let markdown = detail?.markdown else { return nil }
        return ProgramTicketDetail.archived(
            markdown: markdown,
            ticketID: card.ticketID,
            projectName: projectName,
            projectPath: repoPath,
            waitingOn: dependencies?.dependencies.filter { !$0.satisfied }.map(\.ticketID) ?? []
        )
    }

    /// `quiet` refreshes a list already showing without dimming it, as
    /// returning to the History tab does.
    func refresh(quiet: Bool = false) async {
        let dims = !(quiet && historyLoaded)
        if dims { isLoading = true }
        errorMessage = nil
        let submitted = query
        let skeletonShownAt = historyLoaded ? nil : Date()
        do {
            let response = try await OrchestratorClient.fetchArtifactHistory(
                repoPath: repoPath,
                query: submitted,
                projectScopeToken: projectScopeToken
            )
            cards = response.history
            searchedQuery = submitted.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            errorMessage = Self.message(for: error)
        }
        if let skeletonShownAt {
            let remaining = Self.minimumSkeletonDuration - Date().timeIntervalSince(skeletonShownAt)
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }
        historyLoaded = true
        if dims { isLoading = false }
    }

    func search() async {
        await refresh()
    }

    /// An empty list's line: only a search can fail to match. An empty
    /// query lists the whole archive, so nothing there means none yet.
    var emptyMessage: String {
        searchedQuery.isEmpty ? "No archived tickets yet." : "No archived tickets match this search."
    }

    /// Clearing the field lists the whole archive again, as a search for nothing would.
    func queryChanged() async {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !searchedQuery.isEmpty else { return }
        await refresh()
    }

    /// Closes the open ticket, as the Notes detail's close button does.
    func close() {
        selectedCard = nil
        detail = nil
        dependencies = nil
        viewedTicket = nil
        detailErrorMessage = nil
    }

    func select(_ card: ArtifactHistoryCard, online: Bool = false) async {
        selectedCard = card
        detail = nil
        dependencies = nil
        viewedTicket = nil
        isLoading = true
        detailErrorMessage = nil
        do {
            async let fetchedDetail = OrchestratorClient.fetchArtifactHistoryDetail(
                repoPath: repoPath,
                artifactID: card.artifactID,
                online: online,
                confirmGitHubExposure: false,
                projectScopeToken: projectScopeToken
            )
            async let fetchedDependencies = OrchestratorClient.fetchArtifactDependencySummary(
                repoPath: repoPath,
                ticketID: card.ticketID,
                projectScopeToken: projectScopeToken
            )
            let values = try await (fetchedDetail, fetchedDependencies)
            // A slower reply for a ticket the user has since left is dropped.
            guard selectedCard?.id == card.id else { return }
            detail = values.0
            dependencies = values.1
        } catch {
            guard selectedCard?.id == card.id else { return }
            detailErrorMessage = Self.message(for: error)
        }
        isLoading = false
    }

    func restore(reopen: Bool) async {
        guard let card = selectedCard else { return }
        isLoading = true
        detailErrorMessage = nil
        do {
            let result = try await OrchestratorClient.restoreArtifactHistory(
                repoPath: repoPath,
                artifactID: card.artifactID,
                reopen: reopen,
                online: detail?.availability == "needs_network",
                confirmGitHubExposure: false,
                projectScopeToken: projectScopeToken
            )
            notice = reopen
                ? "\(card.ticketID) reopened in Backlog and joined the uncapped unfinished set."
                : "\(card.ticketID) detail was explicitly restored."
            if let recovery = result.recovery, !recovery.isEmpty { notice = recovery }
            selectedCard = nil
            detail = nil
            dependencies = nil
            viewedTicket = nil
            await refresh()
        } catch {
            detailErrorMessage = Self.message(for: error)
        }
        isLoading = false
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
