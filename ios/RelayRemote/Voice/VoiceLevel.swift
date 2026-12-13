import Accelerate
@preconcurrency import AVFoundation
import Observation
import SwiftUI

/// What the microphone hears, as Relay shapes it: the buffer's RMS in
/// decibels, silent at -52 dB and full at -16 dB, from 0 to 1. The Mac
/// shapes its microphone the same way.
struct VoiceLevel: Equatable, Sendable {
    var level: Float

    static let silent = VoiceLevel(level: 0)
}

/// The microphone's latest `VoiceLevel`, for the talk button's sound wave
/// and the voice beam, which move with the voice. Its own observable, so
/// the ~23 updates a second only reach those views.
@MainActor
@Observable
final class MicLevelMeter {
    /// With no buffer for this long the microphone reads as silent.
    static let staleAfter: TimeInterval = 0.25

    private(set) var current = VoiceLevel.silent
    /// When `current` arrived, in seconds since the reference date.
    private(set) var updated: TimeInterval = -.infinity

    func update(_ level: VoiceLevel, at time: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        current = level
        updated = time
    }

    /// The level at `time` (seconds since the reference date): 0 once the
    /// input has gone stale.
    func level(at time: TimeInterval) -> Double {
        time - updated > Self.staleAfter ? 0 : Double(current.level)
    }
}

extension EnvironmentValues {
    /// The phone's microphone level, set at the app root (nil in previews and samples).
    @Entry var micLevel: MicLevelMeter?
}

/// Relay's level smoothing, once a frame: each frame moves
/// `1 - exp(-dt / tau)` of the way to the raw level, `tau` shorter rising
/// than falling, with `dt` held to [0, 0.05] s.
struct VoiceSmoothing: Equatable {
    let rise: TimeInterval
    let fall: TimeInterval

    /// The microphone.
    static let mic = VoiceSmoothing(rise: 0.05, fall: 0.22)
    /// A synthetic voice, where there is no real level.
    static let synthetic = VoiceSmoothing(rise: 0.09, fall: 0.30)

    func step(_ level: Double, toward raw: Double, dt: TimeInterval) -> Double {
        let dt = min(0.05, max(0, dt))
        let tau = raw > level ? rise : fall
        return level + (raw - level) * (1 - exp(-dt / tau))
    }
}

/// A smoothed level that keeps its own frame clock (`VoiceSmoothing`).
final class VoiceEnvelope {
    private(set) var value = 0.0
    private var last: TimeInterval?

    func follow(_ raw: Double, at time: TimeInterval, smoothing: VoiceSmoothing) -> Double {
        let dt = last.map { time - $0 } ?? 0
        last = time
        value = smoothing.step(value, toward: raw, dt: dt)
        return value
    }
}

/// Measures a microphone buffer on the audio thread.
enum VoiceLevelAnalysis {
    /// `clamp((dB + 52) / 36, 0, 1)` with `dB = 20 log10(max(rms, 1e-6))`.
    static func level(rms: Float) -> Float {
        let dB = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (dB + 52) / 36))
    }

    /// The RMS of channel 0, as a level.
    static func analyse(_ buffer: AVAudioPCMBuffer) -> VoiceLevel {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return .silent }
        let channel = UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))
        return VoiceLevel(level: level(rms: vDSP.rootMeanSquare(channel)))
    }
}
