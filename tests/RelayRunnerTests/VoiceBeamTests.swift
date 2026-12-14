import AppKit
import XCTest
@testable import relay_runner

@MainActor
final class VoiceBeamTests: XCTestCase {
    func testInputLevelMapsLoudnessAndGoesSilentWhenStale() {
        XCTAssertEqual(InputLevelMeter.level(rms: pow(10, -60.0 / 20)), 0)
        XCTAssertEqual(InputLevelMeter.level(rms: pow(10, -16.0 / 20)), 1, accuracy: 0.0001)
        XCTAssertEqual(InputLevelMeter.level(rms: pow(10, -34.0 / 20)), 0.5, accuracy: 0.0001)

        let meter = InputLevelMeter()
        var samples = [Float](repeating: 0, count: 256)
        for index in samples.indices { samples[index] = index.isMultiple(of: 2) ? 0.1 : -0.1 }
        samples.withUnsafeBufferPointer { meter.record($0.baseAddress!, count: $0.count, now: 10) }
        XCTAssertEqual(meter.level(now: 10.1), InputLevelMeter.level(rms: 0.1), accuracy: 0.0001)
        XCTAssertEqual(meter.level(now: 10 + InputLevelMeter.staleAfter + 0.01), 0, "Stale input is silence")
        meter.reset()
        XCTAssertEqual(meter.level(now: 10.1), 0)
    }

    func testListeningFieldFollowsTheMicrophone() throws {
        let quiet = try litDots(micLevel: 0)
        let loud = try litDots(micLevel: 1)
        XCTAssertGreaterThan(loud.count, quiet.count * 2, "A loud voice lights far more dots")
        XCTAssertGreaterThan(loud.maxHeight, quiet.maxHeight + 40, "and rises higher")
        XCTAssertGreaterThan(quiet.count, 0, "Silence still shows a faint edge")
    }

    func testFieldIsBrightestAtTheBottomCentreAndEmptyAtTheSides() throws {
        let image = try XCTUnwrap(screenField(micLevel: 1).renderedParticleImage)
        let pixels = try rgba(image)
        XCTAssertGreaterThan(pixels.brightness(x: image.width / 2, nearBottom: 6), 600)
        XCTAssertLessThan(pixels.brightness(x: 12, nearBottom: 6), 60)
    }

    func testFieldUsesTheDotMatrixGrid() throws {
        let field = VoiceBeamField()
        field.microphoneLevel = { 1 }
        var now: CFTimeInterval = 10
        for _ in 0..<30 { field.advance(to: now, reduceMotion: false); now += 1.0 / 30 }
        var count = 0
        field.forEachDot(size: CGSize(width: 900, height: 300), maxRise: 220, now: now, reduceMotion: false) { x, y, step in
            count += 1
            // Whole points on one 5 pt lattice, so dots land on device pixels.
            XCTAssertEqual((x - 3).truncatingRemainder(dividingBy: DotMatrixStyle.pitch), 0, accuracy: 0.001)
            XCTAssertEqual((y - 3).truncatingRemainder(dividingBy: DotMatrixStyle.pitch), 0, accuracy: 0.001)
            XCTAssert((1...7).contains(step))
        }
        XCTAssertGreaterThan(count, 500)
    }

    /// The field's top edge frays like the agent card's orb: solid dots all
    /// stay, faint ones all go, and in between some go and some stay.
    func testFieldEdgeFraysLikeTheOrb() {
        let fray = VoiceBeamField.fray
        let cells = (0..<40).flatMap { col in (0..<40).map { (col, $0) } }
        XCTAssertTrue(cells.allSatisfy { VoiceBeamField.keepsDot(value: fray.solid, column: $0.0, row: $0.1) })
        XCTAssertFalse(cells.contains { VoiceBeamField.keepsDot(value: fray.gone, column: $0.0, row: $0.1) })
        let midway = (fray.gone + fray.solid) / 2
        let kept = cells.filter { VoiceBeamField.keepsDot(value: midway, column: $0.0, row: $0.1) }.count
        XCTAssert((cells.count / 10..<cells.count * 9 / 10).contains(kept), "midway keeps \(kept) of \(cells.count)")
    }

    func testListeningIsWarmAndSpeakingIsBlue() throws {
        let warm = try rgba(XCTUnwrap(screenField(micLevel: 1).renderedParticleImage)).totals
        XCTAssertGreaterThan(Double(warm.r), Double(warm.b) * 1.4, "White core included")
        let blue = try rgba(XCTUnwrap(screenField(micLevel: 0, theme: .tts, seconds: 6).renderedParticleImage)).totals
        XCTAssertGreaterThan(Double(blue.b), Double(blue.r) * 1.4, "White core included")
    }

    func testSpeakingFieldRestsUntilTheReplyPlays() {
        let field = VoiceBeamField()
        field.speechLevel = { nil }
        field.setMode(.speaking)
        var now: CFTimeInterval = 200
        for _ in 0..<300 {
            field.advance(to: now, reduceMotion: false)
            XCTAssertEqual(field.level, 0, "Nothing said yet, nothing to follow")
            now += 1.0 / 30
        }
    }

    func testSpeakingFieldFollowsThePlayingVoice() {
        let field = VoiceBeamField()
        var voice: Double? = 1
        field.speechLevel = { voice }
        field.setMode(.speaking)
        var now: CFTimeInterval = 300
        for _ in 0..<30 { now += 1.0 / 30; field.advance(to: now, reduceMotion: false) }
        XCTAssertGreaterThan(field.level, 0.95, "A loud reply fills the field")
        voice = 0.1
        for _ in 0..<30 { now += 1.0 / 30; field.advance(to: now, reduceMotion: false) }
        XCTAssertEqual(field.level, 0.1, accuracy: 0.02, "and a quiet one drops it")
        voice = nil
        for _ in 0..<30 { now += 1.0 / 30; field.advance(to: now, reduceMotion: false) }
        XCTAssertLessThan(field.level, 0.01, "A gap after real audio is silence, not the rhythm")
    }

    func testScreenFieldSwitchesModeWithTheOverlayTheme() {
        let renderer = ParticleFieldRenderer()
        renderer.transition(to: .tts, reduceMotion: true)
        XCTAssertEqual(renderer.beam.mode, .speaking)
        renderer.transition(to: .stt, reduceMotion: true)
        XCTAssertEqual(renderer.beam.mode, .listening)
        renderer.transition(to: nil)
    }

    func testSpeechOutputLevelReadsTheSharedFile() throws {
        let path = NSTemporaryDirectory() + "speech-level-\(UUID().uuidString).bin"
        defer { unlink(path) }
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var words: [UInt64] = [pow(10, -32.0 / 20).bitPattern, now]
        try Data(bytes: &words, count: 16).write(to: URL(fileURLWithPath: path))
        let reader = SpeechOutputLevel(path: path)
        XCTAssertEqual(try XCTUnwrap(reader.level(now: now)), 0.5, accuracy: 0.0001)
        XCTAssertNil(reader.level(now: now + 300_000_000), "A stale sample means nothing is playing")
        XCTAssertNil(SpeechOutputLevel(path: path + ".missing").level(now: now))
        XCTAssertEqual(SpeechOutputLevel.level(rms: pow(10, -14.0 / 20)), 1, accuracy: 0.0001)
        XCTAssertEqual(SpeechOutputLevel.level(rms: 0), 0)
    }

    // MARK: - Helpers

    private func screenField(
        micLevel: Double, theme: ParticleFieldRenderer.Theme = .stt, seconds: Double = 1.5
    ) -> ParticleFieldRenderer {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer()
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 2)
        renderer.beam.microphoneLevel = { micLevel }
        renderer.beam.speechLevel = { nil }
        renderer.transition(to: theme, now: 50)
        var now: CFTimeInterval = 50
        while now < 50 + seconds { renderer.renderFrame(at: now); now += 0.033 }
        renderer.transition(to: nil)
        return renderer
    }

    private func litDots(micLevel: Double) throws -> (count: Int, maxHeight: Int) {
        let image = try XCTUnwrap(screenField(micLevel: micLevel).renderedParticleImage)
        let pixels = try rgba(image)
        var count = 0, top = 0
        for row in 0..<image.height {
            for col in 0..<image.width where pixels.data[(row * image.width + col) * 4 + 3] > 0 {
                count += 1
                top = max(top, image.height - row)
            }
        }
        return (count, top / 2)
    }

    private struct Pixels {
        let data: [UInt8]
        let width: Int
        let height: Int
        var totals: (r: Int, g: Int, b: Int) {
            var r = 0, g = 0, b = 0
            for index in stride(from: 0, to: data.count, by: 4) {
                r += Int(data[index]); g += Int(data[index + 1]); b += Int(data[index + 2])
            }
            return (r, g, b)
        }
        /// Summed channel values in a column band near the bottom edge (pixels).
        func brightness(x: Int, nearBottom pixels: Int) -> Int {
            var total = 0
            for row in (height - pixels * 2)..<height {
                for col in max(0, x - 8)..<min(width, x + 8) {
                    let index = (row * width + col) * 4
                    total = max(total, Int(data[index]) + Int(data[index + 1]) + Int(data[index + 2]))
                }
            }
            return total
        }
    }

    private func rgba(_ image: CGImage) throws -> Pixels {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Pixels(data: data, width: image.width, height: image.height)
    }
}
