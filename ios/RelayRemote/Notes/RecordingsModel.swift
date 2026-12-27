import Foundation
import RelayRemoteKit
import RelayRemoteProtocol
import SwiftUI

/// RR-671: the recordings saved on this phone, until each is a note on the
/// Mac. They wait here while the Mac is not reached; the session sends them
/// (RR-672), and the phone's copy goes only when the Mac has the whole file.
@MainActor
@Observable
final class RecordingsModel {
    /// A saved recording as the notes list shows it, in the place its note will take.
    struct Card: Identifiable, Equatable {
        /// The recording's own id.
        let id: String
        let startedAt: Date
        var seconds: Int
        var status: Status
    }

    enum Status: Equatable {
        /// The Mac's Relay Runner is too old to take recordings.
        case waiting(macIsTooOld: Bool)
        case sending(percent: Int)
        /// The Mac has it, and makes it after what it is doing now.
        case queued
        case transcribing
        case failed(String)
    }

    /// Oldest first.
    private(set) var saved: [StoredRecording] = []
    /// Why a recording could not be made ready to send.
    private var unprepared: [UUID: String] = [:]
    /// The recording each note was made from, so its card stays the same card.
    private(set) var recordingIDs: [String: String] = [:]
    private var session: RemoteSession?
    @ObservationIgnored private let store: RecordingStore

    static let notPrepared = "This iPhone could not store the recording. Free up some space, then try again."
    /// How long a finished recording waits for its note to be in the list. The
    /// note may have been deleted on the Mac since.
    static let noteWait: Duration = .seconds(20)

    init(store: RecordingStore) { self.store = store }

    /// Picks up what earlier runs saved. The session may be attached already.
    func load() {
        saved = store.all().filter { $0.endedAt != nil }
        saved.forEach(prepareOrSend)
    }

    func add(_ recording: StoredRecording) {
        saved.append(recording)
        prepare(recording)
    }

    /// The session with the paired Mac, or nil without one.
    func attach(_ session: RemoteSession?) {
        self.session = session
        saved.forEach(send)
        if let session { observe(session) }
    }

    func retry(_ id: String) {
        guard let recording = saved.first(where: { $0.id.name == id }) else { return }
        prepareOrSend(recording)
    }

    // MARK: On its way

    private func prepareOrSend(_ recording: StoredRecording) {
        if recording.offer == nil { prepare(recording) } else { send(recording) }
    }

    private func prepare(_ recording: StoredRecording) {
        unprepared[recording.id] = nil
        let store = store
        Task {
            do {
                let ready = try await Task.detached(priority: .userInitiated) { try store.prepare(recording) }.value
                replace(ready)
                send(ready)
            } catch {
                unprepared[recording.id] = Self.notPrepared
            }
        }
    }

    private func send(_ recording: StoredRecording) {
        guard let offer = recording.offer else { return }
        session?.sendRecording(offer, file: store.audio(recording.id))
    }

    private func replace(_ recording: StoredRecording) {
        if let index = saved.firstIndex(where: { $0.id == recording.id }) { saved[index] = recording }
    }

    private func observe(_ session: RemoteSession) {
        withObservationTracking {
            _ = session.recordings
            _ = session.notes
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.session === session else { return }
                self.observe(session)
            }
        }
        for recording in saved {
            guard let progress = session.recordings[recording.id.name] else { continue }
            switch progress {
            case .waiting, .sending: break
            case .received, .transcribing, .failed: handOver(recording)
            case .saved(let noteID): finish(recording, noteID, session)
            case .refused:
                // Neither side has the audio any more: the card says so until
                // the app closes, and there is nothing to try again.
                if recording.isOnMac { store.discard(recording.id) }
            }
        }
    }

    /// The Mac confirmed the whole file.
    private func handOver(_ recording: StoredRecording) {
        if !recording.isOnMac { replace(store.handedOver(recording)) }
    }

    private func finish(_ recording: StoredRecording, _ noteID: String, _ session: RemoteSession) {
        handOver(recording)
        let isNew = recordingIDs[noteID] == nil
        if isNew { recordingIDs[noteID] = recording.id.name }
        if session.notes?.notes.contains(where: { $0.id == noteID }) == true { return remove(recording) }
        guard isNew else { return }
        session.requestNotes()
        Task { [weak self] in
            try? await Task.sleep(for: Self.noteWait)
            self?.remove(recording)
        }
    }

    private func remove(_ recording: StoredRecording) {
        store.discard(recording.id)
        saved.removeAll { $0.id == recording.id }
    }

    // MARK: The list

    /// The cards for the list, newest first. One whose note is in `notes`
    /// already is left out, also when that list came before the Mac said the
    /// note was saved: the note carries the recording's start time.
    func cards(beside notes: NotesState?) -> [Card] {
        let made = Set((notes?.notes ?? []).compactMap { $0.startDate.map(Self.second) })
        return saved.reversed().filter { !made.contains(Self.second($0.startedAt)) }.map { recording in
            Card(id: recording.id.name, startedAt: recording.startedAt,
                 seconds: Int((recording.endedAt ?? recording.startedAt).timeIntervalSince(recording.startedAt)),
                 status: status(of: recording))
        }
    }

    /// The list's row for `note`: its recording's, when it was made from one here.
    func rowID(of note: NoteEntry) -> String {
        recordingIDs[note.id] ?? saved.first { recording in
            note.startDate.map { Self.second($0) == Self.second(recording.startedAt) } ?? false
        }?.id.name ?? note.id
    }

    private static func second(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

    private func status(of recording: StoredRecording) -> Status {
        if let reason = unprepared[recording.id] { return .failed(reason) }
        switch session?.recordings[recording.id.name] {
        case .waiting, nil:
            if recording.isOnMac { return .queued }
            return .waiting(macIsTooOld: session?.recordingsUnsupported == true)
        case .sending(let percent): return .sending(percent: percent)
        case .received: return .queued
        case .transcribing, .saved: return .transcribing
        case .refused(let reason), .failed(let reason): return .failed(reason)
        }
    }
}

extension UUID {
    /// As `RecordingOffer` names a recording.
    var name: String { uuidString.lowercased() }
}

extension RecordingsModel.Card {
    /// "Sun 27 Dec · 32 min", as a note's line without its code.
    func eyebrow(timeZone: TimeZone = .current) -> String {
        NoteEntry.eyebrow(code: nil, date: startedAt, seconds: seconds, timeZone: timeZone)
    }

    /// In place of a title.
    var title: String {
        switch status {
        case .waiting(false): return "Waiting for your Mac"
        case .waiting(true): return "Update Relay Runner on your Mac"
        case .sending(let percent): return "Sending to your Mac · \(percent)%"
        case .queued: return "Waiting to transcribe"
        case .transcribing: return "Transcribing"
        case .failed: return "This recording is not a note yet"
        }
    }

    /// Why it failed.
    var reason: String? {
        if case .failed(let reason) = status { return reason }
        return nil
    }
}
