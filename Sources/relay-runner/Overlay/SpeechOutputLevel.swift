import Darwin
import Foundation

/// How loud the reply now playing is, for the voice beam.
///
/// relay-speech writes each playback buffer's RMS and the `CLOCK_UPTIME_RAW`
/// time it wrote it into a small shared file (rust/relay-speech/src/level.rs).
/// This maps that file read-only and reads both words at frame rate.
final class SpeechOutputLevel: @unchecked Sendable {
    static let shared = SpeechOutputLevel(path: "/tmp/relay_speech_level-\(getuid()).bin")

    /// A sample older than this means nothing is playing on this Mac.
    static let staleAfter: Double = 0.25
    /// How often to look for the file again while it is missing, s.
    static let retryInterval: Double = 1

    private let path: String
    private var words: UnsafePointer<UInt64>?
    private var lastAttempt: UInt64?

    init(path: String) {
        self.path = path
    }

    /// The playing voice's level, 0...1, or nil when relay-speech has
    /// published nothing recently (nothing playing here, or an older helper).
    func level(now: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) -> Double? {
        guard let words = mapped(now: now) else { return nil }
        let stamp = words[1]
        guard stamp > 0, now < stamp || Double(now - stamp) / 1e9 < Self.staleAfter else { return nil }
        return Self.level(rms: Double(bitPattern: words[0]))
    }

    /// RMS (0...1) to beam level: -50 dBFS and below is silence, -14 dBFS full.
    static func level(rms: Double) -> Double {
        let decibels = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (decibels + 50) / 36))
    }

    private func mapped(now: UInt64) -> UnsafePointer<UInt64>? {
        if let words { return words }
        if let lastAttempt, Double(now &- lastAttempt) / 1e9 < Self.retryInterval { return nil }
        lastAttempt = now
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_size >= 16 else { return nil }
        guard let base = mmap(nil, 16, PROT_READ, MAP_SHARED, fd, 0), base != MAP_FAILED else { return nil }
        words = UnsafePointer(base.assumingMemoryBound(to: UInt64.self))
        return words
    }
}
