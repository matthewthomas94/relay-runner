import RelayRemoteKit
import RelayRemoteProtocol
import UIKit
import XCTest
@testable import RelayRemote

/// RR-670: the Notetaker tab's bodies, and what the open note does with the Mac.
@MainActor
final class NotetakerTabTests: XCTestCase {
    private let note = NoteEntry(id: "note-19", code: "N19", title: "Notetaker tab", startedAt: "2026-12-25T01:00:00Z",
                                 durationSeconds: 1920, recordingState: .completed)

    /// A Mac whose answers the test scripts, and what it was asked.
    private final class Mac {
        var detail: Result<NoteDetail, NotesFailure> = .success(NoteDetail(clientId: "", noteId: "note-19", summary: "Short.",
                                                                           hasMarkdown: true, hasTranscript: false))
        var text: Result<String, NotesFailure> = .success("# Note")
        var deletion: Result<Void, NotesFailure> = .success(())
        var answers: [Result<NoteAnswer, NotesFailure>] = []
        var deletes: [String] = []
        var asked: [[NoteTurn]] = []
        /// While true, an answer waits.
        var holds = false

        var service: NotesService {
            NotesService(detail: { _ in try self.detail.get() },
                         text: { _, _ in try self.text.get() },
                         delete: { self.deletes.append($0); try self.deletion.get() },
                         ask: { _, turns in
                             self.asked.append(turns)
                             while self.holds { try await Task.sleep(for: .milliseconds(2)) }
                             return try self.answers.removeFirst().get()
                         })
        }
    }

    private func answer(_ text: String, truncated: Bool? = nil) -> Result<NoteAnswer, NotesFailure> {
        .success(NoteAnswer(clientId: "", noteId: "note-19", text: text, truncated: truncated))
    }

    private func model(_ mac: Mac, pasteboard: UIPasteboard = .general) -> NotesModel {
        let model = NotesModel(pasteboard: pasteboard)
        model.service = mac.service
        return model
    }

    // MARK: The list

    func testThePhaseForEachFeed() {
        let list = NotesState(notes: [note])
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: nil)), .loading)
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: nil, isUnreachable: true)), .loading)
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: list)).kind, 1)
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: NotesState(notes: [], error: "No."))), .error("No."))
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: nil, unsupported: true)), .unsupported)
        var feed = NotesFeed(sample: nil)
        feed.appUnavailable = true
        XCTAssertEqual(NotetakerPhase(feed), .error(WorkspacePhase.appNotRunning))
    }

    func testAStaleListStaysAndSaysSoUnlessUnreachable() {
        let stale = NotesState(notes: [note], stale: true)
        XCTAssertTrue(NotesFeed(sample: stale).isStale)
        XCTAssertEqual(NotetakerPhase(NotesFeed(sample: stale)).kind, 1)
        XCTAssertFalse(NotesFeed(sample: stale, isUnreachable: true).isStale)
        XCTAssertFalse(NotesFeed(sample: NotesState(notes: [note])).isStale)
    }

    // MARK: Opening

    func testOpeningReadsTheSummaryAndAFailureCanBeTriedAgain() async {
        let mac = Mac()
        mac.detail = .failure(.noAnswer)
        let model = model(mac)
        model.open(note)
        await model.load()?.value
        XCTAssertTrue(model.isOpen)
        XCTAssertNil(model.detail)
        XCTAssertEqual(model.detailFailure, NotesFailure.noAnswer.message)
        mac.detail = .success(NoteDetail(clientId: "", noteId: "note-19", summary: "Now."))
        await model.load()?.value
        XCTAssertEqual(model.detail?.summary, "Now.")
        XCTAssertNil(model.detailFailure)
        // A later read that fails leaves the text on screen.
        mac.detail = .failure(.offline)
        await model.load()?.value
        XCTAssertEqual(model.detail?.summary, "Now.")
        XCTAssertNil(model.detailFailure)
    }

    // MARK: Copy

    func testCopyPutsTheWholeTextOnTheClipboard() async throws {
        let board = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("rr670-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: board.name) }
        let mac = Mac()
        let long = (0..<9000).map { "Line \($0): naïve café, 漢字 🎙️\n" }.joined()
        XCTAssertGreaterThan(long.utf8.count, 200 * 1024)
        let model = model(mac, pasteboard: board)
        model.open(note)
        for format in [NoteTextFormat.markdown, .transcript] {
            board.string = ""
            mac.text = .success(long + format.rawValue)
            let copying = model.copy(format)
            XCTAssertEqual(model.copies[format], .fetching)
            XCTAssertNil(model.copy(format), "one at a time")
            try await wait { model.copies[format] == .copied }
            XCTAssertEqual(board.string, long + format.rawValue)
            await copying?.value
            XCTAssertNil(model.copies[format], "Copied goes away by itself")
        }
    }

    func testAFailedCopySaysWhyAndLeavesTheClipboard() async throws {
        let board = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("rr670-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: board.name) }
        board.string = "mine"
        let mac = Mac()
        mac.text = .failure(.refused("That note has no transcript yet."))
        let model = model(mac, pasteboard: board)
        model.open(note)
        await model.copy(.transcript)?.value
        XCTAssertEqual(model.notice, "That note has no transcript yet.")
        XCTAssertEqual(board.string, "mine")
        // A copy that arrives after the note was closed is not pasted over the clipboard.
        mac.text = .success("late")
        let late = model.copy(.markdown)
        model.close()
        await late?.value
        XCTAssertEqual(board.string, "mine")
    }

    // MARK: Delete

    func testOnlyASecondPressWithinFourSecondsConfirms() {
        let start = Date(timeIntervalSince1970: 1_000)
        var confirmation = TwoStepConfirmation()
        XCTAssertFalse(confirmation.press(at: start), "the first press deletes nothing")
        XCTAssertTrue(confirmation.isArmed)
        XCTAssertTrue(confirmation.press(at: start.addingTimeInterval(3.9)))
        XCTAssertFalse(confirmation.isArmed)
        XCTAssertFalse(confirmation.press(at: start))
        XCTAssertFalse(confirmation.press(at: start.addingTimeInterval(4)), "too late: it asks again")
        XCTAssertTrue(confirmation.press(at: start.addingTimeInterval(5)))
    }

    func testDeletingClosesTheSheetAndHidesTheNoteAtOnce() async {
        let mac = Mac()
        let model = model(mac)
        model.open(note)
        await model.delete()?.value
        XCTAssertEqual(mac.deletes, ["note-19"])
        XCTAssertFalse(model.isOpen)
        XCTAssertTrue(model.deleting.isEmpty)
        let feed = NotesFeed(sample: NotesState(notes: [note]))
        XCTAssertEqual(NotetakerPhase(feed, hiding: model.deleted), .list(NotesListing(NotesState(notes: []))))
    }

    func testARefusedDeleteKeepsTheNoteOpenAndSaysWhy() async {
        let mac = Mac()
        mac.deletion = .failure(.refused("Stop and save this note before deleting it."))
        let model = model(mac)
        model.open(note)
        await model.delete()?.value
        XCTAssertTrue(model.isOpen)
        XCTAssertEqual(model.notice, "Stop and save this note before deleting it.")
        XCTAssertTrue(model.deleted.isEmpty)
    }

    // MARK: Asking

    func testAQuestionShowsAtOnceAndTheNextOneCarriesIt() async throws {
        let mac = Mac()
        mac.holds = true
        mac.answers = [answer("From the dock."), answer("On the Mac.", truncated: true)]
        let model = model(mac)
        model.setDraft("  Where does it start?\n", for: note.id)
        let first = model.ask(note.id)
        XCTAssertEqual(model.conversation(note.id).messages.map(\.text), ["Where does it start?"])
        XCTAssertEqual(model.conversation(note.id).draft, "")
        XCTAssertTrue(model.conversation(note.id).isPending)
        model.setDraft("And then?", for: note.id)
        XCTAssertNil(model.ask(note.id), "Send is held while an answer is on its way")
        mac.holds = false
        await first?.value
        XCTAssertEqual(model.conversation(note.id).messages.map(\.text), ["Where does it start?", "From the dock."])
        XCTAssertFalse(model.conversation(note.id).isPending)

        await model.ask(note.id)?.value
        XCTAssertEqual(mac.asked.last, [NoteTurn(role: .user, text: "Where does it start?"),
                                        NoteTurn(role: .assistant, text: "From the dock."),
                                        NoteTurn(role: .user, text: "And then?")])
        XCTAssertEqual(model.conversation(note.id).messages.last?.isCut, true)
        // It lasts while the app runs, and is this note's alone.
        model.open(note)
        model.close()
        XCTAssertEqual(model.conversation(note.id).messages.count, 4)
        XCTAssertTrue(model.conversation("note-18").messages.isEmpty)
    }

    func testAFailedQuestionStaysAndCanBeAskedAgain() async {
        let mac = Mac()
        mac.answers = [.failure(.refused("No answer arrived in time. Try again.")), answer("Yes.")]
        let model = model(mac)
        model.setDraft("Is it done?", for: note.id)
        await model.ask(note.id)?.value
        XCTAssertEqual(model.conversation(note.id).messages.map(\.text), ["Is it done?"])
        XCTAssertEqual(model.conversation(note.id).failure, "No answer arrived in time. Try again.")
        XCTAssertTrue(model.conversation(note.id).canRetry)
        await model.retry(note.id)?.value
        XCTAssertEqual(mac.asked.last, [NoteTurn(role: .user, text: "Is it done?")], "asked again, not added again")
        XCTAssertEqual(model.conversation(note.id).messages.map(\.text), ["Is it done?", "Yes."])
        XCTAssertNil(model.conversation(note.id).failure)
        XCTAssertFalse(model.conversation(note.id).canRetry)
    }

    func testForgettingTheMacForgetsItsNotes() async {
        let mac = Mac()
        mac.answers = [answer("Yes.")]
        let model = model(mac)
        model.open(note)
        model.setDraft("Is it done?", for: note.id)
        await model.ask(note.id)?.value
        model.reset()
        XCTAssertNil(model.shown)
        XCTAssertFalse(model.isOpen)
        XCTAssertTrue(model.conversations.isEmpty)
    }

    // MARK: Samples

    func testLaunchOptions() {
        let options = LaunchOptions(arguments: ["--notes-sample=stale", "--note-sample=open"])
        XCTAssertEqual(options.notesSample, "stale")
        XCTAssertEqual(options.noteSample, "open")
        XCTAssertEqual(options.initialTab, .notetaker)
        XCTAssertEqual(LaunchOptions(arguments: ["--tab=notetaker"]).initialTab, .notetaker)
        XCTAssertEqual(LaunchOptions(arguments: ["--ticket-sample=short"]).initialTab, .workspace)
        XCTAssertEqual(LaunchOptions(arguments: []).initialTab, .agents)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(4)) }
        XCTAssertTrue(condition())
    }
}
