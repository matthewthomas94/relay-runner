@preconcurrency import AVFoundation
import Foundation

/// RR-558: one Phonon utterance's audio and text. Phonon is not a streaming
/// recognizer, so, as on the Mac, live partials come from bounded snapshots:
/// every half second the current segment (at most one 15 s model window) is
/// transcribed again, and a full segment is committed and a new one begun.
/// The final text comes from the whole utterance once it ends.
struct PhononTranscript {
    static let sampleRate = 16_000
    /// Phonon's shortest input; shorter audio is padded with silence.
    static let minimumSamples = 16_000
    /// New audio needed before the next snapshot (0.5 s).
    static let stepSamples = 8_000
    /// One model window, so a snapshot never grows with the utterance.
    static let segmentSamples = 15 * 16_000

    private(set) var samples: [Float] = []
    private var segmentStart = 0
    private var snapshotEnd = 0
    private var committed = ""
    private var live = ""

    /// Committed segments followed by the current one's latest partial.
    var text: String { Self.join(committed, live) }

    mutating func append(_ more: [Float]) {
        samples.append(contentsOf: more)
    }

    /// The samples the next partial transcribes, or nil until there is at
    /// least a second of the segment and half a second more than last time.
    func nextSnapshot() -> Range<Int>? {
        let end = min(samples.count, segmentStart + Self.segmentSamples)
        guard end - segmentStart >= Self.minimumSamples, end > snapshotEnd else { return nil }
        let segmentFull = end - segmentStart == Self.segmentSamples
        guard segmentFull || end - snapshotEnd >= Self.stepSamples else { return nil }
        return segmentStart..<end
    }

    /// Takes a snapshot's text. A full segment is committed.
    mutating func apply(_ raw: String, for range: Range<Int>) {
        guard range.lowerBound == segmentStart else { return }
        live = Self.meaningful(raw) ?? ""
        snapshotEnd = range.upperBound
        if range.count >= Self.segmentSamples {
            committed = Self.join(committed, live)
            live = ""
            segmentStart = range.upperBound
        }
    }

    /// The whole utterance, padded to Phonon's shortest input.
    var finalAudio: [Float] {
        samples.count >= Self.minimumSamples
            ? samples
            : samples + [Float](repeating: 0, count: Self.minimumSamples - samples.count)
    }

    /// The trimmed text, or nil for nothing or for the phrases recognizers
    /// produce from silence (the Mac's `TranscriptFilter`).
    static func meaningful(_ raw: String) -> String? {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return hallucinations.contains(lower) ? nil : text
    }

    static let hallucinations: Set<String> = [
        "", "you", "thank you", "thanks for watching",
        "bye", "the end", "thanks", "thank you for watching",
    ]

    static func join(_ head: String, _ tail: String) -> String {
        if head.isEmpty { return tail }
        if tail.isEmpty { return head }
        return head + " " + tail
    }
}

/// Drives a `PhononTranscript`: the input tap appends 16 kHz mono buffers
/// from the audio thread, a loop publishes partials, and `finish` returns the
/// final text.
final class PhononUtterance: @unchecked Sendable {
    /// The format `SpeechRecognizer` converts the microphone to for Phonon.
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(PhononTranscript.sampleRate),
                                      channels: 1, interleaved: false)!

    private let lock = NSLock()
    private var transcript = PhononTranscript()
    private let transcribe: PhononModel.Transcribe
    private let onPartial: @Sendable (String) -> Void
    private var loop: Task<Void, Never>?

    init(transcribe: @escaping PhononModel.Transcribe, onPartial: @escaping @Sendable (String) -> Void) {
        self.transcribe = transcribe
        self.onPartial = onPartial
    }

    /// A converted tap buffer, on the audio thread.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
    }

    func append(_ samples: [Float]) {
        lock.withLock { transcript.append(samples) }
    }

    /// Starts publishing partials every `step`.
    func start(step: Duration = .milliseconds(500)) {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: step)
                guard !Task.isCancelled else { return }
                await self?.snapshot()
            }
        }
    }

    /// One partial: transcribes the current segment if it has grown enough.
    func snapshot() async {
        let next: (Range<Int>, [Float])? = lock.withLock {
            transcript.nextSnapshot().map { ($0, Array(transcript.samples[$0])) }
        }
        guard let (range, audio) = next, let raw = try? await transcribe(audio), !Task.isCancelled else { return }
        let text: String = lock.withLock {
            transcript.apply(raw, for: range)
            return transcript.text
        }
        onPartial(text)
    }

    /// Ends the partials and transcribes the whole utterance. If that fails,
    /// the latest partial is the text.
    func finish() async -> String {
        loop?.cancel()
        await loop?.value
        loop = nil
        let (audio, partial, heard): ([Float], String, Bool) = lock.withLock {
            (transcript.finalAudio, transcript.text, !transcript.samples.isEmpty)
        }
        guard heard else { return "" }
        guard let raw = try? await transcribe(audio) else { return partial }
        return PhononTranscript.meaningful(raw) ?? ""
    }

    func cancel() {
        loop?.cancel()
        loop = nil
    }
}
