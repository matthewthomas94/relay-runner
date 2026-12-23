import Foundation
import QuartzCore

/// Thread-safe audio sample buffer. Direct port from stt-sidecar/Sources/VoiceListen/main.swift:73-103.
final class AudioBuffer: @unchecked Sendable {
    static let defaultMaxSamples = 16000 * 30
    static let sampleRate = 16000.0

    private var samples: [Float] = []
    /// When the first sample was recorded, in `CACurrentMediaTime`; nil while empty.
    private var startTime: Double?
    private let lock = NSLock()

    /// Maximum buffer size (30s at 16kHz). Prevents unbounded growth when
    /// the audio tap runs between recording sessions.
    private var maxSamples: Int? = AudioBuffer.defaultMaxSamples

    /// When false, `append` is a no-op. Set by STTEngine to avoid
    /// accumulating audio while idle in caps-lock-toggle mode.
    private var isAccepting = true

    var accepting: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return isAccepting
        }
        set {
            lock.lock()
            isAccepting = newValue
            lock.unlock()
        }
    }

    func append(_ newSamples: [Float]) {
        lock.lock()
        guard isAccepting else { lock.unlock(); return }
        if startTime == nil { startTime = CACurrentMediaTime() - Double(newSamples.count) / Self.sampleRate }
        samples.append(contentsOf: newSamples)
        trimLocked(to: maxSamples)
        lock.unlock()
    }

    func setMaxSamples(_ newMaxSamples: Int?) {
        lock.lock()
        maxSamples = newMaxSamples
        trimLocked(to: maxSamples)
        lock.unlock()
    }

    private func trimLocked(to count: Int?) {
        guard let count, samples.count > count else { return }
        dropFirstLocked(samples.count - count)
    }

    private func dropFirstLocked(_ count: Int) {
        samples.removeFirst(count)
        startTime? += Double(count) / Self.sampleRate
    }

    func get() -> [Float] {
        lock.lock()
        let copy = samples
        lock.unlock()
        return copy
    }

    /// The samples and when the first one was recorded.
    func timed() -> (samples: [Float], start: Double)? {
        lock.lock()
        defer { lock.unlock() }
        return startTime.map { (samples, $0) }
    }

    /// Meter only the latest 100 ms at 16 kHz without copying the recording.
    func recentRMS() -> Float {
        lock.lock()
        defer { lock.unlock() }
        let recent = samples.suffix(1_600)
        guard !recent.isEmpty else { return 0 }
        return sqrt(recent.reduce(Float(0)) { $0 + $1 * $1 } / Float(recent.count))
    }

    func clear() {
        lock.lock()
        samples.removeAll()
        startTime = nil
        lock.unlock()
    }

    func clearExceptKeep(_ keepCount: Int) {
        lock.lock()
        trimLocked(to: keepCount)
        lock.unlock()
    }

    func discardPrefix(upTo sampleCount: Int, keeping keepCount: Int) {
        lock.lock()
        let coveredSamples = min(max(sampleCount, 0), samples.count)
        let dropCount = max(coveredSamples - max(keepCount, 0), 0)
        if dropCount > 0 {
            dropFirstLocked(dropCount)
        }
        lock.unlock()
    }
}
