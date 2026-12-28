import Foundation
import RelayRemoteProtocol

/// RR-670: the Notetaker tab's list, derived from the Mac's `notes_state`:
/// the notes of this calendar week, then the earlier ones, in the Mac's order
/// (an empty group left out).
public struct NotesListing: Equatable, Sendable {
    public enum Period: String, Equatable, Sendable {
        case thisWeek = "This week"
        case earlier = "Earlier"
    }

    public struct Group: Equatable, Sendable {
        public let period: Period
        public let notes: [NoteEntry]
    }

    public let groups: [Group]
    public let truncated: Bool

    public var isEmpty: Bool { groups.isEmpty }

    /// The week is `calendar`'s, so it starts on the day the phone's locale
    /// starts it. `hiding` leaves out notes deleted here that the Mac's list
    /// still has.
    public init(_ state: NotesState, hiding deleted: Set<String> = [], now: Date = Date(), calendar: Calendar = .current) {
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        let notes = state.notes.filter { !deleted.contains($0.id) }
        let recent = notes.filter { note in note.startDate.map { $0 >= weekStart } ?? false }
        let earlier = notes.filter { note in note.startDate.map { $0 < weekStart } ?? true }
        groups = [Group(period: .thisWeek, notes: recent), Group(period: .earlier, notes: earlier)]
            .filter { !$0.notes.isEmpty }
        truncated = state.truncated == true
    }
}

extension NoteEntry {
    /// `startedAt`, with or without fractions of a second.
    public var startDate: Date? {
        (try? Date(startedAt, strategy: .iso8601)) ?? (try? Date(startedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }

    /// The small line over the title: "N19 · Fri 25 Dec · 32 min". The day is
    /// written as the Mac writes its dates, whatever the phone's locale; the
    /// length is left out when the Mac does not send one.
    public func eyebrow(timeZone: TimeZone = .current) -> String {
        Self.eyebrow(code: code, date: startDate, seconds: durationSeconds, timeZone: timeZone)
    }

    /// The same line from its parts; a recording that is not a note yet has no code.
    public static func eyebrow(code: String?, date: Date?, seconds: Int?, timeZone: TimeZone = .current) -> String {
        let day = date.map { date in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_AU")
            formatter.timeZone = timeZone
            formatter.dateFormat = "EEE d MMM"
            return formatter.string(from: date)
        }
        let length = seconds.map { "\(max(1, Int((Double($0) / 60).rounded()))) min" }
        return [code, day, length].compactMap { $0 }.joined(separator: " · ")
    }
}
