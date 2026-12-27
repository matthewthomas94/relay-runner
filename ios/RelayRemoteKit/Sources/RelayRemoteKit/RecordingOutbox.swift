import CryptoKit
import Foundation
import RelayRemoteProtocol

/// How far a recording has got on its way to becoming a note (RR-672).
public enum RecordingProgress: Equatable, Sendable {
    /// The Mac is not reached, or has not answered yet.
    case waiting
    case sending(percent: Int)
    /// The Mac has the whole file, checked, and will make the note. From here
    /// on the phone's copy is not needed.
    case received
    case transcribing
    /// The note's `id` in `RemoteSession.notes`.
    case saved(noteID: String)
    /// The Mac does not have the file; the phone's copy is the only one. The
    /// reason can be shown.
    case refused(String)
    /// The Mac has the file and could not make the note.
    case failed(String)

    /// Nothing more happens until the user retries.
    var isOver: Bool {
        switch self {
        case .saved, .refused, .failed: return true
        case .waiting, .sending, .received, .transcribing: return false
        }
    }
}

extension RecordingOffer {
    /// What the Mac is told about a saved recording. Reads the whole file, so
    /// do it once, off the main actor, and keep the result beside the file:
    /// its id is what makes a second send harmless.
    public init(id: UUID = UUID(), file: URL, startedAt: Date, duration: TimeInterval) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
            hash.update(data: block)
            size += block.count
        }
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.init(recordingId: id.uuidString.lowercased(), byteSize: size,
                  sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
                  startedAt: startedAt.ISO8601Format(), durationMs: Int((max(0, duration) * 1_000).rounded()))
    }
}

/// The recordings on their way to the Mac (RR-672), free of I/O but for
/// reading a part. The Mac says which part it wants next; one file at a time
/// is sent, at most `mediaWindow` parts ahead of that, so an utterance never
/// waits behind more.
struct RecordingOutbox {
    private struct Job {
        let offer: RecordingOffer
        let file: URL
        var progress = RecordingProgress.waiting
        /// The part the Mac wants, since the last offer.
        var wanted: Int?
        /// The first part not sent since then.
        var next = 0
    }

    static let missing = "The recording is no longer on this phone."

    /// Oldest first.
    private var jobs: [Job] = []

    var progress: [String: RecordingProgress] {
        Dictionary(uniqueKeysWithValues: jobs.map { ($0.offer.recordingId, $0.progress) })
    }

    var isWaitingForTheMac: Bool { jobs.contains { !$0.progress.isOver } }

    /// Adds a recording, or starts one that is over again.
    mutating func add(_ offer: RecordingOffer, file: URL) {
        let job = Job(offer: offer, file: file)
        if let index = index(offer.recordingId) {
            if jobs[index].progress.isOver { jobs[index] = job }
        } else {
            jobs.append(job)
        }
    }

    /// Every recording that is not over, offered from the start: the Mac's
    /// answer says how much of it it has.
    mutating func offers() -> [Frame] {
        jobs.indices.filter { !jobs[$0].progress.isOver }.map { index in
            jobs[index].wanted = nil
            return .recordingOffer(jobs[index].offer)
        }
    }

    mutating func disconnected() {
        for index in jobs.indices {
            jobs[index].wanted = nil
            if case .sending = jobs[index].progress { jobs[index].progress = .waiting }
        }
    }

    /// Takes the Mac's word on a recording; returns the parts to send now.
    mutating func receive(_ status: RecordingStatus) -> [Frame] {
        guard let index = index(status.recordingId), !jobs[index].progress.isOver else { return [] }
        let parts = jobs[index].offer.parts
        switch status.state {
        case .receiving:
            let wanted = min(status.nextPart ?? 0, parts)
            jobs[index].next = max(wanted, jobs[index].wanted == nil ? 0 : jobs[index].next)
            jobs[index].wanted = wanted
            jobs[index].progress = .sending(percent: wanted * 100 / parts)
        case .received: jobs[index].progress = .received
        case .transcribing: jobs[index].progress = .transcribing
        case .saved: jobs[index].progress = .saved(noteID: status.noteId ?? "")
        case .refused: jobs[index].progress = .refused(status.error ?? "")
        case .failed: jobs[index].progress = .failed(status.error ?? "")
        }
        return nextParts()
    }

    private mutating func nextParts() -> [Frame] {
        guard let index = jobs.firstIndex(where: { job in
            if case .sending = job.progress { return job.wanted != nil }
            return false
        }), let wanted = jobs[index].wanted else { return [] }
        let job = jobs[index]
        let end = min(wanted + RelayRemoteProtocol.mediaWindow, job.offer.parts)
        guard job.next < end else { return [] }
        do {
            let size = RelayRemoteProtocol.mediaChunkBytes
            let file = try FileHandle(forReadingFrom: job.file)
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(job.next * size))
            let frames = try (job.next..<end).map { part in
                Frame.recordingChunk(RecordingChunk(recordingId: job.offer.recordingId, part: part, parts: job.offer.parts,
                                                    data: (try file.read(upToCount: size) ?? Data()).base64EncodedString()))
            }
            jobs[index].next = end
            return frames
        } catch {
            jobs[index].progress = .refused(Self.missing)
            return nextParts()
        }
    }

    private func index(_ id: String) -> Int? {
        jobs.firstIndex { $0.offer.recordingId.caseInsensitiveCompare(id) == .orderedSame }
    }
}
