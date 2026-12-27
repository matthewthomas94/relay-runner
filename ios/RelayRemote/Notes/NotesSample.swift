import Foundation
import RelayRemoteKit
import RelayRemoteProtocol

/// Debug-only notes for a screenshot, made up as the design's are
/// (`--notes-sample=<name>` and `--note-sample=<name>`, see `LaunchOptions`).
struct NotesSample {
    var feed: NotesFeed
    var service: NotesService
    /// The note open over the list, and what is under way in it.
    var opens: NoteEntry?
    var conversation = NotesModel.Conversation()
    var copies: [NoteTextFormat: NotesModel.CopyPhase] = [:]
    var notice: String?
    var startsFocused = false
    var startsArmed = false

    static func debugSample(list: String?, note: String?) -> NotesSample? {
        #if DEBUG
        guard list != nil || note != nil else { return nil }
        return make(list: list ?? "list", note: note)
        #else
        return nil
        #endif
    }
}

#if DEBUG
extension NotesSample {
    @MainActor
    func show(in notes: NotesModel) {
        notes.service = service
        guard let opens else { return }
        notes.open(opens)
        notes.setSample(conversation, copies: copies, notice: notice)
    }

    private static let summary = """
        The notes library gets its own tab between Workspace and Settings. Recording starts from the dock, and a saved \
        note opens over the list. Next: agree which microphone a phone recording uses.
        """

    private static let launched = Date()

    /// The design's five notes, three of them this week whenever it is run.
    private static func entries() -> [NoteEntry] {
        let calendar = Calendar.current
        let now = launched
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        func note(_ number: Int, _ title: String, _ date: Date, _ minutes: Int?) -> NoteEntry {
            NoteEntry(id: "note-\(number)", code: "N\(number)", title: title, startedAt: date.formatted(.iso8601),
                      durationSeconds: minutes.map { $0 * 60 }, recordingState: .completed)
        }
        func before(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: week) ?? week }
        return [note(19, "Notetaker tab for Relay Remote", now, 32),
                note(18, "Lip calibration, first live run", max(week, now.addingTimeInterval(-3600)), 14),
                note(16, "Bridge board v2 bring-up and what to test next", week, 48),
                note(15, "HIDPRESS lander direction", before(3), 21),
                note(14, "Agents chat states review", before(7), 9)]
    }

    private static func make(list: String, note: String?) -> NotesSample {
        var notes = entries()
        switch note {
        case "pending":
            notes[0].title = "Meeting transcript"
            notes[0].status = "Preparing title and summary…"
        case "summary-failed":
            notes[0].title = "Meeting transcript"
            notes[0].status = "Summary timed out. You can retry."
        case "no-duration": notes[0].durationSeconds = nil
        default: break
        }
        let feed: NotesFeed
        switch list {
        case "empty": feed = NotesFeed(sample: NotesState(notes: []))
        case "loading": feed = NotesFeed(sample: nil)
        case "error": feed = NotesFeed(sample: NotesState(notes: [], error: "Your notes could not be read on this Mac right now."))
        case "stale": feed = NotesFeed(sample: NotesState(notes: notes, stale: true))
        case "unreachable": feed = NotesFeed(sample: NotesState(notes: notes), isUnreachable: true)
        case "unsupported": feed = NotesFeed(sample: nil, unsupported: true)
        case "truncated": feed = NotesFeed(sample: NotesState(notes: notes, truncated: true))
        default: feed = NotesFeed(sample: NotesState(notes: notes))
        }
        var sample = NotesSample(feed: feed, service: service(note))
        guard let note else { return sample }
        sample.opens = notes[0]
        // 9:41, as on the design.
        let asking = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: launched) ?? launched
        let asked = NotesModel.Message(role: .user, text: "What did we decide about recording?", date: asking)
        switch note {
        case "empty", "long", "loading", "error", "pending", "summary-failed", "no-transcript", "no-duration": break
        case "waiting": sample.conversation = .init(messages: [asked], pendingSince: Date())
        case "failed": sample.conversation = .init(messages: [asked], failure: "No answer arrived in time. Try again.")
        case "refused": sample.notice = "That note could not be deleted. Please try again."
        default:
            sample.conversation.messages = [asked, .init(
                role: .assistant, text: "It starts and stops from the dock, with Pause, Save and Cancel while it runs.",
                date: asking)]
            sample.startsFocused = note == "keyboard"
            sample.startsArmed = note == "confirm"
            if note == "copied" { sample.copies = [.markdown: .copied] }
        }
        return sample
    }

    /// Answers a moment later, so the sample can be used by hand too. Every
    /// second question fails in `--note-sample=failing`.
    private static func service(_ note: String?) -> NotesService {
        var questions = 0
        return NotesService(
            detail: { id in
                switch note {
                case "loading": try await Task.sleep(for: .seconds(3600))
                case "error": throw NotesFailure.noAnswer
                default: break
                }
                let untitled = note == "pending" || note == "summary-failed"
                let text = note == "long" ? Array(repeating: summary, count: 6).joined(separator: "\n\n") : summary
                return NoteDetail(clientId: "", noteId: id, summary: untitled ? nil : text, hasMarkdown: true,
                                  hasTranscript: note != "no-transcript")
            },
            text: { id, format in
                try await Task.sleep(for: .milliseconds(600))
                return "\(format.rawValue) of \(id)\n\n" + String(repeating: summary + "\n", count: 1200)
            },
            delete: { _ in try await Task.sleep(for: .milliseconds(600)) },
            ask: { id, turns in
                try await Task.sleep(for: .seconds(2))
                questions += 1
                if note == "failing", questions % 2 == 1 { throw NotesFailure.noAnswer }
                return NoteAnswer(clientId: "", noteId: id, text: "That is question \(turns.count(where: { $0.role == .user })) "
                                  + "about this note. The dock starts, pauses, saves and cancels a recording.")
            })
    }
}
#endif
