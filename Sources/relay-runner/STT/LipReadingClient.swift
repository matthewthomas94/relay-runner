import Foundation
import TrueWhisper

/// Reads one sentences capture after another through the lip-reading service.
///
/// The service starts with the first capture and stays for `keepAlive` after
/// the last one, because loading its model takes seconds and holding it takes
/// about 3 GB. The capture loop polls `reading`; nothing here blocks on the
/// model. Text is never logged.
final class LipReadingClient: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case modelMissing
        case serviceMissing
        case modelUnusable
        case serviceFailed

        /// Shown after "True Whisper: ".
        var message: String {
            switch self {
            case .modelMissing: return "the lip-reading model is not installed"
            case .serviceMissing: return "the lip-reading service is missing. Reinstall Relay Runner"
            case .modelUnusable: return "the lip-reading model could not be loaded"
            case .serviceFailed: return "lip reading failed. Try again"
            }
        }
    }

    enum Outcome: Equatable {
        /// What was read, punctuated when that worked in time. Empty when nothing was.
        case text(String)
        case failed(Failure)
    }

    struct Reading: Equatable {
        /// The model is loaded.
        var isReady = false
        /// What has been read so far, phrase by phrase.
        var text = ""
        /// Set once the capture is over, by `finish` or by a failure.
        var outcome: Outcome?
    }

    private struct Capture {
        /// Each phrase's newest text: its preview, then its final text.
        var phrases: [Int: String] = [:]
        var finishing = false
        /// The unformatted text while its `format` request is out.
        var unformatted: String?
        var outcome: Outcome?

        var text: String {
            phrases.sorted { $0.key < $1.key }.map(\.value).filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    private let isModelInstalled: () -> Bool
    private let makeTransport: () -> LipReadingTransport
    private let keepAlive: TimeInterval
    private let formatTimeout: TimeInterval

    private let lock = NSLock()
    private var transport: LipReadingTransport?
    private var isReady = false
    private var capture: Capture?
    /// Events before the answer to the newest `reset` are about an older capture.
    private var pendingResets = 0
    private var formatID = 0
    private var idleStop: DispatchWorkItem?

    init(
        isModelInstalled: @escaping () -> Bool = { LipReadingModel.isInstalled() },
        keepAlive: TimeInterval = 5 * 60,
        formatTimeout: TimeInterval = 0.3,
        makeTransport: @escaping () -> LipReadingTransport = { LipReadingProcess() }
    ) {
        self.isModelInstalled = isModelInstalled
        self.keepAlive = keepAlive
        self.formatTimeout = formatTimeout
        self.makeTransport = makeTransport
    }

    deinit {
        idleStop?.cancel()
        transport?.stop()
    }

    /// Starts a capture, and the service when it is not running.
    func begin() throws {
        guard isModelInstalled() else { throw Failure.modelMissing }
        lock.lock()
        defer { lock.unlock() }
        idleStop?.cancel()
        idleStop = nil
        if transport == nil {
            let new = makeTransport()
            new.onEvent = { [weak self, weak new] event in self?.handle(event, from: new) }
            new.onClose = { [weak self, weak new] in self?.closed(new) }
            do {
                try new.start()
            } catch {
                throw error is LipReadingProcess.MissingBinary ? Failure.serviceMissing : Failure.serviceFailed
            }
            transport = new
            // So that the first text need not wait for the punctuation model.
            new.send(request: ["op": "warm_punctuation"])
        }
        capture = Capture()
        resetLocked()
    }

    /// Passes on a frame of the capture. Waits while the service is behind,
    /// which makes the camera drop frames.
    func send(_ frame: SentenceFrame) {
        lock.lock()
        let reading = capture.map { !$0.finishing && $0.outcome == nil } ?? false
        let transport = reading ? transport : nil
        lock.unlock()
        transport?.send(frame: frame)
    }

    /// The capture's state; nil when there is none.
    var reading: Reading? {
        lock.lock()
        defer { lock.unlock() }
        return capture.map { Reading(isReady: isReady, text: $0.text, outcome: $0.outcome) }
    }

    /// No more frames will come. `reading.outcome` follows.
    func finish() {
        lock.lock()
        defer { lock.unlock() }
        guard capture?.outcome == nil, capture?.finishing == false else { return }
        capture?.finishing = true
        transport?.send(request: ["op": "finish_now"])
    }

    /// Ends the capture: drops what was not read yet, or puts away its outcome.
    func end() {
        lock.lock()
        defer { lock.unlock() }
        guard let ended = capture else { return }
        capture = nil
        guard transport != nil else { return }
        if ended.outcome == nil { resetLocked() }
        let stop = DispatchWorkItem { [weak self] in self?.stopIfIdle() }
        idleStop = stop
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + keepAlive, execute: stop)
    }

    /// Stops the service and drops any capture.
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        capture = nil
        dropTransportLocked()
    }

    // MARK: - Events

    private func handle(_ event: [String: Any], from source: LipReadingTransport?) {
        lock.lock()
        defer { lock.unlock() }
        guard let source, source === transport else { return }
        let id = event["id"] as? Int ?? 0
        let text = event["text"] as? String ?? ""
        switch event["event"] as? String {
        case "ready":
            isReady = true
        case "reset":
            pendingResets -= 1
        case "error":
            switch event["code"] as? String {
            case "model_unavailable":
                failLocked(.modelUnusable)
                dropTransportLocked()
            case "internal_error", "message_too_large":
                failLocked(.serviceFailed)
                dropTransportLocked()
            default:
                // The service goes on; only this capture is lost.
                if pendingResets == 0 { failLocked(.serviceFailed) }
            }
        case "formatted":
            if id == formatID { completeFormatLocked(text) }
        case "partial" where pendingResets == 0, "final" where pendingResets == 0:
            capture?.phrases[id] = text
        case "boundary" where pendingResets == 0 && event["op"] as? String == "finish_now":
            formatLocked()
        default:
            break
        }
    }

    private func closed(_ source: LipReadingTransport?) {
        lock.lock()
        defer { lock.unlock() }
        guard let source, source === transport else { return }
        failLocked(.serviceFailed)
        dropTransportLocked()
    }

    /// Every phrase has its final text: punctuate them together, but wait no
    /// longer than `formatTimeout` for it.
    private func formatLocked() {
        guard let active = capture, active.finishing, active.outcome == nil, active.unformatted == nil else { return }
        let text = active.text
        guard !text.isEmpty else {
            capture?.outcome = .text("")
            return
        }
        capture?.unformatted = text
        formatID += 1
        let id = formatID
        transport?.send(request: ["op": "format", "id": id, "text": text])
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + formatTimeout) { [weak self] in
            guard let self else { return }
            lock.lock()
            defer { lock.unlock() }
            if id == formatID { completeFormatLocked(nil) }
        }
    }

    private func completeFormatLocked(_ formatted: String?) {
        guard let unformatted = capture?.unformatted, capture?.outcome == nil else { return }
        capture?.outcome = .text(formatted.flatMap { $0.isEmpty ? nil : $0 } ?? unformatted)
    }

    private func failLocked(_ failure: Failure) {
        guard capture?.outcome == nil else { return }
        capture?.outcome = .failed(failure)
    }

    private func resetLocked() {
        pendingResets += 1
        transport?.send(request: ["op": "reset"])
    }

    private func dropTransportLocked() {
        idleStop?.cancel()
        idleStop = nil
        transport?.stop()
        transport = nil
        isReady = false
        pendingResets = 0
    }

    private func stopIfIdle() {
        lock.lock()
        defer { lock.unlock() }
        if capture == nil { dropTransportLocked() }
    }
}
