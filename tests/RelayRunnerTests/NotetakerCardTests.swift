import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-639: the Notetaker's open note is a card over the right panel with
/// three actions, and its chats look like the Agents chat. Set
/// RELAY_NOTES_RENDER_DIR to export the page's states as PNGs for visual QA.
@MainActor
final class NotetakerCardTests: XCTestCase {
    // MARK: Actions

    func testACompletedNoteShowsOnlyCopyNoteCopyTranscriptAndDelete() {
        let stop = ProgramNoteAction.showsStop(isCurrentCapture: false, phase: .idle)
        let resume = ProgramNoteAction.showsResume(hasRecoveryOffer: false, isCurrentCapture: false, phase: .idle)
        XCTAssertEqual(ProgramNoteAction.actions(showsStop: stop, showsResume: resume),
                       [.copyNote, .copyTranscript, .delete])
        // A finished capture of the same note has nothing to stop.
        XCTAssertFalse(ProgramNoteAction.showsStop(isCurrentCapture: true, phase: .saved))
    }

    func testARecordingNoteAddsStop() {
        let stop = ProgramNoteAction.showsStop(isCurrentCapture: true, phase: .recording)
        let resume = ProgramNoteAction.showsResume(hasRecoveryOffer: false, isCurrentCapture: true, phase: .recording)
        XCTAssertEqual(ProgramNoteAction.actions(showsStop: stop, showsResume: resume),
                       [.copyNote, .copyTranscript, .delete, .stop])
        // Another note's capture puts no Stop on this one.
        XCTAssertFalse(ProgramNoteAction.showsStop(isCurrentCapture: false, phase: .recording))
        XCTAssertFalse(ProgramNoteAction.showsStop(isCurrentCapture: true, phase: .cancelling))
    }

    func testAPausedRecoveredNoteAddsStopAndResume() {
        let stop = ProgramNoteAction.showsStop(isCurrentCapture: true, phase: .paused)
        let resume = ProgramNoteAction.showsResume(hasRecoveryOffer: true, isCurrentCapture: true, phase: .paused)
        XCTAssertEqual(ProgramNoteAction.actions(showsStop: stop, showsResume: resume),
                       [.copyNote, .copyTranscript, .delete, .stop, .resume])
        XCTAssertFalse(ProgramNoteAction.showsResume(hasRecoveryOffer: false, isCurrentCapture: true, phase: .paused))
    }

    // MARK: Card

    func testOpeningANoteShowsTheCardAndClosingReturnsToTheLibraryChat() {
        let model = ProgramBoardViewModel(fetchDashboard: { .empty() })
        let first = Self.note(number: 19, title: "Relay Runner Synthetic Transcript Validation", summary: Self.shortSummary)
        let second = Self.note(number: 18, title: "Phrases Before Display Sleep and After Wake", summary: Self.shortSummary)
        XCTAssertNil(model.selectedNoteDetail, "No card: the panel chats with the library")
        model.beginNoteDetail(first)
        XCTAssertEqual(model.selectedNoteDetail?.item.id, first.id, "The card shows the note")
        model.beginNoteDetail(second)
        XCTAssertEqual(model.selectedNoteDetail?.item.id, second.id, "Picking another note swaps the card")
        model.clearSelectedNote()
        XCTAssertNil(model.selectedNoteDetail, "Closing returns to the library chat")
    }

    func testTheCardSitsInsideThePanelAndItsSummaryHasTheHeadersShare() {
        XCTAssertEqual(ProgramNoteCardStyle.inset, 8)
        XCTAssertEqual(ProgramNoteCardStyle.cornerRadius, 14)
        XCTAssertEqual(ProgramNoteCardStyle.closeInset, 12)
        XCTAssertEqual(ProgramNoteCardStyle.summaryMaxHeight(cardHeight: 600),
                       600 * 0.4 - ProgramNoteCardStyle.titleBlockHeight)
        XCTAssertEqual(ProgramNoteCardStyle.meta(code: "N19", createdAt: "2026-09-25T10:00:00Z"), "N19 · 25 Sep 2026")
    }

    func testNoteChatRowsUseTheAgentsChatRoles() {
        let question = NoteChatMessage(role: .user, text: "Who owns the drift fix?")
        let answer = NoteChatMessage(role: .assistant, text: "Matt.")
        XCTAssertEqual(question.chatRow.role, .user)
        XCTAssertEqual(question.chatRow.userMeta(time: "4:03 pm"), "You · 4:03 pm")
        XCTAssertEqual(answer.chatRow.role, .agent)
        XCTAssertEqual(answer.chatRow.id, answer.id)
        XCTAssertEqual(answer.chatRow.date, answer.date)
    }

    // MARK: Dictation

    private final class FakeEngine: AgentChatDictationSource {
        var dictationUnavailableReason: String?
        var isDictating = false
        var dictationTranscript = ""
        var dictationLevel: Float = 0
        func beginDictation() -> Bool { isDictating = true; return true }
        func endDictation() { isDictating = false }
    }

    func testDictationFillsANoteChatsBoxAndOnlyOneDictatesAtATime() {
        let engine = FakeEngine()
        let agents = AgentChatModel(store: AgentChatStore(directory: nil),
                                    modeStore: WorkspaceTerminalModeStore(defaults: UserDefaults(suiteName: "rr639-dictation")!))
        agents.dictationSource = { (engine, nil) }
        agents.syncDictation()
        let chat = NoteChatModel()
        chat.setDraft("About", for: .library)
        let box = AgentChatDictationBox(read: { chat.conversation(for: .library).draft },
                                        write: { chat.setDraft($0, for: .library) })
        agents.toggleDictation(box: "notes", box, selection: nil)
        XCTAssertTrue(agents.dictation.isListening(to: .box("notes")))
        XCTAssertFalse(agents.dictation.isListening(for: .puck))
        engine.dictationTranscript = "the release date"
        agents.syncDictation()
        XCTAssertEqual(chat.conversation(for: .library).draft, "About the release date")
        XCTAssertNil(agents.drafts[.puck], "No agent's box takes the words")

        // The Agents chat's mic only stops the dictation in progress.
        agents.toggleDictation(for: .puck, selection: nil)
        XCTAssertFalse(agents.dictation.isListening(for: .puck))
        agents.syncDictation()
        XCTAssertFalse(agents.dictation.isActive)
        XCTAssertEqual(chat.conversation(for: .library).draft, "About the release date")
    }

    // MARK: Renders (Figma 01 to 04)

    func testRenderNotetakerStates() throws {
        guard ProcessInfo.processInfo.environment["RELAY_NOTES_RENDER_DIR"] != nil else {
            throw XCTSkip("Set RELAY_NOTES_RENDER_DIR to export the Notetaker states")
        }
        let short = Self.note(number: 19, title: "Relay Runner Synthetic Transcript Validation", summary: Self.shortSummary)
        let long = Self.note(number: 18, title: "Phrases Before Display Sleep and After Wake", summary: Self.longSummary)
        let live = Self.note(number: 20, title: "Weekly sync", summary: nil, state: .recording)
        let notes = [live, short, long,
                     Self.note(number: 16, title: "Throwback game impressions and audio checks", summary: nil),
                     Self.note(number: 15, title: "Microphone and Computer Audio Check", summary: nil)]

        // 01: no note selected.
        let library = Self.board(notes)
        try export(Self.page(library), as: "01-no-note-selected")

        // 02: a note open, short and long summaries.
        let open = Self.board(notes)
        Self.open(short, in: open)
        try export(Self.page(open), as: "02-note-open-short-summary")
        let longOpen = Self.board(notes)
        Self.open(long, in: longOpen)
        try export(Self.page(longOpen), as: "02-note-open-long-summary")

        // A note being captured: Stop shows.
        let capturing = Self.board(notes)
        capturing.noteCaptureSnapshot = MeetingNoteCoordinatorSnapshot(
            phase: .recording, noteID: live.card.noteID,
            project: MeetingNoteProjectBinding(repositoryPath: live.projectPath, expectedProjectID: nil, provider: nil),
            liveHypothesisCount: 0, durableSegmentCount: 3, syncState: nil, errorMessage: nil
        )
        Self.open(live, in: capturing)
        try export(Self.page(capturing), as: "02-note-open-live-capture")

        // 03: the library chat while an answer is coming.
        let asking = Self.board(notes)
        let releaseAnswer = "Two notes cover it. On 24 Sep you agreed to ship 0.9 on 3 Oct, and on 25 Sep that date held, as long as the timestamp drift is fixed first."
        Self.seed(asking.noteChat, scope: .library, [
            ("What did we decide about the release date across this week's meetings?", releaseAnswer),
        ])
        asking.noteChat.setAnswer { _, _ in
            try await Task.sleep(for: .seconds(60))
            return ""
        }
        asking.noteChat.setDraft("Who owns the drift fix?", for: .library)
        asking.noteChat.send(in: .library)
        try export(Self.page(asking), as: "03-asking-about-all-notes")

        // 04: a note's conversation.
        let noteChat = Self.board(notes)
        Self.open(short, in: noteChat)
        Self.seed(noteChat.noteChat, scope: .note(noteID: short.card.noteID, projectPath: short.projectPath), [
            ("Which two action items did the summary miss?",
             "Matt was to file the drift bug against the capture session, and the long meeting test was to be rerun on the spare MacBook before Friday. Both come up about 28 minutes in."),
        ])
        try export(Self.page(noteChat), as: "04-asking-about-this-note")
    }

    // MARK: Fixtures

    private static let shortSummary = "We checked the synthetic transcripts against three real meetings. Speaker labels held up, but timestamps drift after about twenty minutes, and the summary missed two action items. Next: fix the drift in the capture session and rerun the long meeting test."
    private static let longSummary = Array(repeating: shortSummary, count: 7).joined(separator: "\n\n")

    private static func note(number: Int, title: String, summary: String?,
                             state: RelayProjectNoteRecordingState = .completed) -> ProgramBoardNoteItem {
        let id = "relay-N\(number)"
        let reference = RelayProjectNoteReference(
            path: ".orchestrator/notes/\(id).md", artifactRef: "refs/heads/relay/artifacts",
            commit: "commit-\(number)", revision: "revision-\(number)", historyReference: "history-\(number)",
            verified: true, catalogCommit: "catalog-\(number)"
        )
        var card = RelayProjectNoteCard(
            noteID: id, artifactID: "artifact-\(number)", projectID: "project",
            createdAt: "2026-09-25T10:00:00Z", updatedAt: "2026-09-25T10:32:00Z",
            recordingState: state, segmentCount: number, materialized: true, archivedAt: nil, reference: reference
        )
        card.metadata = RelayProjectNoteMetadata(
            title: title, summary: summary, origin: "generated", state: "ready", sourceSHA256: nil,
            generatedSourceSHA256: nil, provider: nil, model: nil, generatedAt: nil, errorCode: nil
        )
        card.globalCode = "N\(number)"
        return ProgramBoardNoteItem(card: card, projectName: "", projectPath: GlobalNoteStore.repositoryPath,
                                   sync: RelayProjectNoteSyncState(mode: "global", state: "synced", recovery: nil))
    }

    private static func board(_ notes: [ProgramBoardNoteItem]) -> ProgramBoardViewModel {
        let model = ProgramBoardViewModel(fetchDashboard: { .empty() })
        model.noteItems = notes
        model.notesLoaded = true
        return model
    }

    private static func open(_ note: ProgramBoardNoteItem, in model: ProgramBoardViewModel) {
        model.beginNoteDetail(note)
        model.selectedNoteDetail = ProgramBoardNoteDetail(
            item: note, transcript: "Matt: Let's start.", isLoading: false, errorMessage: nil, markdown: "# Note"
        )
    }

    /// Questions and their answers, as if asked earlier.
    private static func seed(_ chat: NoteChatModel, scope: NoteChatScope, _ turns: [(String, String)]) {
        for (question, answer) in turns {
            chat.setAnswer { _, _ in answer }
            chat.setDraft(question, for: scope)
            chat.send(in: scope)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
    }

    private static func page(_ model: ProgramBoardViewModel) -> NSWindow {
        let workspace = WorkspaceViewModel()
        workspace.isDetached = true
        workspace.configure(showsWorkTab: true, showsTerminalTab: true, showsSettingsTab: true, initialTab: .notes)
        let view = ProgramBoardOverlayView(
            model: model, workspace: workspace, settingsContent: nil, terminalContent: { _ in nil },
            onDismiss: {}, onWorkspaceTabChange: { _ in }, onRefresh: {},
            onStartSession: { _ in }, onEndSession: {},
            onCreateStart: { _ in }, onCreateCommit: { _ in }, onCreateCancel: {},
            onEditStart: { _ in }, onEditCommit: { _ in }, onEditCancel: {}, onDelete: { _ in },
            onSpikeFollowupStart: { _ in }, onSpikeFollowupReview: { _, _, _, _ in }, onSpikeFollowupClose: {},
            onDrop: { _, _, _ in }
        )
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        let size = NSSize(width: 1_330, height: 700)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        return window
    }

    private func export(_ window: NSWindow, as name: String) throws {
        defer { window.close() }
        guard let directory = ProcessInfo.processInfo.environment["RELAY_NOTES_RENDER_DIR"] else { return }
        let view = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("rr639-\(name).png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
}
