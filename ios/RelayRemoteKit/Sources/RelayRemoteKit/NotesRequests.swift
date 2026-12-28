import Foundation
import RelayRemoteProtocol

/// Why the Mac did not do what was asked of one note (RR-669).
public enum NotesFailure: Error, Equatable {
    /// No connection to the Mac, or it was lost before the answer.
    case offline
    /// The Mac's Relay Runner predates notes on the phone.
    case unsupported
    case noAnswer
    /// The reason, in the Mac's words for the phone.
    case refused(String)

    /// A sentence to show.
    public var message: String {
        switch self {
        case .offline: return "Your phone is not connected to your Mac."
        case .unsupported: return "Update Relay Runner on your Mac to see your notes here."
        case .noAnswer: return "Your Mac did not answer in time."
        case .refused(let reason): return reason
        }
    }

    static let appNotRunning = "Relay Runner is not running on your Mac."
    static let damaged = "The text did not arrive whole. Try again."
    static let questionTooLong = "That question is too long. Shorten it and ask again."
}

/// RR-669: the requests about single notes that wait for the Mac, by
/// `client_id`, and the text parts that have come so far.
@MainActor
final class NotesRequests {
    enum Answer {
        case detail(NoteDetail)
        case text(String)
        case deleted
        case reply(NoteAnswer)
    }

    private struct Pending {
        let continuation: CheckedContinuation<Answer, Error>
        /// Starts the wait again, after a part of a text came.
        let startTimer: () -> Task<Void, Never>
        var timer: Task<Void, Never>
        var bytes = Data()
        var nextPart = 0
    }

    private var pending: [String: Pending] = [:]

    /// `sleep` returns when the request has waited long enough, and throws
    /// when it is cancelled.
    func add(_ id: String, _ continuation: CheckedContinuation<Answer, Error>, sleep: @escaping () async throws -> Void) {
        let startTimer = { [weak self] in
            Task { @MainActor in
                guard (try? await sleep()) != nil, !Task.isCancelled else { return }
                self?.finish(id, .failure(.noAnswer))
            }
        }
        pending[id] = Pending(continuation: continuation, startTimer: startTimer, timer: startTimer())
    }

    /// Takes an answer about one note; returns what to send the Mac back.
    func receive(_ frame: Frame) -> MediaAck? {
        switch frame {
        case .noteDetail(let detail):
            finish(detail.clientId, Self.result(detail.error, .detail(detail)))
        case .noteDeleted(let result):
            finish(result.clientId, Self.result(result.error, .deleted))
        case .noteAnswer(let answer):
            finish(answer.clientId, Self.result(answer.error, .reply(answer)))
        case .noteText(let text):
            return receive(text)
        default:
            break
        }
        return nil
    }

    private func receive(_ text: NoteText) -> MediaAck? {
        let id = text.clientId
        if let error = text.error {
            finish(id, .failure(.refused(error)))
            return nil
        }
        guard var request = pending[id], text.part == request.nextPart, let parts = text.parts, let sha256 = text.sha256,
              let bytes = text.data.flatMap({ Data(base64Encoded: $0) }) else { return nil }
        request.bytes += bytes
        request.nextPart += 1
        guard request.nextPart == parts else {
            request.timer.cancel()
            request.timer = request.startTimer()
            pending[id] = request
            return MediaAck(mediaId: id, received: false, nextPart: request.nextPart)
        }
        guard let whole = NoteTextTransfer.text(from: request.bytes, sha256: sha256) else {
            finish(id, .failure(.refused(NotesFailure.damaged)))
            return MediaAck(mediaId: id, received: false, reason: "checksum_mismatch")
        }
        finish(id, .success(.text(whole)))
        return MediaAck(mediaId: id, received: true)
    }

    func failAll(_ failure: NotesFailure) {
        for id in Array(pending.keys) { finish(id, .failure(failure)) }
    }

    private static func result(_ error: String?, _ answer: Answer) -> Result<Answer, NotesFailure> {
        error.map { .failure(.refused($0)) } ?? .success(answer)
    }

    private func finish(_ id: String, _ result: Result<Answer, NotesFailure>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timer.cancel()
        request.continuation.resume(with: result.mapError { $0 as Error })
    }

    /// The turns that fit one frame: the question and as many of the newest
    /// turns before it, at most the 10 the Mac uses. Nil when the question
    /// alone does not fit.
    static func fitting(_ command: NotesCommand) -> NotesCommand? {
        var command = command
        command.messages = command.messages?.suffix(11)
        while true {
            do {
                _ = try FrameCodec.encode(.notesCommand(command))
                return command
            } catch FrameError.lineTooLong where (command.messages?.count ?? 0) > 1 {
                command.messages?.removeFirst()
            } catch {
                return nil
            }
        }
    }
}
