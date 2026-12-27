import AppKit
import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum ProgramBoardProjectPath {
    static func normalized(_ path: String) -> String {
        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let resolvedPath = realpath(standardizedPath, nil) else {
            return standardizedPath
        }
        defer { free(resolvedPath) }
        return String(cString: resolvedPath)
    }

    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    static func matches(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return matches(lhs, rhs)
    }

    static func contains(_ paths: [String], _ path: String?) -> Bool {
        guard let path else { return false }
        return paths.contains { matches($0, path) }
    }

    /// The preinstalled app-owned project; it always leads the Projects panel.
    static func isGeneralTasks(_ path: String?) -> Bool {
        guard let path else { return false }
        return URL(fileURLWithPath: normalized(path)).lastPathComponent == "general-tasks"
    }

    static func deduplicated(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.compactMap { path in
            let normalizedPath = normalized(path)
            return seen.insert(normalizedPath).inserted ? path : nil
        }
    }
}

enum ProgramProjectRowFilter {
    /// Rows matching the query by name or path, with the general project first.
    static func visibleProjects(_ projects: [ProgramStatusItem], query: String) -> [ProgramStatusItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? projects : projects.filter { item in
            [item.project?.name, item.project?.path].contains {
                $0?.localizedStandardContains(query) == true
            }
        }
        let general = matching.filter { ProgramBoardProjectPath.isGeneralTasks($0.project?.path) }
        return general + matching.filter { !ProgramBoardProjectPath.isGeneralTasks($0.project?.path) }
    }
}

struct ProgramDashboardSnapshot: Equatable {
    let summary: ProgramStatusResponse
    let backlogWork: ProgramStatusResponse
    let readyWork: ProgramStatusResponse
    let inProgressWork: ProgramStatusResponse
    let doneWork: ProgramStatusResponse
    let awaitingMerge: ProgramStatusResponse

    init(
        summary: ProgramStatusResponse,
        backlogWork: ProgramStatusResponse,
        readyWork: ProgramStatusResponse,
        inProgressWork: ProgramStatusResponse,
        doneWork: ProgramStatusResponse,
        awaitingMerge: ProgramStatusResponse
    ) {
        self.summary = summary
        self.backlogWork = Self.sortedLane(backlogWork)
        self.readyWork = Self.sortedLane(readyWork)
        self.inProgressWork = Self.sortedLane(inProgressWork)
        self.doneWork = Self.sortedLane(doneWork)
        self.awaitingMerge = awaitingMerge
    }

    static func empty(message: String = "No registered projects yet.") -> ProgramDashboardSnapshot {
        func response(_ query: String) -> ProgramStatusResponse {
            ProgramStatusResponse(
                query: query,
                provider: nil,
                message: message,
                items: [],
                counts: ProgramStatusCounts(projects: 0, items: 0)
            )
        }
        return ProgramDashboardSnapshot(
            summary: response("summary"),
            backlogWork: response("backlog_lane"),
            readyWork: response("ready_lane"),
            inProgressWork: response("in_progress_lane"),
            doneWork: response("done_lane"),
            awaitingMerge: response("awaiting_merge")
        )
    }

    var projects: [ProgramStatusItem] { summary.items }
    var projectCount: Int { summary.counts.projects }
    var hasRegisteredProjects: Bool { projectCount > 0 }
    var hasActiveWork: Bool {
        !backlogWork.items.isEmpty ||
            !readyWork.items.isEmpty ||
            !inProgressWork.items.isEmpty ||
            !doneWork.items.isEmpty
    }

    func ticketItems(in lane: ProgramBoardLane, selectedProjectPath: String?) -> [ProgramStatusItem] {
        ticketItems(in: lane, selectedProjectPaths: selectedProjectPath.map { [$0] } ?? [])
    }

    /// An empty selection shows every project's tickets.
    func ticketItems(in lane: ProgramBoardLane, selectedProjectPaths: [String]) -> [ProgramStatusItem] {
        let items: [ProgramStatusItem]
        switch lane {
        case .backlog:
            items = backlogWork.items
        case .ready:
            items = readyWork.items
        case .inProgress:
            items = inProgressWork.items
        case .done:
            items = doneWork.items
        }
        guard !selectedProjectPaths.isEmpty else { return items }
        return items.filter { ProgramBoardProjectPath.contains(selectedProjectPaths, $0.project?.path) }
    }

    func ticketItem(matching id: String) -> ProgramStatusItem? {
        allTicketItems.first { $0.id == id }
    }

    func ticketItem(ticketID: String, projectPath: String) -> ProgramStatusItem? {
        allTicketItems.first {
            $0.ticketID == ticketID
                && ProgramBoardProjectPath.matches($0.project?.path, projectPath)
        }
    }

    func containsProject(path: String) -> Bool {
        projects.contains { ProgramBoardProjectPath.matches($0.project?.path, path) }
    }

    func projectName(for path: String) -> String? {
        projects.first {
            ProgramBoardProjectPath.matches($0.project?.path, path)
        }?.project?.name
    }

    private var allTicketItems: [ProgramStatusItem] {
        backlogWork.items + readyWork.items + inProgressWork.items + doneWork.items
    }

    private static func sortedLane(_ response: ProgramStatusResponse) -> ProgramStatusResponse {
        let keys = response.items.map(\.ticketLaneSortKey)
        let order = response.items.indices.sorted {
            keys[$0].comesBefore(keys[$1])
        }
        guard !order.elementsEqual(response.items.indices) else {
            return response
        }
        let items = order.map { response.items[$0] }
        return ProgramStatusResponse(
            query: response.query,
            provider: response.provider,
            message: response.message,
            items: items,
            counts: response.counts
        )
    }

    func upsertingTicket(
        _ ticket: Ticket,
        projectPath: String,
        projectName: String?
    ) -> ProgramDashboardSnapshot {
        replacingTicketItem(
            ticketID: ticket.id,
            projectPath: projectPath,
            replacement: ProgramStatusItem.ticket(
                ticket,
                projectPath: projectPath,
                projectName: projectName
            ),
            targetLane: ProgramBoardLane(status: ticket.status)
        )
    }

    func removingTicket(ticketID: String, projectPath: String) -> ProgramDashboardSnapshot {
        replacingTicketItem(
            ticketID: ticketID,
            projectPath: projectPath,
            replacement: nil,
            targetLane: nil
        )
    }

    /// RR-622: the card as it stands, shown in `lane` while its write is pending.
    func placingTicketItem(
        _ item: ProgramStatusItem,
        ticketID: String,
        projectPath: String,
        in lane: ProgramBoardLane
    ) -> ProgramDashboardSnapshot {
        replacingTicketItem(
            ticketID: ticketID,
            projectPath: projectPath,
            replacement: item,
            targetLane: lane
        )
    }

    func lane(ofTicketID ticketID: String, projectPath: String) -> ProgramBoardLane? {
        ProgramBoardLane.allCases.first { lane in
            ticketItems(in: lane, selectedProjectPaths: []).contains {
                $0.ticketID == ticketID
                    && ProgramBoardProjectPath.matches($0.project?.path, projectPath)
            }
        }
    }

    private func replacingTicketItem(
        ticketID: String,
        projectPath: String,
        replacement: ProgramStatusItem?,
        targetLane: ProgramBoardLane?
    ) -> ProgramDashboardSnapshot {
        func items(
            _ source: ProgramStatusResponse,
            lane: ProgramBoardLane
        ) -> [ProgramStatusItem] {
            var items = source.items.filter {
                !($0.ticketID == ticketID
                    && ProgramBoardProjectPath.matches($0.project?.path, projectPath))
            }
            if lane == targetLane, let replacement {
                items.append(replacement)
            }
            return items
        }

        func response(_ source: ProgramStatusResponse, items: [ProgramStatusItem]) -> ProgramStatusResponse {
            ProgramStatusResponse(
                query: source.query,
                provider: source.provider,
                message: source.message,
                items: items,
                counts: ProgramStatusCounts(projects: source.counts.projects, items: items.count)
            )
        }

        let backlogItems = items(backlogWork, lane: .backlog)
        let readyItems = items(readyWork, lane: .ready)
        let inProgressItems = items(inProgressWork, lane: .inProgress)
        let doneItems = items(doneWork, lane: .done)

        return ProgramDashboardSnapshot(
            summary: summary,
            backlogWork: response(backlogWork, items: backlogItems),
            readyWork: response(readyWork, items: readyItems),
            inProgressWork: response(inProgressWork, items: inProgressItems),
            doneWork: response(doneWork, items: doneItems),
            awaitingMerge: awaitingMerge
        )
    }
}

enum ProgramBoardLane: CaseIterable, Identifiable, Equatable, Hashable {
    case backlog
    case ready
    case inProgress
    case done

    var id: String { title }

    var title: String {
        switch self {
        case .backlog: "Backlog"
        case .ready: "Queued"
        case .inProgress: "In progress"
        case .done: "Done"
        }
    }

    var emptyText: String {
        switch self {
        case .backlog: "No backlog tickets"
        case .ready: "No queued tickets"
        case .inProgress: "No active tickets"
        case .done: "No done tickets"
        }
    }

    var ticketStatus: Ticket.Status {
        switch self {
        case .backlog: .backlog
        case .ready: .ready
        case .inProgress: .inProgress
        case .done: .done
        }
    }

    init(status: Ticket.Status) {
        switch status {
        case .backlog: self = .backlog
        case .ready: self = .ready
        case .inProgress, .verificationBlocked: self = .inProgress
        case .done: self = .done
        }
    }
}

struct ProgramBoardDropRequest: Equatable {
    let ticketID: String
    let repoPath: String
    let targetStatus: Ticket.Status
    let shouldDispatch: Bool
}

struct ProgramBoardDispatchRequest: Equatable {
    let ticketID: String
    let repoPath: String
    let source: String
}

struct ProgramBoardDropResult: Equatable {
    let ticket: Ticket
    let dispatchRequest: ProgramBoardDispatchRequest?
}

struct ProgramBoardDropTarget: Equatable {
    let lane: ProgramBoardLane
    let isValid: Bool
}

/// RR-622: one optimistic ticket change the daemon has not confirmed yet.
struct ProgramBoardPendingTicketChange {
    let id: Int
    let ticketID: String
    let projectPath: String
    let item: ProgramStatusItem
    let originalLane: ProgramBoardLane
    /// The lane the card shows in meanwhile; nil while it is being deleted.
    let lane: ProgramBoardLane?

    func applied(to snapshot: ProgramDashboardSnapshot) -> ProgramDashboardSnapshot {
        guard let lane else {
            return snapshot.removingTicket(ticketID: ticketID, projectPath: projectPath)
        }
        // A reload that no longer has the ticket wins: it is gone.
        guard snapshot.ticketItem(ticketID: ticketID, projectPath: projectPath) != nil else {
            return snapshot
        }
        return snapshot.placingTicketItem(item, ticketID: ticketID, projectPath: projectPath, in: lane)
    }
}

struct ProgramBoardDragState: Equatable {
    let item: ProgramStatusItem
    let sourceLane: ProgramBoardLane
    var location: CGPoint
    var cardCenterOffset: CGSize
    /// RR-622: where the card's centre was when the drag began; a cancelled
    /// drag returns there.
    var originCenter: CGPoint? = nil
    /// RR-622: the card is travelling to its lane, or back to where it came
    /// from, after the pointer let go.
    var isSettling = false

    static func cardCenterOffset(cardFrame: CGRect?, startLocation: CGPoint) -> CGSize {
        guard let cardFrame,
              cardFrame.width > 0,
              cardFrame.height > 0 else {
            return .zero
        }
        return CGSize(
            width: cardFrame.midX - startLocation.x,
            height: cardFrame.midY - startLocation.y
        )
    }

    var cardCenter: CGPoint {
        CGPoint(
            x: location.x + cardCenterOffset.width,
            y: location.y + cardCenterOffset.height
        )
    }
}

struct ProgramBoardProjectTarget: Equatable, Identifiable {
    let name: String
    let path: String

    var id: String { path }
}

struct ProgramBoardNoteItem: Equatable, Identifiable {
    let card: RelayProjectNoteCard
    let projectName: String
    let projectPath: String
    let sync: RelayProjectNoteSyncState

    var id: String { "note|\(projectPath)|\(card.artifactID)" }

    var title: String { card.metadata?.title ?? "Meeting transcript" }

    var code: String { card.globalCode ?? card.noteID }

    var noteNumber: Int {
        if let code = card.globalCode, let number = Int(code.dropFirst()) { return number }
        guard let marker = card.noteID.range(of: "-N", options: .backwards),
              let value = Int(card.noteID[marker.upperBound...]) else { return .min }
        return value
    }

    /// The Notetaker tab's order.
    static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.card.createdAt != rhs.card.createdAt { return lhs.card.createdAt > rhs.card.createdAt }
        return lhs.noteNumber > rhs.noteNumber
    }

    var isArchived: Bool {
        card.archivedAt != nil
    }

    var recordingLabel: String {
        if isArchived { return "Archived" }
        switch card.recordingState {
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .completed: return card.materialized ? "Saved locally" : "Saving"
        }
    }

    var localSaveLabel: String {
        if isArchived { return "Archived in history" }
        return card.materialized ? "Saved" : "Pending"
    }

    var openFailureMessage: String {
        if isArchived {
            return "This archived note could not be opened from history. Check project access and try again."
        }
        return "This note could not be opened. Check the project connection and try again."
    }

    var syncLabel: String {
        switch sync.state {
        case "local_only": return "Local only"
        case "synced": return "Synced"
        case "pending": return "Remote sync pending"
        case "conflict": return "Remote sync conflict"
        default: return "Remote sync unavailable"
        }
    }
}

enum ProgramBoardWorkItem: Equatable, Identifiable {
    case ticket(ProgramStatusItem)
    case note(ProgramBoardNoteItem)

    var id: String {
        switch self {
        case .ticket(let item): return "ticket|\(item.id)"
        case .note(let item): return item.id
        }
    }
}

struct ProgramBoardNoteLoadResult: Equatable {
    let notes: [ProgramBoardNoteItem]
    let errorMessage: String?
    var failedProjectPaths: [String] = []

    static let empty = ProgramBoardNoteLoadResult(notes: [], errorMessage: nil)
}

struct ProgramBoardNoteDetail: Equatable {
    let item: ProgramBoardNoteItem
    var transcript: String?
    var isLoading: Bool
    var errorMessage: String?
    var markdown: String? = nil

    var canCopyNote: Bool { !isLoading && markdown?.isEmpty == false }

    @discardableResult
    func copyNote(to pasteboard: NSPasteboard = .general) -> Bool {
        guard canCopyNote, let markdown else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(markdown, forType: .string)
    }

    var canCopyTranscript: Bool { !isLoading && transcript?.isEmpty == false }

    /// RR-595: View note shows the summary and transcript, so it needs one.
    var canViewNote: Bool {
        !isLoading && (item.card.metadata?.summary?.isEmpty == false || transcript?.isEmpty == false)
    }

    @discardableResult
    func copyTranscript(to pasteboard: NSPasteboard = .general) -> Bool {
        guard canCopyTranscript, let transcript else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(transcript, forType: .string)
    }
}

extension ProgramBoardNoteDetail {
    /// A note whose document has been read.
    init(item: ProgramBoardNoteItem, response: RelayProjectNoteResponse) {
        self.init(
            item: item,
            transcript: response.note.segments.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n"),
            isLoading: false,
            errorMessage: nil,
            markdown: response.markdown
        )
    }
}

struct ProgramBoardCreateDraft: Equatable {
    let lane: ProgramBoardLane
    let selectedProjectPath: String?

    var status: Ticket.Status { lane.ticketStatus }
}

struct ProgramBoardCreateRequest: Equatable {
    let repoPath: String
    let status: Ticket.Status
    let executionMode: Ticket.ExecutionMode
    let title: String
    let description: String
    let imageURLs: [URL]

    var shouldDispatch: Bool { status == .ready }

    init(
        repoPath: String,
        status: Ticket.Status,
        executionMode: Ticket.ExecutionMode = .implementation,
        title: String,
        description: String,
        imageURLs: [URL] = []
    ) {
        self.repoPath = repoPath
        self.status = status
        self.executionMode = executionMode
        self.title = title
        self.description = description
        self.imageURLs = imageURLs
    }
}

struct ProgramBoardCreateResult: Equatable {
    let ticket: Ticket
    let shouldDispatch: Bool
}

struct ProgramBoardEditDraft: Equatable, Identifiable {
    let detail: ProgramTicketDetail
    let identity: ProgramTicketIdentity
    let original: Ticket
    var title: String
    var status: Ticket.Status
    var priority: Ticket.Priority
    var executionMode: Ticket.ExecutionMode
    var description: String
    var acceptanceCriteria: String

    var id: String { identity.ticketPath }
    var imageAttachmentPaths: [String] {
        TicketParser.extractImageAttachmentPaths(original.body)
    }
}

struct ProgramBoardEditRequest: Equatable {
    let repoPath: String
    let ticketID: String
    let title: String
    let status: Ticket.Status
    let priority: Ticket.Priority
    let executionMode: Ticket.ExecutionMode
    let description: String
    let acceptanceCriteria: String
    let imageURLs: [URL]
    let expectedModifiedAt: Date?

    init(
        repoPath: String,
        ticketID: String,
        title: String,
        status: Ticket.Status,
        priority: Ticket.Priority,
        executionMode: Ticket.ExecutionMode = .implementation,
        description: String,
        acceptanceCriteria: String,
        imageURLs: [URL] = [],
        expectedModifiedAt: Date? = nil
    ) {
        self.repoPath = repoPath
        self.ticketID = ticketID
        self.title = title
        self.status = status
        self.priority = priority
        self.executionMode = executionMode
        self.description = description
        self.acceptanceCriteria = acceptanceCriteria
        self.imageURLs = imageURLs
        self.expectedModifiedAt = expectedModifiedAt
    }
}

struct ProgramBoardEditResult: Equatable {
    let ticket: Ticket
    let shouldDispatch: Bool
}

struct ProgramBoardDeleteRequest: Equatable {
    let repoPath: String
    let ticketID: String
}

struct ProgramBoardDeleteResult: Equatable {
    let ticketID: String
    let repoPath: String
}

enum ProgramBoardDropPolicy {
    static func request(
        for item: ProgramBoardWorkItem,
        sourceLane: ProgramBoardLane,
        targetLane: ProgramBoardLane
    ) -> ProgramBoardDropRequest? {
        guard case .ticket(let ticket) = item else { return nil }
        return request(for: ticket, sourceLane: sourceLane, targetLane: targetLane)
    }

    static func request(
        for item: ProgramStatusItem,
        sourceLane: ProgramBoardLane,
        targetLane: ProgramBoardLane
    ) -> ProgramBoardDropRequest? {
        guard sourceLane != targetLane,
              targetLane != .inProgress,
              item.isProgramBoardDraggable,
              let ticketID = cleaned(item.ticketID),
              let repoPath = cleaned(item.project?.path) else {
            return nil
        }
        return ProgramBoardDropRequest(
            ticketID: ticketID,
            repoPath: repoPath,
            targetStatus: targetLane.ticketStatus,
            shouldDispatch: sourceLane != .ready && targetLane == .ready
        )
    }

    static func validateResolvedDrop(
        request: ProgramBoardDropRequest,
        ticket: Ticket,
        allTickets: [Ticket]
    ) -> ProgramBoardDropRequest? {
        guard request.targetStatus != .inProgress,
              ticket.id == request.ticketID,
              !ticket.canceled,
              ticket.runId == nil,
              ticket.status != request.targetStatus else {
            return nil
        }
        let dependenciesDone = allDependenciesDone(for: ticket, in: allTickets)
        return ProgramBoardDropRequest(
            ticketID: request.ticketID,
            repoPath: request.repoPath,
            targetStatus: request.targetStatus,
            shouldDispatch: ticket.status != .ready && request.targetStatus == .ready && dependenciesDone
        )
    }

    static func allDependenciesDone(for ticket: Ticket, in allTickets: [Ticket]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: allTickets.map { ($0.id, $0) })
        for dependencyID in ticket.dependsOn {
            guard byID[dependencyID]?.status == .done else {
                return false
            }
        }
        return true
    }

    private static func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || trimmed == "unknown" ? nil : trimmed
    }
}

enum ProgramBoardDropError: LocalizedError {
    case missingTicket(ticketID: String, repoPath: String)
    case rejected(ticketID: String)
    case saveFailed(ticketID: String, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .missingTicket(let ticketID, let repoPath):
            return "\(ticketID) was not found in \(repoPath)."
        case .rejected(let ticketID):
            return "\(ticketID) cannot be moved to that lane."
        case .saveFailed(let ticketID, let underlying):
            return "\(ticketID) could not be saved: \(underlying.localizedDescription)"
        }
    }
}

enum ProgramBoardTicketMover {
    static func move(
        _ request: ProgramBoardDropRequest,
        dispatchSource: String = "board-drop",
        workerSizingDefaults: TicketWriter.WorkerSizingDefaults? = nil,
        projectScopeToken: String? = nil
    ) throws -> ProgramBoardDropResult {
        let repoURL = URL(fileURLWithPath: request.repoPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let project = ProjectResolver.LinkedProject(repoPath: repoURL)
        let allTickets = ProjectResolver.scanTickets(in: project)
        guard let current = allTickets.first(where: { $0.id == request.ticketID }) else {
            throw ProgramBoardDropError.missingTicket(ticketID: request.ticketID, repoPath: request.repoPath)
        }
        guard let resolved = ProgramBoardDropPolicy.validateResolvedDrop(
            request: request,
            ticket: current,
            allTickets: allTickets
        ) else {
            throw ProgramBoardDropError.rejected(ticketID: request.ticketID)
        }

        let updated = Ticket(
            id: current.id,
            title: current.title,
            status: resolved.targetStatus,
            priority: current.priority,
            executionMode: current.executionMode,
            dependsOn: current.dependsOn,
            runId: current.runId,
            canceled: current.canceled,
            workerModel: current.workerModel,
            workerEffort: current.workerEffort,
            workerSizingRationale: current.workerSizingRationale,
            workerProviderNotes: current.workerProviderNotes,
            verificationBlocker: current.verificationBlocker,
            verificationResume: current.verificationResume,
            verificationOrigin: current.verificationOrigin,
            preservedFrontmatter: current.preservedFrontmatter,
            draft: current.draft,
            order: current.order,
            description: current.description,
            body: current.body
        )
        let ticketToSave = resolved.targetStatus == .ready
            ? TicketWriter.applyingWorkerSizingDefaults(workerSizingDefaults, to: updated)
            : updated
        do {
            try TicketWriter.save(
                ticketToSave,
                in: project,
                projectScopeToken: projectScopeToken
            )
        } catch {
            throw ProgramBoardDropError.saveFailed(ticketID: current.id, underlying: error)
        }

        let dispatchRequest: ProgramBoardDispatchRequest?
        if resolved.shouldDispatch && !ticketToSave.draft {
            dispatchRequest = ProgramBoardDispatchRequest(
                ticketID: resolved.ticketID,
                repoPath: project.repoPath.path,
                source: dispatchSource
            )
        } else {
            dispatchRequest = nil
        }
        return ProgramBoardDropResult(ticket: ticketToSave, dispatchRequest: dispatchRequest)
    }
}

enum ProgramBoardCreatePolicy {
    static func request(
        draft: ProgramBoardCreateDraft,
        selectedProjectPath: String?,
        title: String,
        description: String,
        executionMode: Ticket.ExecutionMode = .implementation,
        imageURLs: [URL] = [],
        projects: [ProgramBoardProjectTarget]
    ) -> ProgramBoardCreateRequest? {
        guard let selectedProjectPath,
              projects.contains(where: { $0.path == selectedProjectPath }) else {
            return nil
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProgramBoardCreateRequest(
            repoPath: selectedProjectPath,
            status: draft.status,
            executionMode: executionMode,
            title: trimmedTitle.isEmpty ? "Untitled" : trimmedTitle,
            description: description,
            imageURLs: imageURLs
        )
    }
}

enum ProgramBoardTicketCreator {
    static func create(
        _ request: ProgramBoardCreateRequest,
        workerSizingDefaults: TicketWriter.WorkerSizingDefaults? = nil,
        projectScopeToken: String? = nil
    ) throws -> ProgramBoardCreateResult {
        let repoURL = URL(fileURLWithPath: request.repoPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let project = ProjectResolver.LinkedProject(repoPath: repoURL)
        let draft = try TicketWriter.mintDraft(
            in: project,
            status: request.status,
            existingTickets: ProjectResolver.scanTickets(in: project),
            title: "Untitled",
            projectScopeToken: projectScopeToken
        )
        let withDescription = TicketWriter.ticket(
            draft,
            withDescription: request.description
        )
        let updated = Ticket(
            id: withDescription.id,
            title: request.title,
            status: withDescription.status,
            priority: withDescription.priority,
            executionMode: request.executionMode,
            dependsOn: withDescription.dependsOn,
            runId: withDescription.runId,
            canceled: withDescription.canceled,
            workerModel: withDescription.workerModel,
            workerEffort: withDescription.workerEffort,
            workerSizingRationale: withDescription.workerSizingRationale,
            workerProviderNotes: withDescription.workerProviderNotes,
            verificationBlocker: withDescription.verificationBlocker,
            verificationResume: withDescription.verificationResume,
            verificationOrigin: withDescription.verificationOrigin,
            preservedFrontmatter: withDescription.preservedFrontmatter,
            draft: false,
            order: withDescription.order,
            description: withDescription.description,
            body: withDescription.body
        )
        let sizedTicket = TicketWriter.applyingWorkerSizingDefaults(workerSizingDefaults, to: updated)
        let ticketToSave = try TicketImageStore.ingest(
            request.imageURLs,
            into: sizedTicket,
            in: project,
            projectScopeToken: projectScopeToken
        )
        try TicketWriter.save(
            ticketToSave,
            in: project,
            projectScopeToken: projectScopeToken
        )
        return ProgramBoardCreateResult(
            ticket: ticketToSave,
            shouldDispatch: request.shouldDispatch
        )
    }
}

enum ProgramBoardEditPolicy {
    static func draft(from detail: ProgramTicketDetail) -> ProgramBoardEditDraft? {
        guard let identity = detail.identity,
              let ticket = detail.ticket else {
            return nil
        }
        return ProgramBoardEditDraft(
            detail: detail,
            identity: identity,
            original: ticket,
            title: ticket.title,
            status: ticket.status,
            priority: ticket.priority,
            executionMode: ticket.executionMode,
            description: TicketParser.extractFullDescription(ticket.body) ?? "",
            acceptanceCriteria: TicketParser.extractAcceptanceCriteria(ticket.body) ?? ""
        )
    }

    static func request(
        draft: ProgramBoardEditDraft,
        title: String,
        status: Ticket.Status,
        priority: Ticket.Priority,
        executionMode: Ticket.ExecutionMode,
        description: String,
        acceptanceCriteria: String,
        imageURLs: [URL] = []
    ) -> ProgramBoardEditRequest {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProgramBoardEditRequest(
            repoPath: draft.identity.projectPath,
            ticketID: draft.identity.ticketID,
            title: trimmedTitle.isEmpty ? "Untitled" : trimmedTitle,
            status: status,
            priority: priority,
            executionMode: executionMode,
            description: description,
            acceptanceCriteria: acceptanceCriteria,
            imageURLs: imageURLs,
            expectedModifiedAt: draft.original.modifiedAt
        )
    }
}

enum ProgramBoardEditError: LocalizedError, Equatable {
    case missingTicketFile(String)
    case ticketIDMismatch(expected: String, found: String)
    case concurrentlyModified(String)

    var errorDescription: String? {
        switch self {
        case .missingTicketFile:
            return "The ticket no longer exists. Close the editor and refresh the Workspace."
        case .ticketIDMismatch:
            return "The ticket identity changed on disk. Close the editor and refresh before trying again."
        case .concurrentlyModified:
            return "The ticket changed outside this editor. Copy your draft, then refresh and try again."
        }
    }
}

enum ProgramBoardTicketEditor {
    static func save(
        _ request: ProgramBoardEditRequest,
        fileManager: FileManager = .default,
        workerSizingDefaults: TicketWriter.WorkerSizingDefaults? = nil,
        projectScopeToken: String? = nil
    ) throws -> ProgramBoardEditResult {
        let repoURL = URL(fileURLWithPath: request.repoPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let project = ProjectResolver.LinkedProject(repoPath: repoURL)
        let ticketURL = ProjectResolver.ticketsDirectory(in: project)
            .appendingPathComponent("\(request.ticketID).md")

        guard fileManager.fileExists(atPath: ticketURL.path) else {
            throw ProgramBoardEditError.missingTicketFile(ticketURL.path)
        }

        let modifiedAt = try fileManager.attributesOfItem(atPath: ticketURL.path)[.modificationDate] as? Date
        if let expectedModifiedAt = request.expectedModifiedAt,
           modifiedAt != expectedModifiedAt {
            throw ProgramBoardEditError.concurrentlyModified(ticketURL.path)
        }
        let contents = try String(contentsOf: ticketURL, encoding: .utf8)
        let current = try TicketParser.parse(contents: contents, modifiedAt: modifiedAt)
        guard current.id == request.ticketID else {
            throw ProgramBoardEditError.ticketIDMismatch(expected: request.ticketID, found: current.id)
        }

        let withBody = TicketWriter.ticket(
            current,
            withDescription: request.description,
            acceptanceCriteria: request.acceptanceCriteria
        )
        let updated = Ticket(
            id: withBody.id,
            title: request.title,
            status: request.status,
            priority: request.priority,
            executionMode: request.executionMode,
            dependsOn: withBody.dependsOn,
            runId: withBody.runId,
            canceled: withBody.canceled,
            workerModel: withBody.workerModel,
            workerEffort: withBody.workerEffort,
            workerSizingRationale: withBody.workerSizingRationale,
            workerProviderNotes: withBody.workerProviderNotes,
            verificationBlocker: withBody.verificationBlocker,
            verificationResume: withBody.verificationResume,
            verificationOrigin: withBody.verificationOrigin,
            preservedFrontmatter: withBody.preservedFrontmatter,
            draft: withBody.draft,
            order: withBody.order,
            description: withBody.description,
            body: withBody.body
        )
        let sizedTicket = updated.status == .ready
            ? TicketWriter.applyingWorkerSizingDefaults(workerSizingDefaults, to: updated)
            : updated
        let ticketToSave = try TicketImageStore.ingest(
            request.imageURLs,
            into: sizedTicket,
            in: project,
            fileManager: fileManager,
            projectScopeToken: projectScopeToken
        )

        try TicketWriter.save(
            ticketToSave,
            in: project,
            projectScopeToken: projectScopeToken
        )
        let refreshed = [ticketToSave] + ProjectResolver.scanTickets(in: project).filter { $0.id != ticketToSave.id }
        return ProgramBoardEditResult(
            ticket: ticketToSave,
            shouldDispatch: current.status != .ready
                && ticketToSave.status == .ready
                && !ticketToSave.draft
                && ProgramBoardDropPolicy.allDependenciesDone(for: ticketToSave, in: refreshed)
        )
    }
}

enum ProgramBoardTicketDeleter {
    static func delete(
        _ request: ProgramBoardDeleteRequest,
        projectScopeToken: String? = nil
    ) throws -> ProgramBoardDeleteResult {
        let repoURL = URL(fileURLWithPath: request.repoPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let project = ProjectResolver.LinkedProject(repoPath: repoURL)
        try TicketWriter.delete(
            request.ticketID,
            in: project,
            projectScopeToken: projectScopeToken
        )
        return ProgramBoardDeleteResult(
            ticketID: request.ticketID,
            repoPath: project.repoPath.path
        )
    }
}

enum ProgramBoardReloadState: Equatable {
    case idle
    case loading
    case succeeded
    case failed(String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

struct ProgramStatusOverlayMessage: Equatable {
    let title: String
    let body: String
}

enum ProgramStatusOverlayFormatter {
    static func message(
        active: ProgramStatusResponse,
        awaitingMerge: ProgramStatusResponse
    ) -> ProgramStatusOverlayMessage {
        let activeItems = active.items
        let awaitingItems = awaitingMerge.items

        guard !activeItems.isEmpty || !awaitingItems.isEmpty else {
            return ProgramStatusOverlayMessage(
                title: "Program Status",
                body: "No active workers or tickets awaiting review."
            )
        }

        var lines: [String] = []
        append(items: activeItems, label: "Active", fallbackState: "active", to: &lines)
        append(items: awaitingItems, label: "Awaiting review", fallbackState: "awaiting review", to: &lines)
        return ProgramStatusOverlayMessage(title: "Program Status", body: lines.joined(separator: "\n"))
    }

    static func errorMessage(for error: Error) -> ProgramStatusOverlayMessage {
        if let urlError = error as? URLError, isDaemonUnavailable(urlError) {
            return ProgramStatusOverlayMessage(
                title: "Program status unavailable",
                body: "Relay Runner orchestrator is not reachable."
            )
        }

        let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return ProgramStatusOverlayMessage(
            title: "Program status error",
            body: detail.isEmpty ? "Could not load program status." : detail
        )
    }

    private static func append(
        items: [ProgramStatusItem],
        label: String,
        fallbackState: String,
        to lines: inout [String]
    ) {
        guard !items.isEmpty else { return }
        lines.append("\(label):")
        lines.append(contentsOf: items.map { line(for: $0, fallbackState: fallbackState) })
    }

    private static func line(for item: ProgramStatusItem, fallbackState: String) -> String {
        let project = cleaned(item.project?.name) ?? "Unknown project"
        let ticketID = cleaned(item.ticketID) ?? "No ticket"
        let title = cleaned(item.title).map(compactTitle) ?? "Untitled"
        let provider = cleaned(item.provider) ?? "provider unknown"
        let state = humanState(cleaned(item.runState) ?? cleaned(item.status) ?? fallbackState)
        let run = cleaned(item.runID).map { ", run \($0)" } ?? ""
        return "\(project) \(ticketID) - \(title) (\(provider), \(state)\(run))"
    }

    private static func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func compactTitle(_ title: String) -> String {
        let limit = 80
        guard title.count > limit else { return title }
        return String(title.prefix(limit - 3)) + "..."
    }

    private static func humanState(_ state: String) -> String {
        if state == "awaiting_merge" || state == "awaiting merge" {
            return "awaiting review"
        }
        return state.replacingOccurrences(of: "_", with: " ")
    }

    private static func isDaemonUnavailable(_ error: URLError) -> Bool {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .timedOut:
            return true
        default:
            return false
        }
    }
}

struct ProgramStatusResponse: Decodable, Equatable {
    let query: String
    let provider: String?
    let message: String
    let items: [ProgramStatusItem]
    let counts: ProgramStatusCounts
}

struct ProgramStatusCounts: Decodable, Equatable {
    let projects: Int
    let items: Int
}

struct ProgramStatusProject: Decodable, Equatable {
    let name: String
    let path: String
}

enum ProgramBoardDate {
    static func label(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_AU")
        formatter.dateFormat = "dd MMM yyyy"
        return formatter.string(from: date)
    }

    static func label(iso8601 value: String) -> String? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return (fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)).map(label)
    }
}

/// The one-word problem a ticket card shows, with the full reason for its tooltip.
struct ProgramCardIssue: Equatable {
    let title: String
    let detail: String
}

struct ProgramStatusItem: Decodable, Equatable, Identifiable {
    let project: ProgramStatusProject?
    let ticketID: String?
    let title: String?
    let status: String?
    let priority: String?
    let executionMode: String?
    let ticketModifiedAt: Date?
    let ticketCreatedAt: Date?
    let ticketState: String?
    let runID: String?
    let attempt: String?
    let runState: String?
    let provider: String?
    let branch: String?
    let activity: String?
    let lastError: String?
    let workerModel: String?
    let workerEffort: String?
    let workerSizingRationale: String?
    let workerProviderNotes: String?
    let workerSizingError: String?
    let dependsOn: [String]
    let blockedBy: [String]
    let openTickets: Int?
    let activeRuns: Int?
    let blocked: Int?
    let awaitingMerge: Int?
    let staleRuns: Int?
    let backlogTickets: Int?
    let readyTickets: Int?
    let inProgressTickets: Int?
    let doneTickets: Int?
    let providers: [String]
    let providerHealth: [String]

    var id: String {
        [
            project?.path,
            ticketID,
            runID,
            title,
            status,
        ]
        .compactMap { $0 }
        .joined(separator: "|")
    }

    var visibleLastError: String? {
        let successfulStates = Set(["done", "closed", "completed", "merged", "succeeded"])
        guard Set(programStateKeys).isDisjoint(with: successfulStates) else { return nil }
        return lastError?.isEmpty == false ? lastError : nil
    }

    init(
        project: ProgramStatusProject?,
        ticketID: String?,
        title: String?,
        status: String?,
        priority: String?,
        executionMode: String? = nil,
        ticketModifiedAt: Date? = nil,
        ticketCreatedAt: Date? = nil,
        ticketState: String? = nil,
        runID: String? = nil,
        attempt: String? = nil,
        runState: String? = nil,
        provider: String? = nil,
        branch: String? = nil,
        activity: String? = nil,
        lastError: String? = nil,
        workerModel: String? = nil,
        workerEffort: String? = nil,
        workerSizingRationale: String? = nil,
        workerProviderNotes: String? = nil,
        workerSizingError: String? = nil,
        dependsOn: [String] = [],
        blockedBy: [String] = [],
        openTickets: Int? = nil,
        activeRuns: Int? = nil,
        blocked: Int? = nil,
        awaitingMerge: Int? = nil,
        staleRuns: Int? = nil,
        backlogTickets: Int? = nil,
        readyTickets: Int? = nil,
        inProgressTickets: Int? = nil,
        doneTickets: Int? = nil,
        providers: [String] = [],
        providerHealth: [String] = []
    ) {
        self.project = project
        self.ticketID = ticketID
        self.title = title
        self.status = status
        self.priority = priority
        self.executionMode = executionMode
        self.ticketModifiedAt = ticketModifiedAt
        self.ticketCreatedAt = ticketCreatedAt
        self.ticketState = ticketState
        self.runID = runID
        self.attempt = attempt
        self.runState = runState
        self.provider = provider
        self.branch = branch
        self.activity = activity
        self.lastError = lastError
        self.workerModel = workerModel
        self.workerEffort = workerEffort
        self.workerSizingRationale = workerSizingRationale
        self.workerProviderNotes = workerProviderNotes
        self.workerSizingError = workerSizingError
        self.dependsOn = dependsOn
        self.blockedBy = blockedBy
        self.openTickets = openTickets
        self.activeRuns = activeRuns
        self.blocked = blocked
        self.awaitingMerge = awaitingMerge
        self.staleRuns = staleRuns
        self.backlogTickets = backlogTickets
        self.readyTickets = readyTickets
        self.inProgressTickets = inProgressTickets
        self.doneTickets = doneTickets
        self.providers = providers
        self.providerHealth = providerHealth
    }

    static func ticket(
        _ ticket: Ticket,
        projectPath: String,
        projectName: String?
    ) -> ProgramStatusItem {
        let name = clean(projectName) ?? URL(fileURLWithPath: projectPath).lastPathComponent
        return ProgramStatusItem(
            project: ProgramStatusProject(name: name, path: projectPath),
            ticketID: ticket.id,
            title: ticket.title,
            status: ticket.status.rawValue,
            priority: ticket.priority.rawValue,
            executionMode: ticket.executionMode.rawValue,
            ticketModifiedAt: ticket.modifiedAt ?? Date(),
            dependsOn: ticket.dependsOn
        )
    }

    private enum CodingKeys: String, CodingKey {
        case project
        case ticketID = "ticket_id"
        case title
        case status
        case priority
        case executionMode = "execution_mode"
        case ticketModifiedAt = "ticket_modified_at"
        case ticketCreatedAt = "ticket_created_at"
        case ticketState = "ticket_state"
        case runID = "run_id"
        case attempt
        case runState = "run_state"
        case provider
        case branch
        case activity
        case lastError = "last_error"
        case workerModel = "worker_model"
        case workerEffort = "worker_effort"
        case workerSizingRationale = "worker_sizing_rationale"
        case workerProviderNotes = "worker_provider_notes"
        case workerSizingError = "worker_sizing_error"
        case dependsOn = "depends_on"
        case blockedBy = "blocked_by"
        case openTickets = "open_tickets"
        case activeRuns = "active_runs"
        case blocked
        case awaitingMerge = "awaiting_merge"
        case staleRuns = "stale_runs"
        case backlogTickets = "backlog_tickets"
        case readyTickets = "ready_tickets"
        case inProgressTickets = "in_progress_tickets"
        case doneTickets = "done_tickets"
        case providers
        case providerHealth = "provider_health"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        project = try values.decodeIfPresent(ProgramStatusProject.self, forKey: .project)
        ticketID = try values.decodeIfPresent(String.self, forKey: .ticketID)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        status = try values.decodeIfPresent(String.self, forKey: .status)
        priority = try values.decodeIfPresent(String.self, forKey: .priority)
        executionMode = try values.decodeIfPresent(String.self, forKey: .executionMode)
        ticketModifiedAt = try values.decodeIfPresent(Double.self, forKey: .ticketModifiedAt)
            .map(Date.init(timeIntervalSince1970:))
        ticketCreatedAt = try values.decodeIfPresent(Double.self, forKey: .ticketCreatedAt)
            .map(Date.init(timeIntervalSince1970:))
        ticketState = try values.decodeIfPresent(String.self, forKey: .ticketState)
        runID = Self.lossyString(values, forKey: .runID)
        attempt = Self.lossyString(values, forKey: .attempt)
        runState = try values.decodeIfPresent(String.self, forKey: .runState)
        provider = try values.decodeIfPresent(String.self, forKey: .provider)
        branch = try values.decodeIfPresent(String.self, forKey: .branch)
        activity = try values.decodeIfPresent(String.self, forKey: .activity)
        lastError = try values.decodeIfPresent(String.self, forKey: .lastError)
        workerModel = try values.decodeIfPresent(String.self, forKey: .workerModel)
        workerEffort = try values.decodeIfPresent(String.self, forKey: .workerEffort)
        workerSizingRationale = try values.decodeIfPresent(String.self, forKey: .workerSizingRationale)
        workerProviderNotes = try values.decodeIfPresent(String.self, forKey: .workerProviderNotes)
        workerSizingError = try values.decodeIfPresent(String.self, forKey: .workerSizingError)
        dependsOn = try values.decodeIfPresent([String].self, forKey: .dependsOn) ?? []
        blockedBy = try values.decodeIfPresent([String].self, forKey: .blockedBy) ?? []
        openTickets = try values.decodeIfPresent(Int.self, forKey: .openTickets)
        activeRuns = try values.decodeIfPresent(Int.self, forKey: .activeRuns)
        blocked = try values.decodeIfPresent(Int.self, forKey: .blocked)
        awaitingMerge = try values.decodeIfPresent(Int.self, forKey: .awaitingMerge)
        staleRuns = try values.decodeIfPresent(Int.self, forKey: .staleRuns)
        backlogTickets = try values.decodeIfPresent(Int.self, forKey: .backlogTickets)
        readyTickets = try values.decodeIfPresent(Int.self, forKey: .readyTickets)
        inProgressTickets = try values.decodeIfPresent(Int.self, forKey: .inProgressTickets)
        doneTickets = try values.decodeIfPresent(Int.self, forKey: .doneTickets)
        providers = try values.decodeIfPresent([String].self, forKey: .providers) ?? []
        providerHealth = try values.decodeIfPresent([String].self, forKey: .providerHealth) ?? []
    }

    private static func lossyString(
        _ values: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        if let string = try? values.decodeIfPresent(String.self, forKey: key) {
            return string
        }
        if let int = try? values.decodeIfPresent(Int.self, forKey: key) {
            return "\(int)"
        }
        if let double = try? values.decodeIfPresent(Double.self, forKey: key) {
            return "\(Int(double))"
        }
        return nil
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct ProgramTicketIdentity: Equatable {
    let projectName: String?
    let projectPath: String
    let ticketID: String

    var ticketURL: URL {
        URL(fileURLWithPath: projectPath)
            .appendingPathComponent(".orchestrator", isDirectory: true)
            .appendingPathComponent("\(ticketID).md")
    }

    var ticketPath: String { ticketURL.path }

    init?(item: ProgramStatusItem) {
        guard let projectPath = Self.clean(item.project?.path),
              let ticketID = Self.clean(item.ticketID) else {
            return nil
        }
        self.projectName = Self.clean(item.project?.name)
        self.projectPath = projectPath
        self.ticketID = ticketID
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct ProgramTicketImageAttachment: Equatable, Identifiable {
    enum State: Equatable {
        case preview(URL)
        case failure(String)
    }

    let relativePath: String
    let filename: String
    let accessibilityLabel: String
    let state: State

    var id: String { relativePath }
}

struct ProgramTicketDetail: Equatable, Identifiable {
    let item: ProgramStatusItem
    let identity: ProgramTicketIdentity?
    let ticket: Ticket?
    let ticketPath: String?
    let description: String?
    let acceptanceCriteria: String?
    let imageAttachments: [ProgramTicketImageAttachment]
    let unavailableMessage: String?

    var id: String { item.id }

    var title: String {
        Self.clean(ticket?.title) ?? Self.clean(item.title) ?? "Untitled work"
    }

    var imageAttachmentPaths: [String] {
        ticket.map { TicketParser.extractImageAttachmentPaths($0.body) } ?? []
    }

    var spikeReport: String? {
        ticket.flatMap { TicketParser.extractSpikeReport($0.body) }
    }

    static func load(
        item: ProgramStatusItem,
        fileManager: FileManager = .default
    ) -> ProgramTicketDetail {
        guard let identity = ProgramTicketIdentity(item: item) else {
            return ProgramTicketDetail(
                item: item,
                identity: nil,
                ticket: nil,
                ticketPath: nil,
                description: nil,
                acceptanceCriteria: nil,
                imageAttachments: [],
                unavailableMessage: "Ticket identity is unavailable for this Program Workspace item."
            )
        }

        let ticketPath = identity.ticketPath
        guard fileManager.fileExists(atPath: ticketPath) else {
            return ProgramTicketDetail(
                item: item,
                identity: identity,
                ticket: nil,
                ticketPath: ticketPath,
                description: nil,
                acceptanceCriteria: nil,
                imageAttachments: [],
                unavailableMessage: "Ticket file was not found at \(ticketPath)."
            )
        }

        do {
            let contents = try String(contentsOfFile: ticketPath, encoding: .utf8)
            let modifiedAt = try fileManager.attributesOfItem(atPath: ticketPath)[.modificationDate] as? Date
            let ticket = try TicketParser.parse(contents: contents, modifiedAt: modifiedAt)
            return ProgramTicketDetail(
                item: item,
                identity: identity,
                ticket: ticket,
                ticketPath: ticketPath,
                description: TicketParser.extractFullDescription(ticket.body),
                acceptanceCriteria: TicketParser.extractAcceptanceCriteria(ticket.body),
                imageAttachments: resolveImageAttachments(
                    ticket: ticket,
                    projectPath: identity.projectPath,
                    fileManager: fileManager
                ),
                unavailableMessage: nil
            )
        } catch {
            return ProgramTicketDetail(
                item: item,
                identity: identity,
                ticket: nil,
                ticketPath: ticketPath,
                description: nil,
                acceptanceCriteria: nil,
                imageAttachments: [],
                unavailableMessage: "Ticket file could not be read: \(error)."
            )
        }
    }

    private static func resolveImageAttachments(
        ticket: Ticket,
        projectPath: String,
        fileManager: FileManager
    ) -> [ProgramTicketImageAttachment] {
        let orchestratorDirectory = URL(fileURLWithPath: projectPath, isDirectory: true)
            .appendingPathComponent(".orchestrator", isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let allowedDirectory = orchestratorDirectory
            .appendingPathComponent("attachments", isDirectory: true)
            .appendingPathComponent(ticket.id, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()

        return TicketParser.extractImageAttachmentPaths(ticket.body).map { relativePath in
            resolveImageAttachment(
                relativePath: relativePath,
                ticketID: ticket.id,
                orchestratorDirectory: orchestratorDirectory,
                allowedDirectory: allowedDirectory,
                fileManager: fileManager
            )
        }
    }

    private static func resolveImageAttachment(
        relativePath: String,
        ticketID: String,
        orchestratorDirectory: URL,
        allowedDirectory: URL,
        fileManager: FileManager
    ) -> ProgramTicketImageAttachment {
        let filename = URL(fileURLWithPath: relativePath).lastPathComponent
        let fallbackName = filename.isEmpty ? relativePath : filename

        func failure(_ reason: String) -> ProgramTicketImageAttachment {
            ProgramTicketImageAttachment(
                relativePath: relativePath,
                filename: fallbackName,
                accessibilityLabel: "Ticket attachment \(fallbackName)",
                state: .failure(reason)
            )
        }

        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasPrefix("~"),
              URL(string: relativePath)?.scheme == nil,
              relativePath.hasPrefix("attachments/\(ticketID)/") else {
            return failure("Image preview unavailable.")
        }

        let candidate = orchestratorDirectory
            .appendingPathComponent(relativePath, isDirectory: false)
            .standardizedFileURL
        let resolved = candidate.resolvingSymlinksInPath()
        guard isDescendantOrFile(resolved, in: allowedDirectory) else {
            return failure("Image preview unavailable.")
        }
        guard fileManager.fileExists(atPath: resolved.path),
              fileManager.isReadableFile(atPath: resolved.path),
              (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return failure("Image file is missing.")
        }
        guard let contentType = UTType(filenameExtension: resolved.pathExtension),
              contentType.conforms(to: .image) else {
            return failure("Image format is unsupported.")
        }
        guard NSImage(contentsOf: resolved) != nil else {
            return failure("Image file could not be opened.")
        }
        return ProgramTicketImageAttachment(
            relativePath: relativePath,
            filename: fallbackName,
            accessibilityLabel: "Ticket attachment \(fallbackName)",
            state: .preview(resolved)
        )
    }

    private static func isDescendantOrFile(_ file: URL, in directory: URL) -> Bool {
        let filePath = file.standardizedFileURL.resolvingSymlinksInPath().path
        let directoryPath = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = directoryPath.hasSuffix("/") ? directoryPath : directoryPath + "/"
        return filePath.hasPrefix(prefix)
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// RR-566: why the task board can't start, in plain language. The Workspace
/// names it instead of loading for ever, and offers Finish setup.
enum WorkspaceSetupBlocker: Equatable {
    /// No usable Git: Apple's command line developer tools are missing.
    case developerTools
    /// RR-565's readiness model says setup isn't finished.
    case unfinishedSetup

    static let developerToolsMessage =
        "Relay's task board couldn't start because Apple's developer tools aren't installed."
    static let unfinishedSetupMessage =
        "Relay's task board couldn't start because Relay's setup isn't finished."
    static let serviceNotRespondingMessage =
        "Relay's task board couldn't start because its background service isn't responding."
    static let boardUnavailableMessage =
        "Relay's task board couldn't start because its general-tasks project isn't set up."
    static let finishSetupTitle = SetupGate.finishSetupLabel

    var message: String {
        switch self {
        case .developerTools: return Self.developerToolsMessage
        case .unfinishedSetup: return Self.unfinishedSetupMessage
        }
    }

    /// Nil while setup is finished. `setupUnfinished` is the app's Finish
    /// setup decision; the readiness snapshot says whether Git is the cause.
    static func resolve(_ snapshot: SetupReadinessSnapshot, setupUnfinished: Bool) -> WorkspaceSetupBlocker? {
        guard setupUnfinished else { return nil }
        switch snapshot.state(of: .git) {
        case .missing?, .failed?: return .developerTools
        default: return .unfinishedSetup
        }
    }
}

/// One dashboard fetch. A refresh for a board write that just landed skips
/// the daemon's ready sweep (RR-471).
struct ProgramBoardDashboardRequest: Equatable {
    let repoPaths: [String]
    let sweepsReadyTickets: Bool
}

@Observable
final class ProgramBoardViewModel {
    var snapshot: ProgramDashboardSnapshot?
    var projectPaths: [String] = []
    var reloadState: ProgramBoardReloadState = .idle
    /// RR-569: false until a usable Git exists; the board then says it is
    /// still setting up and asks the daemon for nothing.
    private(set) var gitReady = true
    /// RR-622: every reload asks on the main thread, so this never probes.
    @ObservationIgnored var gitAvailability: () -> Bool = { RelayGit.isAvailableWithoutBlocking() }
    /// RR-566: what keeps the board from starting, read when a load fails
    /// before the board has ever loaded.
    @ObservationIgnored var setupBlocker: () -> WorkspaceSetupBlocker? = { nil }
    /// RR-566: the current failure comes from unfinished setup, so it offers
    /// Finish setup.
    private(set) var setupBlocked = false
    @ObservationIgnored private var gitFailureRecorded = false
    var errorMessage: String?
    var isDiagnosticsExporting = false
    private(set) var workspaceIncidentID: String?
    private(set) var workspaceRetryAttempt = 0
    private(set) var supportBundlePreview: RelaySupportBundlePreview?
    var theme: ParticleFieldRenderer.Theme?
    var hasActiveSession = false
    var runningSessionPaths: [String] = []
    var sessionProvider: GeneralConfig.AgentProvider = .codex
    /// Projects whose tickets the board shows; empty means every project.
    private(set) var selectedProjectPaths: [String] = []
    /// The one selected project, or nil when none or several are selected.
    var selectedProjectPath: String? {
        selectedProjectPaths.count == 1 ? selectedProjectPaths[0] : nil
    }
    var selectedTicketDetail: ProgramTicketDetail?
    var selectedNoteDetail: ProgramBoardNoteDetail? {
        // RR-595: View note belongs to the note it opened from.
        didSet { if selectedNoteDetail?.item.id != oldValue?.item.id { viewedNoteID = nil } }
    }
    var selectedNoteRecoveryOffer: MeetingNoteRecoveryOffer?
    var noteRecoveryInFlight = false
    var noteRecoveryErrorMessage: String?
    var noteItems: [ProgramBoardNoteItem] = []
    var noteQuery = ""
    var notesLoading = false
    /// False until the first notes fetch finishes, so Notes shows a skeleton
    /// rather than an empty library while it loads.
    var notesLoaded = false
    /// Why the last notes refresh failed; shown above the library until one succeeds.
    var noteLoadErrorMessage: String?
    /// RR-549: the Notes chat, one conversation per note and one for the library.
    @ObservationIgnored let noteChat = NoteChatModel()
    /// RR-639: the Agents chat's model, whose mic the Notes chats dictate with.
    @ObservationIgnored var chatDictation: AgentChatModel?
    var noteCaptureSnapshot = MeetingNoteCoordinatorSnapshot(
        phase: .idle,
        noteID: nil,
        project: nil,
        liveHypothesisCount: 0,
        durableSegmentCount: 0,
        syncState: nil,
        errorMessage: nil
    )
    /// RR-595: the open note whose full text View note shows.
    var viewedNoteID: String?
    var spikeFollowupBatch: SpikeFollowupBatch?
    var creating: ProgramBoardCreateDraft?
    /// RR-622: why the last save of the open new-ticket draft failed.
    var creatingErrorMessage: String?
    var editing: ProgramBoardEditDraft?
    var editingErrorMessage: String?
    /// RR-622: the open draft's save that is waiting on the daemon. Closing
    /// or replacing the draft clears it, so a late answer lands on nothing.
    private(set) var ticketSaveToken: Int?
    var ticketSaveInFlight: Bool { ticketSaveToken != nil }
    @ObservationIgnored private var lastTicketSaveToken = 0
    /// RR-622: ticket changes shown before the daemon confirms them. A reload
    /// that lands meanwhile reapplies them, so a pending card never jumps back.
    @ObservationIgnored private var pendingTicketChanges: [ProgramBoardPendingTicketChange] = []
    @ObservationIgnored private var nextPendingTicketChangeID = 0
    var dragItemID: String?
    var dragTarget: ProgramBoardDropTarget?
    var dragPreview: ProgramBoardDragState?
    @ObservationIgnored private var dragSettleGeneration = 0
    /// RR-622: the centre of a ticket's mounted card on the board, by item
    /// id. The Workspace sets it: it owns the window the cards are in.
    @ObservationIgnored var workCardCenter: (String) -> CGPoint? = { _ in nil }
    var boardFrameInWindow: CGRect?
    var columnFrames: [ProgramBoardLane: CGRect] = [:]
    var isLoading: Bool { reloadState.isLoading }

    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var reloadInFlight = false
    /// The projects the in-flight reload fetches.
    @ObservationIgnored private var reloadProjectPaths: [String]?
    /// The readiness incident the in-flight reload reports to.
    @ObservationIgnored private var reloadAttempt: (incidentID: String, attempt: Int, correlationID: String)?
    @ObservationIgnored private var fetchDashboard: (ProgramBoardDashboardRequest) async throws -> ProgramDashboardSnapshot
    @ObservationIgnored private var fetchNotes: ([String]) async -> ProgramBoardNoteLoadResult = { _ in .empty }
    @ObservationIgnored private let diagnostics: RelayDiagnostics

    init(fetchDashboard: @escaping ([String]) async throws -> ProgramDashboardSnapshot, diagnostics: RelayDiagnostics = .shared) {
        self.fetchDashboard = { request in try await fetchDashboard(request.repoPaths) }
        self.diagnostics = diagnostics
    }

    init(
        fetchDashboardRequest: @escaping (ProgramBoardDashboardRequest) async throws -> ProgramDashboardSnapshot = { request in
            if ProjectRegistryV2Rollout.isEnabled(), request.repoPaths.isEmpty {
                return .empty()
            }
            return try await OrchestratorClient.fetchProgramDashboard(
                repoPaths: request.repoPaths,
                sweepsReadyTickets: request.sweepsReadyTickets
            )
        },
        diagnostics: RelayDiagnostics = .shared
    ) {
        self.fetchDashboard = fetchDashboardRequest
        self.diagnostics = diagnostics
    }

    convenience init(fetchDashboard: @escaping () async throws -> ProgramDashboardSnapshot) {
        self.init(fetchDashboard: { _ in try await fetchDashboard() })
    }

    deinit {
        reloadTask?.cancel()
    }

    func prepareForOpening() {
        // RR-471: a warm-up of these projects keeps running, and the opening
        // waits for it instead of fetching the board again.
        if !reloadInFlight || reloadProjectPaths != projectPaths {
            cancelReload()
            reloadState = .idle
        }
        errorMessage = nil
        supportBundlePreview = nil
        selectedTicketDetail = nil
        selectedNoteDetail = nil
        selectedNoteRecoveryOffer = nil
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = nil
        spikeFollowupBatch = nil
        creating = nil
        creatingErrorMessage = nil
        editing = nil
        editingErrorMessage = nil
        ticketSaveToken = nil
        endDrag()
    }

    var hasReloadInFlight: Bool {
        reloadInFlight
    }

    /// The reload another caller started, so a loading surface can wait on it.
    var inFlightReloadTask: Task<Void, Never>? {
        reloadInFlight ? reloadTask : nil
    }

    func cancelReload() {
        reloadTask?.cancel()
        reloadTask = nil
        reloadInFlight = false
        reloadProjectPaths = nil
        reloadAttempt = nil
    }

    /// RR-566: ends a load the Workspace has stopped waiting for, or one that
    /// cannot start, with the failure surface: the message, the incident,
    /// Retry and Export Diagnostics. A late answer to the dropped load is
    /// ignored; Retry fetches again.
    @MainActor
    func failLoad(_ message: String) {
        let attempt = reloadAttempt
        cancelReload()
        finishReload(errorMessage: message, attempt: attempt)
    }

    /// RR-569/RR-566: without Git the board asks the daemon for nothing and
    /// names the missing developer tools. A status poll records it once, not
    /// on every refresh; Retry records it again.
    private func gitUnavailable(recordsAgain: Bool) -> Task<Void, Never> {
        guard recordsAgain || !gitFailureRecorded else { return Task {} }
        gitFailureRecorded = true
        cancelReload()
        let attempt = beginWorkspaceAttempt()
        return Task { @MainActor [weak self] in
            self?.finishReload(
                errorMessage: WorkspaceSetupBlocker.developerToolsMessage,
                attempt: attempt,
                blocker: .developerTools
            )
        }
    }

    func setNoteFetcher(_ fetchNotes: @escaping ([String]) async -> ProgramBoardNoteLoadResult) {
        self.fetchNotes = fetchNotes
    }

    func setProjectScope(_ paths: [String], selectedProjectPath: String? = nil) {
        setProjectScope(paths, selectedProjectPaths: selectedProjectPath.map { [$0] } ?? [])
    }

    func setProjectScope(_ paths: [String], selectedProjectPaths: [String]) {
        let paths = ProgramBoardProjectPath.deduplicated(paths)
        let selectedProjectPaths = paths.filter {
            ProgramBoardProjectPath.contains(selectedProjectPaths, $0)
        }
        let scopeChanged = paths != projectPaths
        let selectionChanged = selectedProjectPaths != self.selectedProjectPaths
        guard scopeChanged || selectionChanged else { return }
        projectPaths = paths
        self.selectedProjectPaths = selectedProjectPaths
        if scopeChanged {
            snapshot = nil
            // A fetch of the previous projects must not land as this board.
            if reloadInFlight { cancelReload() }
        }
        if scopeChanged || selectionChanged {
            selectedTicketDetail = nil
            spikeFollowupBatch = nil
        }
    }

    @discardableResult
    func reloadIfIdle(inBackground: Bool, sweepsReadyTickets: Bool = true) -> Task<Void, Never>? {
        guard !reloadInFlight else { return nil }
        return inBackground ? refreshInBackground(sweepsReadyTickets: sweepsReadyTickets) : reload()
    }

    @discardableResult
    func reload() -> Task<Void, Never> {
        gitReady = gitAvailability()
        guard gitReady else { return gitUnavailable(recordsAgain: true) }
        gitFailureRecorded = false
        cancelReload()
        let attempt = beginWorkspaceAttempt()
        reloadAttempt = attempt
        reloadInFlight = true
        reloadState = .loading
        errorMessage = nil
        supportBundlePreview = nil
        let fetchDashboard = fetchDashboard
        let projectPaths = projectPaths
        reloadProjectPaths = projectPaths
        let task = Task { [weak self] in
            do {
                let snapshot = try await fetchDashboard(
                    ProgramBoardDashboardRequest(repoPaths: projectPaths, sweepsReadyTickets: true)
                )
                guard !Task.isCancelled else { return }
                await self?.finishReload(snapshot: snapshot, attempt: attempt)
            } catch {
                guard !Task.isCancelled else { return }
                let message = Self.reloadErrorMessage(for: error)
                await self?.finishReload(errorMessage: message, attempt: attempt)
            }
        }
        reloadTask = task
        return task
    }

    /// `sweepsReadyTickets: false` refreshes for a board write that landed;
    /// the daemon then skips its ready sweep of every project (RR-471).
    @discardableResult
    func refreshInBackground(sweepsReadyTickets: Bool = true) -> Task<Void, Never> {
        gitReady = gitAvailability()
        guard gitReady else { return gitUnavailable(recordsAgain: false) }
        gitFailureRecorded = false
        cancelReload()
        // A refresh of a healthy board opens no readiness incident; a failure
        // opens one and the next success closes it. The 10 s status poll
        // otherwise journaled a new started/ready incident each time (RR-440).
        let attempt = reloadState == .succeeded ? nil : beginWorkspaceAttempt()
        reloadAttempt = attempt
        reloadInFlight = true
        let fetchDashboard = fetchDashboard
        let projectPaths = projectPaths
        reloadProjectPaths = projectPaths
        let task = Task { [weak self] in
            do {
                let snapshot = try await fetchDashboard(
                    ProgramBoardDashboardRequest(
                        repoPaths: projectPaths,
                        sweepsReadyTickets: sweepsReadyTickets
                    )
                )
                guard !Task.isCancelled else { return }
                await self?.finishReload(snapshot: snapshot, attempt: attempt)
            } catch {
                guard !Task.isCancelled else { return }
                let message = Self.reloadErrorMessage(for: error)
                await self?.finishReload(errorMessage: message, attempt: attempt)
            }
        }
        reloadTask = task
        return task
    }

    static func reloadErrorMessage(for error: Error) -> String {
        if OrchestratorClient.isTransientDaemonConnectionError(error) {
            return (
                "Relay Runner couldn’t reconnect to its local workspace service. "
                + "Try again, or reopen the app if the problem continues."
            )
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func beginWorkspaceAttempt() -> (incidentID: String, attempt: Int, correlationID: String) {
        let incidentID = workspaceIncidentID ?? RelayDiagnostics.makeIncidentID()
        let attempt = workspaceIncidentID == nil ? 1 : workspaceRetryAttempt + 1
        let correlationID = UUID().uuidString.lowercased()
        workspaceIncidentID = incidentID
        workspaceRetryAttempt = attempt
        diagnostics.record(
            process: "app",
            phase: "workspace_readiness",
            outcome: "started",
            incidentID: incidentID,
            retryAttempt: attempt,
            correlationID: correlationID
        )
        return (incidentID, attempt, correlationID)
    }

    var isAllSelected: Bool {
        selectedProjectPaths.isEmpty
    }

    /// Cards name their project unless the board is filtered to a single one.
    var showsProjectContext: Bool {
        selectedProjectPaths.count != 1
    }

    var selectedScopeTitle: String {
        switch selectedProjectPaths.count {
        case 0: return "All projects"
        case 1: return snapshot?.projectName(for: selectedProjectPaths[0]) ?? "Selected project"
        default: return "\(selectedProjectPaths.count) projects"
        }
    }

    /// Identifies the selection so lists reset their scroll and interaction state when it changes.
    var selectionScopeID: String {
        selectedProjectPaths.isEmpty ? "all" : selectedProjectPaths.sorted().joined(separator: ",")
    }

    func isProjectSelected(path: String) -> Bool {
        ProgramBoardProjectPath.contains(selectedProjectPaths, path)
    }

    var selectedSessionProjectPath: String? {
        guard let selectedProjectPath,
              snapshot?.containsProject(path: selectedProjectPath) == true else {
            return nil
        }
        return selectedProjectPath
    }

    var projectTargets: [ProgramBoardProjectTarget] {
        snapshot?.projects.compactMap { item in
            guard let path = clean(item.project?.path) else { return nil }
            let scopedPath = projectPaths.first {
                ProgramBoardProjectPath.matches($0, path)
            } ?? path
            return ProgramBoardProjectTarget(
                name: clean(item.project?.name) ?? path,
                path: scopedPath
            )
        } ?? []
    }

    func selectAllProjects() {
        selectedProjectPaths = []
    }

    /// Adds the project to the selection, or removes it when already selected.
    func toggleProject(path: String) {
        if isProjectSelected(path: path) {
            selectedProjectPaths.removeAll { ProgramBoardProjectPath.matches($0, path) }
        } else {
            selectedProjectPaths.append(path)
        }
        reconcileDetailsAfterSelectionChange()
    }

    func selectProject(path: String) {
        selectedProjectPaths = [path]
        reconcileDetailsAfterSelectionChange()
    }

    private func reconcileDetailsAfterSelectionChange() {
        let visible = { (projectPath: String?) -> Bool in
            self.selectedProjectPaths.isEmpty
                || ProgramBoardProjectPath.contains(self.selectedProjectPaths, projectPath)
        }
        if !visible(selectedTicketDetail?.identity?.projectPath) {
            selectedTicketDetail = nil
        }
        if !visible(editing?.identity.projectPath) {
            editing = nil
            editingErrorMessage = nil
        }
    }

    func ticketItems(in lane: ProgramBoardLane) -> [ProgramStatusItem] {
        snapshot?.ticketItems(in: lane, selectedProjectPaths: selectedProjectPaths) ?? []
    }

    var visibleNotes: [ProgramBoardNoteItem] {
        let query = noteQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return noteItems.filter { item in
            query.isEmpty || [item.title, item.card.metadata?.summary ?? "", item.code]
                .joined(separator: " ").localizedStandardContains(query)
        }.sorted(by: ProgramBoardNoteItem.newestFirst)
    }

    @MainActor
    func refreshNotes() async {
        guard !notesLoading else { return }
        notesLoading = true
        defer { notesLoading = false }
        let result = await fetchNotes([GlobalNoteStore.repositoryPath])
        guard !Task.isCancelled else { return }
        notesLoaded = true
        noteLoadErrorMessage = result.errorMessage
        guard result.errorMessage == nil else { return }
        noteItems = result.notes
        if let selectedNoteDetail {
            if let refreshed = noteItems.first(where: { $0.id == selectedNoteDetail.item.id }) {
                self.selectedNoteDetail = ProgramBoardNoteDetail(
                    item: refreshed,
                    transcript: selectedNoteDetail.transcript,
                    isLoading: selectedNoteDetail.isLoading,
                    errorMessage: selectedNoteDetail.errorMessage,
                    markdown: selectedNoteDetail.markdown
                )
            } else {
                self.selectedNoteDetail = nil
                selectedNoteRecoveryOffer = nil
                noteRecoveryInFlight = false
                noteRecoveryErrorMessage = nil
            }
        }
    }

    /// RR-595: the View note modal, shown only while that note is still open.
    var noteBodyModal: ProgramBoardNoteDetail? {
        guard let detail = selectedNoteDetail, detail.item.id == viewedNoteID else { return nil }
        return detail
    }

    /// Closes the View note modal; false when it is not open.
    @discardableResult
    func closeViewedDetail() -> Bool {
        guard noteBodyModal != nil else { return false }
        viewedNoteID = nil
        return true
    }

    func workItems(in lane: ProgramBoardLane) -> [ProgramBoardWorkItem] {
        ticketItems(in: lane).map(ProgramBoardWorkItem.ticket)
    }

    func selectTicket(_ item: ProgramStatusItem) {
        selectedNoteDetail = nil
        selectedNoteRecoveryOffer = nil
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = nil
        selectedTicketDetail = ProgramTicketDetail.load(item: item)
    }

    func clearSelectedTicket() {
        selectedTicketDetail = nil
    }

    /// RR-593: a deleted note leaves its list and columns at once, before the
    /// library reloads.
    func removeNote(id: String) {
        noteItems.removeAll { $0.id == id }
    }

    func beginNoteDetail(_ item: ProgramBoardNoteItem) {
        selectedTicketDetail = nil
        selectedNoteRecoveryOffer = nil
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = nil
        selectedNoteDetail = ProgramBoardNoteDetail(
            item: item,
            transcript: nil,
            isLoading: true,
            errorMessage: nil
        )
    }

    func finishNoteDetail(_ response: RelayProjectNoteResponse, for item: ProgramBoardNoteItem) {
        guard selectedNoteDetail?.item.id == item.id else { return }
        selectedNoteDetail = ProgramBoardNoteDetail(item: item, response: response)
    }

    func failNoteDetail(_ message: String, for item: ProgramBoardNoteItem) {
        guard selectedNoteDetail?.item.id == item.id else { return }
        selectedNoteDetail = ProgramBoardNoteDetail(
            item: item,
            transcript: nil,
            isLoading: false,
            errorMessage: message
        )
    }

    func bindRecoveryOffers(
        _ offers: [MeetingNoteRecoveryOffer],
        to item: ProgramBoardNoteItem
    ) {
        guard selectedNoteDetail?.item.id == item.id else { return }
        selectedNoteRecoveryOffer = Self.recoveryOffer(for: item, in: offers)
    }

    static func recoveryOffer(
        for item: ProgramBoardNoteItem,
        in offers: [MeetingNoteRecoveryOffer]
    ) -> MeetingNoteRecoveryOffer? {
        offers.first { offer in
            offer.noteID == (item.card.legacyRecovery?.noteID ?? item.card.noteID)
                && offer.project.expectedProjectID == (item.card.legacyRecovery?.projectID ?? item.card.projectID)
                && ProgramBoardProjectPath.matches(
                    offer.project.repositoryPath,
                    item.card.legacyRecovery?.repositoryPath ?? item.projectPath
                )
        }
    }

    func beginNoteRecovery() -> Bool {
        guard selectedNoteRecoveryOffer != nil, !noteRecoveryInFlight else { return false }
        noteRecoveryInFlight = true
        noteRecoveryErrorMessage = nil
        return true
    }

    func finishNoteRecovery(snapshot: MeetingNoteCoordinatorSnapshot) {
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = nil
        noteCaptureSnapshot = snapshot
        if snapshot.phase == .saved {
            selectedNoteRecoveryOffer = nil
        }
    }

    func failNoteRecovery(_ message: String) {
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = message
    }

    func clearSelectedNote() {
        selectedNoteDetail = nil
        selectedNoteRecoveryOffer = nil
        noteRecoveryInFlight = false
        noteRecoveryErrorMessage = nil
    }

    func beginCreate(in lane: ProgramBoardLane) {
        guard !projectTargets.isEmpty else { return }
        creating = ProgramBoardCreateDraft(
            lane: lane,
            selectedProjectPath: selectedProjectPath
        )
        creatingErrorMessage = nil
        ticketSaveToken = nil
        selectedTicketDetail = nil
        editing = nil
    }

    func cancelCreate() {
        creating = nil
        creatingErrorMessage = nil
        ticketSaveToken = nil
    }

    /// RR-622: the open draft's save started. Nil while one is already
    /// waiting, so a second press of Save writes nothing twice.
    func beginTicketSave() -> Int? {
        guard ticketSaveToken == nil, creating != nil || editing != nil else { return nil }
        lastTicketSaveToken += 1
        ticketSaveToken = lastTicketSaveToken
        creatingErrorMessage = nil
        editingErrorMessage = nil
        return lastTicketSaveToken
    }

    /// RR-622: the draft stays open with its text, and says why it was not saved.
    func reportCreateFailure(_ message: String) {
        ticketSaveToken = nil
        creatingErrorMessage = message
    }

    func beginEdit(item: ProgramStatusItem) {
        beginEdit(detail: ProgramTicketDetail.load(item: item))
    }

    func beginEdit(detail: ProgramTicketDetail) {
        selectedTicketDetail = detail
        creating = nil
        editingErrorMessage = nil
        ticketSaveToken = nil
        guard detail.item.isProgramBoardEditable else {
            editing = nil
            return
        }
        editing = ProgramBoardEditPolicy.draft(from: detail)
    }

    func cancelEdit() {
        editing = nil
        editingErrorMessage = nil
        ticketSaveToken = nil
    }

    func reportEditFailure(_ message: String) {
        ticketSaveToken = nil
        editingErrorMessage = message
    }

    func createRequest(
        selectedProjectPath: String?,
        title: String,
        description: String,
        executionMode: Ticket.ExecutionMode = .implementation,
        imageURLs: [URL] = []
    ) -> ProgramBoardCreateRequest? {
        guard let creating else { return nil }
        return ProgramBoardCreatePolicy.request(
            draft: creating,
            selectedProjectPath: selectedProjectPath,
            title: title,
            description: description,
            executionMode: executionMode,
            imageURLs: imageURLs,
            projects: projectTargets
        )
    }

    func editRequest(
        title: String,
        status: Ticket.Status,
        priority: Ticket.Priority,
        executionMode: Ticket.ExecutionMode? = nil,
        description: String,
        acceptanceCriteria: String,
        imageURLs: [URL] = []
    ) -> ProgramBoardEditRequest? {
        guard let editing else { return nil }
        return ProgramBoardEditPolicy.request(
            draft: editing,
            title: title,
            status: status,
            priority: priority,
            executionMode: executionMode ?? editing.executionMode,
            description: description,
            acceptanceCriteria: acceptanceCriteria,
            imageURLs: imageURLs
        )
    }

    func dropRequest(
        for item: ProgramStatusItem,
        sourceLane: ProgramBoardLane,
        targetLane: ProgramBoardLane
    ) -> ProgramBoardDropRequest? {
        ProgramBoardDropPolicy.request(for: item, sourceLane: sourceLane, targetLane: targetLane)
    }

    func dropTarget(
        at location: CGPoint,
        for item: ProgramStatusItem,
        sourceLane: ProgramBoardLane
    ) -> ProgramBoardDropTarget? {
        guard let (lane, _) = columnFrames.first(where: { $0.value.contains(location) }) else {
            return nil
        }
        return ProgramBoardDropTarget(
            lane: lane,
            isValid: dropRequest(for: item, sourceLane: sourceLane, targetLane: lane) != nil
        )
    }

    func updateBoardFrameInWindow(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        boardFrameInWindow = frame
    }

    func boardLocation(fromWindowLocation location: CGPoint) -> CGPoint? {
        guard let boardFrameInWindow,
              boardFrameInWindow.width > 0,
              boardFrameInWindow.height > 0 else {
            return nil
        }
        return CGPoint(
            x: location.x - boardFrameInWindow.minX,
            y: boardFrameInWindow.maxY - location.y
        )
    }

    func beginDrag(
        item: ProgramStatusItem,
        sourceLane: ProgramBoardLane,
        location: CGPoint,
        startLocation: CGPoint? = nil,
        cardCenterOffset: CGSize,
        target: ProgramBoardDropTarget?
    ) {
        dragSettleGeneration += 1
        dragItemID = item.id
        dragTarget = target
        dragPreview = ProgramBoardDragState(
            item: item,
            sourceLane: sourceLane,
            location: location,
            cardCenterOffset: cardCenterOffset,
            originCenter: startLocation.map {
                CGPoint(x: $0.x + cardCenterOffset.width, y: $0.y + cardCenterOffset.height)
            }
        )
    }

    func updateDrag(location: CGPoint, target: ProgramBoardDropTarget?) {
        // A card the pointer has let go of no longer follows it.
        guard dragItemID != nil else { return }
        dragPreview?.location = location
        if dragTarget != target {
            dragTarget = target
        }
    }

    func endDrag() {
        dragSettleGeneration += 1
        dragItemID = nil
        dragTarget = nil
        dragPreview = nil
    }

    /// RR-622: how long a released card takes to reach its place.
    static let dragSettleDuration: TimeInterval = RelayMotion.changeDuration

    /// RR-622: the pointer let go. The drag is over, and its card stays up
    /// where it was released until `settleDrag` takes it to its place.
    func releaseDrag() {
        dragItemID = nil
        dragTarget = nil
    }

    /// RR-622: a released card travels to `center`, where it now sits in the
    /// lane it was dropped on, or with no `center` back to where the drag
    /// began, and goes once it has arrived. Call it inside the animation the
    /// card should travel with.
    func settleDrag(to center: CGPoint?) {
        guard dragItemID == nil, var drag = dragPreview, !drag.isSettling,
              let destination = center ?? drag.originCenter else {
            endDrag()
            return
        }
        drag.isSettling = true
        drag.location = CGPoint(
            x: destination.x - drag.cardCenterOffset.width,
            y: destination.y - drag.cardCenterOffset.height
        )
        dragPreview = drag
        dragSettleGeneration += 1
        let generation = dragSettleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dragSettleDuration) { [weak self] in
            // A drag that began meanwhile is not this one's to end.
            guard let self, self.dragSettleGeneration == generation else { return }
            self.endDrag()
        }
    }

    /// RR-622: the centre of a ticket's card once it is laid out in `lane`,
    /// on the board; nil while the card is still mounted in the lane it
    /// left. The lane may have scrolled the card out of sight, so the answer
    /// stays inside that lane's column.
    func settledCardCenter(itemID: String, lane: ProgramBoardLane) -> CGPoint? {
        guard let center = workCardCenter(itemID),
              let column = columnFrames[lane], column.height > 0,
              (column.minX...column.maxX).contains(center.x) else {
            return nil
        }
        return CGPoint(x: center.x, y: min(max(center.y, column.minY), column.maxY))
    }

    func reportDropFailure(_ message: String) {
        errorMessage = message
    }

    /// RR-622: a ticket write failed after its view had closed or moved on.
    func reportTicketFailure(_ message: String) {
        errorMessage = message
    }

    /// RR-622: shows the card in `lane` (nil removes it) before the daemon
    /// confirms the write. Returns the token that settles or reverts it.
    func beginPendingTicketChange(
        ticketID: String,
        projectPath: String,
        lane: ProgramBoardLane?
    ) -> Int? {
        guard let snapshot,
              let item = snapshot.ticketItem(ticketID: ticketID, projectPath: projectPath),
              let originalLane = snapshot.lane(ofTicketID: ticketID, projectPath: projectPath) else {
            return nil
        }
        nextPendingTicketChangeID += 1
        let change = ProgramBoardPendingTicketChange(
            id: nextPendingTicketChangeID,
            ticketID: ticketID,
            projectPath: projectPath,
            item: item,
            originalLane: originalLane,
            lane: lane
        )
        pendingTicketChanges.append(change)
        self.snapshot = change.applied(to: snapshot)
        return change.id
    }

    /// The daemon answered; the caller applies the saved ticket itself.
    func settlePendingTicketChange(_ id: Int?) {
        pendingTicketChanges.removeAll { $0.id == id }
    }

    /// The write failed: the card goes back to the lane it came from.
    func revertPendingTicketChange(_ id: Int?) {
        guard let index = pendingTicketChanges.firstIndex(where: { $0.id == id }) else { return }
        let change = pendingTicketChanges.remove(at: index)
        snapshot = snapshot?.placingTicketItem(
            change.item,
            ticketID: change.ticketID,
            projectPath: change.projectPath,
            in: change.originalLane
        )
    }

    func applyTicket(_ ticket: Ticket, projectPath: String) {
        let projectName = snapshot?.projectName(for: projectPath)
        snapshot = snapshot?.upsertingTicket(
            ticket,
            projectPath: projectPath,
            projectName: projectName
        )
        if selectedTicketDetail?.identity?.ticketID == ticket.id,
           ProgramBoardProjectPath.matches(
               selectedTicketDetail?.identity?.projectPath,
               projectPath
           ),
           let refreshedItem = snapshot?.ticketItem(ticketID: ticket.id, projectPath: projectPath) {
            selectedTicketDetail = ProgramTicketDetail.load(item: refreshedItem)
        }
    }

    func removeTicket(ticketID: String, projectPath: String) {
        snapshot = snapshot?.removingTicket(ticketID: ticketID, projectPath: projectPath)
        if selectedTicketDetail?.identity?.ticketID == ticketID,
           ProgramBoardProjectPath.matches(
               selectedTicketDetail?.identity?.projectPath,
               projectPath
           ) {
            selectedTicketDetail = nil
        }
    }

    @MainActor
    private func finishReload(
        snapshot: ProgramDashboardSnapshot,
        attempt: (incidentID: String, attempt: Int, correlationID: String)?
    ) {
        let snapshot = pendingTicketChanges.reduce(snapshot) { $1.applied(to: $0) }
        // Observation notifies on every assignment, so an unchanged poll
        // result must not re-render the board (RR-440).
        if self.snapshot != snapshot {
            self.snapshot = snapshot
        }
        if selectedProjectPaths.contains(where: { !snapshot.containsProject(path: $0) }) {
            selectedProjectPaths = selectedProjectPaths.filter { snapshot.containsProject(path: $0) }
        }
        if let creating {
            if projectTargets.isEmpty {
                self.creating = nil
            } else if let path = creating.selectedProjectPath, !snapshot.containsProject(path: path) {
                self.creating = nil
            }
        }
        if let selectedTicketDetail {
            if let refreshedItem = snapshot.ticketItem(matching: selectedTicketDetail.id) {
                let refreshed = ProgramTicketDetail.load(item: refreshedItem)
                if refreshed != selectedTicketDetail {
                    self.selectedTicketDetail = refreshed
                }
            } else {
                self.selectedTicketDetail = nil
            }
        }
        if reloadState != .succeeded {
            reloadState = .succeeded
        }
        if errorMessage != nil {
            errorMessage = nil
        }
        if setupBlocked {
            setupBlocked = false
        }
        reloadTask = nil
        reloadInFlight = false
        reloadProjectPaths = nil
        if let attempt {
            diagnostics.record(
                process: "app",
                phase: "workspace_readiness",
                outcome: "ready",
                incidentID: attempt.incidentID,
                retryAttempt: attempt.attempt,
                correlationID: attempt.correlationID
            )
            workspaceIncidentID = nil
            workspaceRetryAttempt = 0
        }
        if supportBundlePreview != nil {
            supportBundlePreview = nil
        }
    }

    @MainActor
    private func finishReload(
        errorMessage: String,
        attempt: (incidentID: String, attempt: Int, correlationID: String)?,
        blocker: WorkspaceSetupBlocker? = nil
    ) {
        let attempt = attempt ?? beginWorkspaceAttempt()
        // RR-566: before the board has ever loaded, unfinished setup is the
        // reason to name, and the failure offers Finish setup.
        let blocker = blocker ?? (snapshot == nil ? setupBlocker() : nil)
        setupBlocked = blocker != nil
        let errorMessage = blocker?.message ?? errorMessage
        let displayedMessage = "\(errorMessage) Incident \(attempt.incidentID)."
        self.errorMessage = displayedMessage
        reloadState = .failed(displayedMessage)
        reloadTask = nil
        reloadInFlight = false
        reloadProjectPaths = nil
        diagnostics.record(
            process: "app",
            phase: "workspace_readiness",
            outcome: "failed",
            incidentID: attempt.incidentID,
            retryAttempt: attempt.attempt,
            correlationID: attempt.correlationID,
            summary: errorMessage
        )
        supportBundlePreview = diagnostics.preview()
    }
}

extension String {
    var displayLabel: String {
        replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    var programStateKey: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }
}

private func cleanedProgramValue(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? nil : trimmed
}

private func clean(_ value: String?) -> String? {
    cleanedProgramValue(value)
}

fileprivate struct ProgramTicketLaneSortKey {
    let modifiedAt: Date?
    let ticketNumber: Int
    let id: String
    let title: String

    func comesBefore(_ other: ProgramTicketLaneSortKey) -> Bool {
        if let modifiedAt, let otherModifiedAt = other.modifiedAt, modifiedAt != otherModifiedAt {
            return modifiedAt > otherModifiedAt
        }
        if ticketNumber != other.ticketNumber {
            return ticketNumber > other.ticketNumber
        }
        if id != other.id {
            return id > other.id
        }
        return title.localizedStandardCompare(other.title) == .orderedAscending
    }
}

extension ProgramStatusItem {
    fileprivate var ticketLaneSortKey: ProgramTicketLaneSortKey {
        let id = ticketID ?? ""
        let number: Int
        if let dash = id.lastIndex(of: "-"),
           let parsed = Int(id[id.index(after: dash)...]) {
            number = parsed
        } else {
            number = .min
        }
        return ProgramTicketLaneSortKey(
            modifiedAt: ticketModifiedAt,
            ticketNumber: number,
            id: id,
            title: title ?? ""
        )
    }

    var isAwaitingMerge: Bool {
        programStateKeys.contains("awaiting_merge")
    }

    var isVerificationBlocked: Bool {
        programStateKeys.contains(Ticket.Status.verificationBlocked.rawValue)
    }

    var isIntegrationBlocked: Bool {
        programStateKeys.contains("integration_blocked")
    }

    var hasActiveWorker: Bool {
        programStateKeys.contains("active")
    }

    var activeWorkerBadgeLabel: String? {
        guard hasActiveWorker else { return nil }
        if let activity = cleanedProgramValue(activity) {
            return activity
        }
        for state in [runState, status, ticketState] {
            guard let state = cleanedProgramValue(state) else { continue }
            return state.programStateKey == "active" ? "Running" : state.displayLabel
        }
        return "Running"
    }

    var programCardMetadataParts: [String] {
        [
            cleanedProgramValue(ticketID) ?? "No ticket",
            ticketCreatedAt.map(ProgramBoardDate.label),
        ].compactMap { $0 }
    }

    /// RR-622: what VoiceOver reads for a ticket card: its id and date, its
    /// title, then anything wrong with it and what its agent is doing.
    var programCardAccessibilityLabel: String {
        var parts = programCardMetadataParts
        parts.append(cleanedProgramValue(title) ?? "Untitled work")
        if let issue = programCardIssue {
            parts.append("\(issue.title): \(issue.detail)")
        }
        if let activity = programAgentActivityLine {
            parts.append("Agent activity: \(activity)")
        }
        return parts.joined(separator: ", ")
    }

    /// What a ticket card's danger pill names, or nil when nothing is wrong.
    /// A blocked verification or integration outranks waiting on another
    /// ticket, which outranks a failed run's error.
    var programCardIssue: ProgramCardIssue? {
        if isVerificationBlocked {
            return ProgramCardIssue(title: "Verification", detail: visibleLastError ?? "Verification blocked")
        }
        if isIntegrationBlocked {
            return ProgramCardIssue(title: "Integration", detail: visibleLastError ?? "Integration blocked")
        }
        if !blockedBy.isEmpty {
            return ProgramCardIssue(title: "Dependency", detail: "Waiting on \(blockedBy.joined(separator: ", "))")
        }
        if let error = visibleLastError {
            return ProgramCardIssue(title: "Error", detail: error)
        }
        return nil
    }

    var programAgentActivityLine: String? {
        if let activity = cleanedProgramValue(activity),
           hasActiveWorker || isAwaitingMerge {
            return activity
        }
        return hasActiveWorker ? "Running" : nil
    }

    var isProgramBoardDraggable: Bool {
        project?.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false &&
            ticketID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false &&
            !hasActiveWorker &&
            !isAwaitingMerge &&
            !isIntegrationBlocked &&
            !isVerificationBlocked
    }

    var isProgramBoardDone: Bool {
        programStateKeys.contains(Ticket.Status.done.rawValue)
    }

    var showsProgramBoardEditButton: Bool {
        !isProgramBoardDone
    }

    var isProgramBoardEditable: Bool {
        showsProgramBoardEditButton && ProgramTicketIdentity(item: self) != nil
    }

    private var programStateKeys: [String] {
        [status, runState, ticketState].compactMap { $0?.programStateKey }
    }

}
