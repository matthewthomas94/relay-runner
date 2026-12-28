import RelayRemoteProtocol
import XCTest
@testable import RelayRemoteKit

/// RR-670: the Notetaker tab's groups and the small line on a note.
final class NotesListingTests: XCTestCase {
    private func calendar(firstWeekday: Int, zone: String = "Australia/Sydney") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func note(_ code: String, _ startedAt: String, seconds: Int? = 1920) -> NoteEntry {
        NoteEntry(id: "note-\(code)", code: code, title: code, startedAt: startedAt, durationSeconds: seconds,
                  recordingState: .completed)
    }

    private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    private func codes(_ listing: NotesListing) -> [NotesListing.Period: [String]] {
        Dictionary(uniqueKeysWithValues: listing.groups.map { ($0.period, $0.notes.map(\.code)) })
    }

    /// Sunday 20 December 2026 ends one week and starts the next, by where
    /// the locale starts its week.
    func testTheWeekStartsOnTheLocalesFirstDay() {
        // 13:00Z is midnight in Sydney.
        let state = NotesState(notes: [note("N4", "2026-12-23T01:00:00Z"), note("N3", "2026-12-20T13:00:00Z"),
                                       note("N2", "2026-12-20T12:59:59Z"), note("N1", "2026-12-19T12:59:59Z")])
        let now = date("2026-12-25T09:00:00Z")
        XCTAssertEqual(codes(NotesListing(state, now: now, calendar: calendar(firstWeekday: 2))),
                       [.thisWeek: ["N4", "N3"], .earlier: ["N2", "N1"]], "from Monday")
        XCTAssertEqual(codes(NotesListing(state, now: now, calendar: calendar(firstWeekday: 1))),
                       [.thisWeek: ["N4", "N3", "N2"], .earlier: ["N1"]], "from Sunday")
    }

    func testAWeekAcrossTheNewYearIsOneWeek() {
        let state = NotesState(notes: [note("N2", "2026-12-28T02:00:00Z"), note("N1", "2026-12-27T02:00:00Z")])
        let listing = NotesListing(state, now: date("2027-01-02T02:00:00Z"), calendar: calendar(firstWeekday: 2))
        XCTAssertEqual(codes(listing), [.thisWeek: ["N2"], .earlier: ["N1"]])
    }

    func testEmptyGroupsDeletedNotesAndUnreadableDates() {
        let now = date("2026-12-25T09:00:00Z")
        let week = calendar(firstWeekday: 2)
        XCTAssertTrue(NotesListing(NotesState(notes: []), now: now, calendar: week).isEmpty)
        let state = NotesState(notes: [note("N3", "2026-12-23T01:00:00.250Z"), note("N2", "yesterday")], truncated: true)
        XCTAssertEqual(codes(NotesListing(state, now: now, calendar: week)), [.thisWeek: ["N3"], .earlier: ["N2"]])
        XCTAssertTrue(NotesListing(state, now: now, calendar: week).truncated)
        let without = NotesListing(state, hiding: ["note-N3"], now: now, calendar: week)
        XCTAssertEqual(without.groups.map(\.period), [.earlier], "a group with nothing left is not shown")
    }

    func testTheSmallLine() {
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        XCTAssertEqual(note("N19", "2026-12-25T01:00:00Z").eyebrow(timeZone: sydney), "N19 · Fri 25 Dec · 32 min")
        XCTAssertEqual(note("N19", "2026-12-25T01:00:00Z", seconds: nil).eyebrow(timeZone: sydney), "N19 · Fri 25 Dec")
        XCTAssertEqual(note("N19", "2026-12-25T01:00:00Z", seconds: 12).eyebrow(timeZone: sydney), "N19 · Fri 25 Dec · 1 min")
        XCTAssertEqual(note("N19", "", seconds: 5400).eyebrow(timeZone: sydney), "N19 · 90 min")
    }
}
