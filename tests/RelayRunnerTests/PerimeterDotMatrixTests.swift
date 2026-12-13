import AppKit
import Metal
import XCTest
@testable import relay_runner

/// ActionGlow in the dot matrix: 3 pt dots on the 5 pt grid in the palette's
/// solid colours, brightest toward the screen edge but undulating, with clear
/// corners, and only the band near the edges drawn at all.
@MainActor
final class PerimeterDotMatrixTests: XCTestCase {
    private static let laptop = CGSize(width: 1512, height: 982)

    func testLitDotsAreSolidPaletteColoursOnTheGrid() throws {
        let (field, texture) = try makeField(size: Self.laptop)
        let colours = Set(DotMatrixStyle.Palette.warm.steps.dropFirst().map(Self.bytes))
        let pitch = DotMatrixStyle.pitch
        let cols = Int(Self.laptop.width / pitch), rows = Int(Self.laptop.height / pitch)
        let originX = (Self.laptop.width - CGFloat(cols - 1) * pitch) / 2
        let originY = (Self.laptop.height - CGFloat(rows - 1) * pitch) / 2

        for time in [0.0, 1.2, 2.7] {
            try finish(field.drawFrame(at: time, into: texture))
            let pixels = Self.pixels(texture)
            var stepsByRing: [Int: [Int]] = [:]
            for row in 0..<rows {
                for col in 0..<cols {
                    let ring = min(row, rows - 1 - row, col, cols - 1 - col)
                    guard ring <= 40 else { continue }
                    let centre = CGPoint(x: (originX + CGFloat(col) * pitch) * 2,
                                         y: (originY + CGFloat(row) * pitch) * 2)
                    // The four pixels round a dot's centre are fully inside it.
                    let samples = [(-1, -1), (0, -1), (-1, 0), (0, 0)].map {
                        pixels.at(x: Int(centre.x) + $0.0, yUp: Int(centre.y) + $0.1)
                    }
                    XCTAssertEqual(Set(samples).count, 1, "dot \(col),\(row) is one solid colour at t=\(time)")
                    let rgba = samples[0]
                    var step = 0
                    if rgba.a > 0 {
                        XCTAssertEqual(rgba.a, 255, "lit dots are opaque")
                        let rgb = [rgba.r, rgba.g, rgba.b]
                        XCTAssertTrue(colours.contains(rgb), "dot \(col),\(row) is \(rgb), not a palette step")
                        step = DotMatrixStyle.Palette.warm.steps.map(Self.bytes).firstIndex(of: rgb) ?? 0
                    }
                    stepsByRing[ring, default: []].append(step)
                    // Halfway to the next dot is always the ground.
                    let gap = pixels.at(x: Int(centre.x) + 5, yUp: Int(centre.y))
                    XCTAssertEqual(gap.a, 0, "dots keep their spacing")
                }
            }
            func mean(_ ring: Int) -> Double {
                let steps = stepsByRing[ring] ?? []
                return Double(steps.reduce(0, +)) / Double(max(1, steps.count))
            }
            // The edge row swings between white-hot and off along its length.
            let edge = stepsByRing[0] ?? []
            XCTAssertGreaterThan(edge.filter { $0 >= 6 }.count, edge.count / 10, "white stretches at t=\(time)")
            XCTAssertGreaterThan(edge.filter { $0 == 0 }.count, 0, "and dark ones at t=\(time)")
            XCTAssertGreaterThan(mean(0), mean(15))
            XCTAssertGreaterThan(mean(15), mean(35))
            // The band rounds the corners, so the screen's corners stay clear.
            XCTAssertEqual(pixels.at(x: Int(originX * 2), yUp: Int(originY * 2)).a, 0, "corner clear")

            // The middle of the screen is untouched.
            for y in stride(from: 700, to: 1_260, by: 7) {
                for x in stride(from: 1_000, to: 2_000, by: 7) {
                    XCTAssertEqual(pixels.at(x: x, yUp: y).a, 0)
                }
            }
        }
    }

    func testOnlyTheBandNearTheEdgesIsDrawnAndAFrameStaysCheap() throws {
        for size in [Self.laptop, CGSize(width: 2560, height: 1440)] {
            let (field, texture) = try makeField(size: size)
            let grid = Int(size.width / DotMatrixStyle.pitch) * Int(size.height / DotMatrixStyle.pitch)
            XCTAssertGreaterThan(field.dotCount, 0)
            // The band reaches about 15% of the short side in, at its brightest.
            XCTAssertLessThan(Double(field.dotCount) / Double(grid), 0.5,
                              "\(size): only the edge band is uploaded")

            try finish(field.drawFrame(at: 0, into: texture))
            let frames = 120
            let clock = CACurrentMediaTime()
            var last: MTLCommandBuffer?
            for frame in 0..<frames {
                last = field.drawFrame(at: Double(frame) / 60, into: texture)
                last?.waitUntilCompleted()
            }
            let milliseconds = (CACurrentMediaTime() - clock) / Double(frames) * 1_000
            print(String(format: "ActionGlow %.0fx%.0f@2x: %d dots of %d, %.3f ms a frame (encode + GPU)",
                         size.width, size.height, field.dotCount, grid, milliseconds))
            // The halftone glow it replaces took about 2.5 ms here on a laptop.
            XCTAssertLessThan(milliseconds, 8)
        }
    }

    func testReduceMotionDrawsOneStillFrame() throws {
        let (field, texture) = try makeField(size: CGSize(width: 400, height: 300))
        field.reduceMotion = { true }
        field.setActive(true, pulsing: false)
        defer { field.setActive(false, pulsing: false) }
        XCTAssertFalse(field.isAnimating)

        try finish(field.drawFrame(at: 1, into: texture))
        let first = Self.pixels(texture)
        try finish(field.drawFrame(at: 4.3, into: texture))
        XCTAssertEqual(first.bytes, Self.pixels(texture).bytes, "Reduce Motion holds the glow still")
        XCTAssertTrue(first.bytes.contains { $0 != 0 }, "and still shows it")
    }

    func testPendingConfirmationPulsesBrightnessNotOpacity() throws {
        let (field, _) = try makeField(size: CGSize(width: 400, height: 300))
        field.reduceMotion = { false }
        field.setActive(true, pulsing: true)
        defer { field.setActive(false, pulsing: false) }
        let start = CACurrentMediaTime()
        let gains = stride(from: 0.0, through: 1.4, by: 0.05).map { field.gain(at: start + $0) }
        let range = PerimeterParticleField.pulseRange
        XCTAssertEqual(gains.min()!, range.lowerBound, accuracy: 0.02)
        XCTAssertEqual(gains.max()!, range.upperBound, accuracy: 0.02)

        field.setActive(true, pulsing: false)
        XCTAssertEqual(field.gain(at: start + 0.3), 1)
        XCTAssertEqual(PerimeterParticleField.motion(pulsing: true, reduceMotion: true).brightness, range.upperBound)
    }

    func testGlowGrowsInFromTheEdgesAndPullsBackOut() throws {
        let (field, texture) = try makeField(size: Self.laptop)
        field.reduceMotion = { false }
        func lit(at now: CFTimeInterval) throws -> Int {
            try finish(field.drawFrame(at: now, into: texture))
            return Self.pixels(texture).bytes.enumerated().filter { $0.offset % 4 == 3 && $0.element > 0 }.count
        }
        field.setActive(true, pulsing: false)
        let shown = CACurrentMediaTime()
        XCTAssertEqual(field.reveal(at: shown), 0, accuracy: 0.02, "starts at the edges")
        XCTAssertEqual(field.reveal(at: shown + PerimeterParticleField.revealDuration), 1)
        let early = try lit(at: shown + PerimeterParticleField.revealDuration * 0.3)
        let full = try lit(at: shown + PerimeterParticleField.revealDuration)
        XCTAssertGreaterThan(early, 0)
        XCTAssertLessThan(early, full / 2, "the band grows in from the edges")

        field.setActive(false, pulsing: false)
        let hidden = CACurrentMediaTime()
        XCTAssertEqual(field.reveal(at: hidden), 1, accuracy: 0.05, "pulls out from where it was")
        XCTAssertLessThan(try lit(at: hidden + PerimeterParticleField.revealDuration * 0.7), full / 2,
                          "and draws back to the edges as it goes")
        XCTAssertEqual(field.reveal(at: hidden + PerimeterParticleField.revealDuration), 0)
    }

    // MARK: - Helpers

    private func makeField(size: CGSize) throws -> (PerimeterParticleField, MTLTexture) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let ready = expectation(description: "shader compiled")
        PerimeterDotRenderer.whenReady { _ in ready.fulfill() }
        wait(for: [ready], timeout: 10)

        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        let field = PerimeterParticleField(palette: .warm)
        field.setBackingScale(2)
        field.attach(to: host)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(size.width * 2), height: Int(size.height * 2), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        return (field, try XCTUnwrap(device.makeTexture(descriptor: descriptor)))
    }

    private func finish(_ commands: MTLCommandBuffer?) throws {
        try XCTUnwrap(commands, "frame drew").waitUntilCompleted()
    }

    private static func bytes(_ rgb: SIMD3<Double>) -> [UInt8] {
        [rgb.x, rgb.y, rgb.z].map { UInt8(($0 * 255).rounded()) }
    }

    struct Pixels {
        let bytes: [UInt8], width: Int, height: Int
        struct RGBA: Hashable { let r, g, b, a: UInt8 }
        /// The pixel `x` across and `yUp` up from the bottom.
        func at(x: Int, yUp: Int) -> RGBA {
            let i = ((height - 1 - yUp) * width + x) * 4
            return RGBA(r: bytes[i + 2], g: bytes[i + 1], b: bytes[i], a: bytes[i + 3])
        }
    }

    private static func pixels(_ texture: MTLTexture) -> Pixels {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(&bytes, bytesPerRow: texture.width * 4,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return Pixels(bytes: bytes, width: texture.width, height: texture.height)
    }
}
