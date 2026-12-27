import AVFoundation
import Foundation

/// The microphone a note is recorded from (RR-671), or a synthetic one.
@MainActor
protocol NoteMicrophone: AnyObject {
    /// It stopped by itself and could not go on.
    var onLost: (() -> Void)? { get set }
    /// `hear` is called off the main actor with each buffer, in the input's own format.
    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws
    /// Nothing is heard once this returns. `keepingSession` leaves the audio
    /// session as it is, for an interruption that may end with a resume.
    func stop(keepingSession: Bool) async
}

/// The phone's microphone, through the audio session the voice layer uses.
@MainActor
final class PhoneMicrophone: NoteMicrophone {
    enum Failure: Error { case noInput }

    var onLost: (() -> Void)?
    private let audio: AudioSessionController
    private let input: SpeechAudioInput
    private var hear: (@Sendable (AVAudioPCMBuffer) -> Void)?

    init(audio: AudioSessionController, input: SpeechAudioInput = EngineAudioInput()) {
        self.audio = audio
        self.input = input
        input.onConfigurationChange = { [weak self] in self?.inputChanged() }
    }

    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        try await audio.startNote()
        // The session is active already after an interruption that kept it.
        audio.reactivate()
        do {
            try installTap(hear)
            let input = input
            // RR-561: off the main thread, as it waits for the audio hardware.
            try await Task.detached(priority: .userInitiated) { try input.start() }.value
            self.hear = hear
        } catch {
            LifecycleLog.note("note microphone failed: \(AudioSessionController.describe(error)) app \(LifecycleLog.appState)")
            release()
            await audio.stopNote()
            throw error
        }
    }

    func stop(keepingSession: Bool) async {
        release()
        if !keepingSession { await audio.stopNote() }
    }

    private func release() {
        hear = nil
        input.removeTap()
        input.stop()
        input.reset()
    }

    private func installTap(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let format = input.format
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }
        input.installTap(format: format) { buffer, _ in hear(buffer) }
    }

    /// The engine stops itself when the route or its format changes (RR-646).
    private func inputChanged() {
        guard let hear else { return }
        input.removeTap()
        do {
            try installTap(hear)
            try input.start()
        } catch {
            LifecycleLog.note("note microphone lost: \(AudioSessionController.describe(error))")
            onLost?()
        }
    }
}

#if DEBUG
/// `--synthetic-microphone`: a voice-like tone in real time, so a note can be
/// recorded in the simulator without the Mac's microphone.
@MainActor
final class SyntheticMicrophone: NoteMicrophone {
    var onLost: (() -> Void)?
    private var task: Task<Void, Never>?

    func start(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        task?.cancel()
        task = Task.detached {
            let clock = ContinuousClock()
            var next = clock.now
            var frame = 0
            while !Task.isCancelled {
                hear(Self.tone(from: frame, count: 4_800))
                frame += 4_800
                next += .milliseconds(100)
                try? await clock.sleep(until: next)
            }
        }
    }

    func stop(keepingSession: Bool) async {
        task?.cancel()
        await task?.value
        task = nil
    }

    /// 48 kHz mono, rising and falling as speech does.
    nonisolated static func tone(from start: Int, count: Int) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!,
                                      frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            let time = Double(start + index) / 48_000
            buffer.floatChannelData![0][index] = Float(0.35 * abs(sin(time * 5)) * sin(time * 2 * .pi * 220))
        }
        return buffer
    }
}
#endif
