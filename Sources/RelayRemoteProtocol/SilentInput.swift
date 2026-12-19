/// RR-646: notices a microphone that delivers pure digital silence.
///
/// A working microphone never produces exact zeros: even a silent room gives a
/// noise floor (around -64 dBFS on a built-in mic, and at least one least
/// significant bit of 16-bit audio, about -90 dBFS). A run of samples at or
/// under `epsilon` (-120 dBFS) therefore means the device is not delivering
/// audio, which is different from the user being quiet. Bluetooth headsets
/// such as AirPods have been seen to do this after connecting in headset mode.
///
/// Shared by the Mac's capture and the iPhone's recogniser. It counts samples,
/// not wall time, so it is deterministic to test; it neither allocates nor
/// locks.
public struct SilentInputDetector: Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        /// The input has just been all-zero for `seconds`.
        case becameSilent
        /// Real input arrived after a silent run of this many samples.
        case recovered(silentSamples: Int)
    }

    public static let defaultSeconds = 1.5
    /// Well under any real noise floor and under one 16-bit step (3e-5).
    public static let defaultEpsilon: Float = 1e-6

    public let sampleRate: Double
    public let thresholdSamples: Int
    public let epsilon: Float
    /// Consecutive samples at or under `epsilon`, up to the latest one.
    public private(set) var silentSamples = 0

    public init(sampleRate: Double, seconds: Double = defaultSeconds, epsilon: Float = defaultEpsilon) {
        self.sampleRate = sampleRate
        thresholdSamples = max(1, Int((sampleRate * seconds).rounded()))
        self.epsilon = epsilon
    }

    /// The input has been all-zero for at least the threshold.
    public var isSilent: Bool { silentSamples >= thresholdSamples }

    public var silentSeconds: Double { sampleRate > 0 ? Double(silentSamples) / sampleRate : 0 }

    /// Takes the next samples in order and reports a change of `isSilent`.
    public mutating func observe(_ samples: UnsafeBufferPointer<Float>) -> Change? {
        guard !samples.isEmpty else { return nil }
        let wasSilent = isSilent
        let previous = silentSamples
        var lastSound = -1
        var index = samples.count - 1
        while index >= 0 {
            if abs(samples[index]) > epsilon {
                lastSound = index
                break
            }
            index -= 1
        }
        if lastSound < 0 {
            silentSamples = previous &+ samples.count
        } else {
            silentSamples = samples.count - 1 - lastSound
        }
        switch (wasSilent, isSilent) {
        case (false, true): return .becameSilent
        case (true, false): return .recovered(silentSamples: previous)
        default: return nil
        }
    }

    public mutating func observe(_ samples: [Float]) -> Change? {
        samples.withUnsafeBufferPointer { observe($0) }
    }

    public mutating func reset() {
        silentSamples = 0
    }
}
