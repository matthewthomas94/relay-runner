import Foundation
import QuartzCore
import TrueWhisper

/// RR-663: one capture from the microphone and the lips at once. Collects what
/// each of them gives on one clock, for `PhraseArbiter` to choose from phrase
/// by phrase. Either side may fail; the capture goes on with the other.
///
/// Used from the engine's loop. Only the camera's frames arrive elsewhere.
final class BothCapture: @unchecked Sendable {
    typealias Word = PhraseArbiter.Word

    /// Voice's rollover: the recogniser hears at most this much at a time.
    private static let longestPass = 25.0
    /// What the next pass hears again, and from where on its words count.
    private static let overlap = (heard: 2.0, counted: 1.0)
    private static let shortestPass = 1.0

    private(set) var hasMicrophone: Bool
    private(set) var hasLips = false
    /// The camera is off and the service was asked for its last texts.
    private(set) var isFinishing = false
    /// The engine's capture epoch this capture belongs to.
    var epoch: UInt64
    /// Audio before this is what the media played until it paused.
    var settlesAt: CFTimeInterval?

    private let source: SentenceFrameSource
    private let reader: LipReadingClient
    private let audio: AudioBuffer
    /// The words in some audio, with times from its start.
    private let transcribe: ([Float]) async throws -> [Word]

    private var evidence = PhraseArbiter.Evidence()
    /// Words before this time are settled: their audio is gone.
    private var settledUntil = -Double.infinity
    private var loudUntil = -Double.infinity
    private var heardUntil: Double?

    private let lock = NSLock()
    /// On the frames' own clock.
    private var mouth: [PhraseArbiter.Mouth] = []
    private var movement = MouthMovement()
    /// From the frames' clock to `CACurrentMediaTime`, which the audio uses:
    /// the least time any frame took to arrive.
    private var clockOffset = Double.infinity

    init(
        source: SentenceFrameSource, reader: LipReadingClient, audio: AudioBuffer, hasMicrophone: Bool,
        minimumLevel: Float, epoch: UInt64, transcribe: @escaping ([Float]) async throws -> [Word]
    ) {
        self.source = source
        self.reader = reader
        self.audio = audio
        self.hasMicrophone = hasMicrophone
        self.epoch = epoch
        self.transcribe = transcribe
        evidence.minimumLevel = minimumLevel
    }

    // MARK: - The two sides

    func startLips() throws {
        do {
            try reader.begin()
            source.onFrame = { [weak self] in self?.receive($0) }
            try source.start()
            hasLips = true
        } catch {
            stopCamera()
            reader.end()
            throw error
        }
    }

    private func receive(_ frame: SentenceFrame) {
        let now = CACurrentMediaTime()
        lock.lock()
        mouth.append(.init(time: frame.time, movement: movement.add(frame.anchors, at: frame.time)))
        clockOffset = min(clockOffset, now - frame.time)
        lock.unlock()
        reader.send(frame)
    }

    private func stopCamera() {
        source.stop()
        source.onFrame = nil
    }

    /// Lip reading failed. What it read to the end still counts; from here on
    /// everything the microphone hears does.
    func loseLips() {
        guard hasLips else { return }
        evidence = current()
        evidence.lips.removeAll { !$0.isFinal }
        evidence.mouth = []
        hasLips = false
        stopCamera()
        reader.end()
    }

    /// The microphone failed. What it heard still counts.
    func loseMicrophone() { hasMicrophone = false }

    /// The microphone's words so far. Also ends a phrase of the lips where
    /// speaking turned into mouthing, or back.
    func listen() async throws {
        guard hasMicrophone, let (samples, start) = audio.timed(),
              Double(samples.count) >= Self.shortestPass * AudioBuffer.sampleRate else { return }
        let end = start + Double(samples.count) / AudioBuffer.sampleRate
        measure(samples, from: start)
        let words = try await transcribe(samples).map {
            Word(text: $0.text, start: start + $0.start, end: start + $0.end)
        }
        let settled = evidence.words.filter { $0.middle < settledUntil }
        evidence.words = settled + words.filter { $0.middle >= settledUntil }
        heardUntil = end
        if end - start >= Self.longestPass {
            settledUntil = end - Self.overlap.counted
            audio.discardPrefix(upTo: samples.count, keeping: Int(Self.overlap.heard * AudioBuffer.sampleRate))
        }
        endPhraseAtChange()
    }

    /// Loudness in steps of 40 ms, each measured once.
    private func measure(_ samples: [Float], from start: Double) {
        let step = Int(0.04 * AudioBuffer.sampleRate)
        for index in stride(from: 0, through: samples.count - step, by: step) {
            let time = start + (Double(index) + Double(step) / 2) / AudioBuffer.sampleRate
            guard time > loudUntil + 0.02 else { continue }
            let level = samples[index..<index + step].reduce(Float(0)) { $0 + $1 * $1 } / Float(step)
            evidence.loudness.append(.init(time: time, level: level.squareRoot()))
            loudUntil = time
        }
    }

    private func endPhraseAtChange() {
        guard hasLips, let heardUntil, let phrase = reader.reading?.phrases.last, !phrase.hasEnded else { return }
        let evidence = current()
        guard let open = evidence.lips.last,
              let change = PhraseArbiter.change(in: open, heardUntil: heardUntil, evidence) else { return }
        reader.endPhrase(at: change - offset)
    }

    // MARK: - The phrases

    private var offset: Double {
        lock.lock()
        defer { lock.unlock() }
        return clockOffset.isFinite ? clockOffset : 0
    }

    /// Everything known now, on the audio's clock.
    private func current() -> PhraseArbiter.Evidence {
        guard hasLips, let reading = reader.reading else { return evidence }
        lock.lock()
        let mouth = mouth
        lock.unlock()
        let offset = offset
        var now = evidence
        now.mouth = mouth.map { .init(time: $0.time + offset, movement: $0.movement) }
        now.lips = reading.phrases.map {
            // The service says where a phrase ends only when it has.
            let end = $0.hasEnded ? $0.end : max($0.end, mouth.last?.time ?? $0.end)
            return .init(id: $0.id, start: $0.start + offset, end: end + offset, text: $0.text, isFinal: $0.isFinal)
        }
        now.lipsCanBeRead = reading.isReady
        return now
    }

    var phrases: [PhraseArbiter.Phrase] { PhraseArbiter.decide(current()) }

    /// Why lip reading is over, when it failed.
    var lipsFailure: String? {
        guard hasLips else { return nil }
        guard let reading = reader.reading else { return LipReadingClient.Failure.serviceFailed.message }
        if case .failed(let failure) = reading.outcome { return failure.message }
        return nil
    }

    // MARK: - The end

    /// Camera and microphone off. `settled` follows.
    func finish() async throws {
        isFinishing = true
        stopCamera()
        audio.accepting = false
        try await listen()
        if hasLips { reader.finish(formatted: false) }
    }

    /// The phrases, once no text still to come can change them.
    var settled: [PhraseArbiter.Phrase]? {
        guard hasLips else { return phrases }
        // After a failure `loseLips` comes first.
        guard lipsFailure == nil, let reading = reader.reading, reading.hasAllPhrases else { return nil }
        let phrases = phrases
        return reading.outcome != nil || phrases.allSatisfy(\.isSettled) ? phrases : nil
    }

    /// The text to send. Phrases from the lips get the capitals and
    /// punctuation that the microphone's already have.
    func text(of phrases: [PhraseArbiter.Phrase]) async -> String {
        var parts: [(source: PhraseArbiter.Source, text: String)] = []
        for phrase in phrases where !phrase.text.isEmpty {
            if let last = parts.last, last.source == phrase.source {
                parts[parts.count - 1].text += " " + phrase.text
            } else {
                parts.append((phrase.source, phrase.text))
            }
        }
        let reader = reader
        let formatted = await withTaskGroup(of: (Int, String).self) { group in
            for (index, part) in parts.enumerated() where part.source == .lips {
                group.addTask {
                    await withCheckedContinuation { done in
                        reader.format(part.text) { done.resume(returning: (index, $0)) }
                    }
                }
            }
            return await group.reduce(into: [Int: String]()) { $0[$1.0] = $1.1 }
        }
        return parts.enumerated().map { formatted[$0.offset] ?? $0.element.text }.joined(separator: " ")
    }

    /// Everything off, and what was not read yet is dropped.
    func end(stoppingService: Bool) {
        stopCamera()
        if stoppingService { reader.stop() } else if hasLips { reader.end() }
        hasLips = false
    }
}
