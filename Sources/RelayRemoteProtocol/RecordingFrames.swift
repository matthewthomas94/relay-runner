import Foundation

// RR-672: a recording made with the phone's Notetaker, sent to the Mac, which
// makes the note (docs/specs/relay-remote.md, "Recordings from the phone").
// The Rust twin is in rust/relay-rs/src/remote/protocol.rs.

extension RelayRemoteProtocol {
    /// The largest recording the Mac takes: its own recorder's budget.
    public static let maxRecordingBytes = 192 * 1024 * 1024
}

/// The phone offers a saved recording, asks how far it has got, or asks the
/// Mac to try a failed one again. The Mac answers with `recording_status`.
public struct RecordingOffer: Codable, Equatable, Sendable {
    /// A UUID naming the recording for good: it never becomes a second note.
    public var recordingId: String
    public var byteSize: Int
    /// Lowercase hex SHA-256 of the whole file.
    public var sha256: String
    /// ISO 8601, when the user started recording.
    public var startedAt: String
    /// From start to Save, pauses included, as a note's duration is.
    public var durationMs: Int

    public init(recordingId: String, byteSize: Int, sha256: String, startedAt: String, durationMs: Int) {
        self.recordingId = recordingId
        self.byteSize = byteSize
        self.sha256 = sha256
        self.startedAt = startedAt
        self.durationMs = durationMs
    }

    /// How many `recording_chunk` frames carry `byteSize` bytes.
    public var parts: Int { (byteSize + RelayRemoteProtocol.mediaChunkBytes - 1) / RelayRemoteProtocol.mediaChunkBytes }

    var invalidField: String? {
        if byteSize < 1 { return "byte_size" }
        if !RelayRemoteProtocol.isSHA256(sha256) { return "sha256" }
        return durationMs < 0 ? "duration_ms" : nil
    }
}

/// One slice of the file, `part` from 0 to `parts - 1`: base64 of exactly
/// `mediaChunkBytes`, or what is left in the last one. The phone keeps at most
/// `mediaWindow` of them ahead of the Mac's last `next_part`.
public struct RecordingChunk: Codable, Equatable, Sendable {
    public var recordingId: String
    public var part: Int
    public var parts: Int
    public var data: String

    public init(recordingId: String, part: Int, parts: Int, data: String) {
        self.recordingId = recordingId
        self.part = part
        self.parts = parts
        self.data = data
    }

    var invalidField: String? {
        if parts < 1 { return "parts" }
        if !(0..<parts).contains(part) { return "part" }
        return data.utf8.count > RelayRemoteProtocol.maxAudioDataBytes ? "data" : nil
    }
}

public enum RecordingTransferState: String, Codable, Sendable {
    /// The Mac holds every part before `next_part` and wants the rest.
    case receiving
    /// The Mac has stored the whole file and checked it; it waits its turn.
    case received
    case transcribing
    /// `note_id` is the note. The Mac no longer has the audio.
    case saved
    /// The Mac does not have the file and stopped taking it: `error` says why.
    case refused
    /// The Mac has the file but could not make the note: `error` says why.
    case failed
}

/// Where a recording is on the Mac. Sent for each part that arrives and on
/// every later change, to the connections that offered the recording.
public struct RecordingStatus: Codable, Equatable, Sendable {
    public var recordingId: String
    public var state: RecordingTransferState
    public var nextPart: Int?
    /// The note's `id` in `notes_state`.
    public var noteId: String?
    /// A sentence to show.
    public var error: String?

    public init(recordingId: String, state: RecordingTransferState, nextPart: Int? = nil, noteId: String? = nil,
                error: String? = nil) {
        self.recordingId = recordingId
        self.state = state
        self.nextPart = nextPart
        self.noteId = noteId
        self.error = error
    }

    var invalidField: String? {
        if nextPart.map({ $0 < 0 }) ?? (state == .receiving) { return "next_part" }
        if state == .saved, noteId?.isEmpty != false { return "note_id" }
        if state == .refused || state == .failed, error?.isEmpty != false { return "error" }
        return nil
    }
}
