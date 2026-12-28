import Foundation
import RelayRemoteProtocol

/// RR-671: one note recorded on this phone, from Start until the Mac has made
/// the note.
public struct StoredRecording: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    /// When it was saved; nil while it records, or when the app was killed first.
    public var endedAt: Date?
    /// Set once its audio is one file, ready to send.
    public var offer: RecordingOffer?
    /// The Mac confirmed it has the whole file, and the phone's copy is gone.
    public var isOnMac = false
}

/// The recordings on this phone, a folder each in Application Support, left
/// out of iCloud and device backups. What is in a folder says how far its
/// recording has got: segments while it records, `audio.m4a` once it is saved,
/// neither once the Mac has it.
///
/// Files keep iOS's default protection, readable after the first unlock, so
/// recording carries on with the phone locked.
public struct RecordingStore: Sendable {
    public static let defaultDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("NoteRecordings", isDirectory: true)

    public let directory: URL

    public init(directory: URL = defaultDirectory) { self.directory = directory }

    private func folder(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func segmentFolder(_ id: UUID) -> URL { folder(id).appendingPathComponent("segments", isDirectory: true) }
    private func entry(_ id: UUID) -> URL { folder(id).appendingPathComponent("recording.json") }

    /// The one file that is sent to the Mac.
    public func audio(_ id: UUID) -> URL { folder(id).appendingPathComponent("audio.m4a") }

    public func hasAudio(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: audio(id).path) }

    /// Starts a recording, and what writes its audio.
    public func create(at date: Date) throws -> (StoredRecording, RecordingSegmentWriter) {
        let recording = StoredRecording(id: UUID(), startedAt: date)
        try FileManager.default.createDirectory(at: segmentFolder(recording.id), withIntermediateDirectories: true)
        var root = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        try write(recording)
        return (recording, try RecordingSegmentWriter(directory: segmentFolder(recording.id)))
    }

    public func write(_ recording: StoredRecording) throws {
        try JSONEncoder().encode(recording).write(to: entry(recording.id), options: .atomic)
    }

    /// Removes a recording and all its files.
    public func discard(_ id: UUID) { try? FileManager.default.removeItem(at: folder(id)) }

    /// Oldest first.
    public func all() -> [StoredRecording] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap(UUID.init(uuidString:))
            .compactMap { try? JSONDecoder().decode(StoredRecording.self, from: Data(contentsOf: entry($0))) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Whether anything of a recording that is not one file yet was kept.
    public func hasSegments(_ id: UUID) -> Bool { !RecordingSegmentWriter.segments(in: segmentFolder(id)).isEmpty }

    /// What was kept of a recording the app did not live to save: how long it
    /// is, and when the last of it was heard. nil when nothing was.
    public func kept(_ id: UUID) -> (seconds: TimeInterval, endedAt: Date)? {
        let segments = RecordingSegmentWriter.segments(in: segmentFolder(id))
        guard let last = segments.last else { return nil }
        let seconds = RecordingSegmentWriter.seconds(of: segments)
        let changed = (try? FileManager.default.attributesOfItem(atPath: last.path))?[.modificationDate] as? Date
        return seconds > 0 ? (seconds, changed ?? Date()) : nil
    }

    /// Makes a saved recording's audio one file and describes it for the Mac.
    /// It copies and reads the whole file, so call it off the main actor. It
    /// can be called again after a failure, or after the app was killed part way.
    public func prepare(_ recording: StoredRecording) throws -> StoredRecording {
        let whole = folder(recording.id).appendingPathComponent("audio.part")
        if !hasAudio(recording.id) {
            try RecordingSegmentWriter.join(RecordingSegmentWriter.segments(in: segmentFolder(recording.id)), to: whole)
            try FileManager.default.moveItem(at: whole, to: audio(recording.id))
        }
        var ready = recording
        let ended = recording.endedAt ?? recording.startedAt
        ready.offer = try RecordingOffer(id: recording.id, file: audio(recording.id), startedAt: recording.startedAt,
                                         duration: ended.timeIntervalSince(recording.startedAt))
        try write(ready)
        try? FileManager.default.removeItem(at: segmentFolder(recording.id))
        return ready
    }

    /// The Mac has the whole file, checked: the phone's copy goes.
    public func handedOver(_ recording: StoredRecording) -> StoredRecording {
        var handed = recording
        handed.isOnMac = true
        try? write(handed)
        try? FileManager.default.removeItem(at: audio(recording.id))
        return handed
    }
}
