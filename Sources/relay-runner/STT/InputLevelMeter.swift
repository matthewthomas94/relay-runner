import Foundation
import QuartzCore

/// How loud the voice microphone is right now, for the voice beam.
///
/// The HAL IO thread writes the latest cycle's RMS and the time it arrived;
/// the main thread reads them at frame rate. Both are single aligned 32- and
/// 64-bit words, so a read never sees a half-written value, and nothing on
/// the IO thread allocates or locks.
final class InputLevelMeter: @unchecked Sendable {
    /// The voice capture's meter. Meeting notes capture does not feed it.
    static let voice = InputLevelMeter()

    /// Input older than this reads as silence.
    static let staleAfter: CFTimeInterval = 0.25

    private let rms = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let recordedAt = UnsafeMutablePointer<Double>.allocate(capacity: 1)

    init() {
        rms.initialize(to: 0)
        recordedAt.initialize(to: -.infinity)
    }

    deinit {
        rms.deallocate()
        recordedAt.deallocate()
    }

    /// IO thread: one cycle of mono samples.
    func record(_ samples: UnsafePointer<Float>, count: Int, now: CFTimeInterval = CACurrentMediaTime()) {
        guard count > 0 else { return }
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        rms.pointee = (sum / Float(count)).squareRoot()
        recordedAt.pointee = now
    }

    func reset() {
        rms.pointee = 0
        recordedAt.pointee = -.infinity
    }

    /// 0 at -52 dBFS or quieter, 1 at -16 dBFS or louder.
    func level(now: CFTimeInterval = CACurrentMediaTime()) -> Double {
        guard now - recordedAt.pointee <= Self.staleAfter else { return 0 }
        return Self.level(rms: Double(rms.pointee))
    }

    static func level(rms: Double) -> Double {
        let decibels = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (decibels + 52) / 36))
    }
}
