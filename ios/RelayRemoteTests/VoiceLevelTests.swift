import AVFoundation
import XCTest
@testable import RelayRemote

final class VoiceLevelTests: XCTestCase {
    private func tone(_ frequency: Double, amplitude: Float, frames: Int = 2048) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let samples = buffer.floatChannelData![0]
        for index in 0..<frames {
            samples[index] = amplitude * Float(sin(2 * Double.pi * frequency * Double(index) / 48_000))
        }
        return buffer
    }

    private func rms(dB: Float) -> Float { pow(10, dB / 20) }

    func testDecibelsMapFromSilentToFull() {
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: 0), 0)
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: rms(dB: -60)), 0, "below -52 dB is silent")
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: rms(dB: -52)), 0, accuracy: 1e-5)
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: rms(dB: -34)), 0.5, accuracy: 1e-5)
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: rms(dB: -16)), 1, accuracy: 1e-5)
        XCTAssertEqual(VoiceLevelAnalysis.level(rms: 1), 1, "louder stays at 1")
    }

    func testBufferLevelIsItsRMS() {
        XCTAssertEqual(VoiceLevelAnalysis.analyse(tone(200, amplitude: 0)), .silent)
        // A sine's RMS is its amplitude over √2: -34 dB reads halfway.
        let level = VoiceLevelAnalysis.analyse(tone(200, amplitude: rms(dB: -34) * Float(2).squareRoot())).level
        XCTAssertEqual(level, 0.5, accuracy: 0.01)
    }

    func testMicSmoothingRisesFasterThanItFalls() {
        let up = VoiceSmoothing.mic.step(0, toward: 1, dt: 0.05)
        XCTAssertEqual(up, 1 - exp(-1), accuracy: 1e-12)
        let fallen = 1 - VoiceSmoothing.mic.step(1, toward: 0, dt: 0.05)
        XCTAssertEqual(fallen, 1 - exp(-0.05 / 0.22), accuracy: 1e-12)
        XCTAssertGreaterThan(up, fallen)
        XCTAssertGreaterThan(VoiceSmoothing.mic.step(0, toward: 1, dt: 0.05),
                             VoiceSmoothing.synthetic.step(0, toward: 1, dt: 0.05), "the mic is the quicker")
        XCTAssertEqual(VoiceSmoothing.mic.step(0, toward: 1, dt: 1), up, "dt holds at 0.05 s")
        XCTAssertEqual(VoiceSmoothing.mic.step(0.3, toward: 1, dt: -1), 0.3, "no step back in time")
    }

    func testEnvelopeKeepsItsOwnClock() {
        let envelope = VoiceEnvelope()
        XCTAssertEqual(envelope.follow(1, at: 10, smoothing: .mic), 0, "the first frame has no dt")
        XCTAssertEqual(envelope.follow(1, at: 10.05, smoothing: .mic), 1 - exp(-1), accuracy: 1e-12)
    }

    @MainActor
    func testStaleMicrophoneReadsSilent() {
        let meter = MicLevelMeter()
        XCTAssertEqual(meter.level(at: 100), 0, "nothing heard yet")
        meter.update(VoiceLevel(level: 0.75), at: 100)
        XCTAssertEqual(meter.level(at: 100.2), 0.75)
        XCTAssertEqual(meter.level(at: 100.3), 0, "no buffer for 0.25 s")
    }
}
