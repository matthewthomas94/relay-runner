import CoreGraphics
import Foundation

/// The pixel dot matrix (branding board `relay-dot-matrix-v2`, `window.dm`):
/// dots on a fixed 5 pt grid, every one the same 3 pt circle, as the notch
/// glyph's (`SkeletonMetrics`). Brightness never changes a dot's size or alpha; it picks one of a
/// palette's eight solid colours through a 4 × 4 ordered dither. Level 0 is
/// off and never drawn. No glow, bloom or soft edges.
enum DotMatrix {
    static let pitch: CGFloat = 5
    static let diameter: CGFloat = 3

    /// Eight steps, index 0 off. RGB, 0 to 1.
    typealias Palette = [SIMD3<Double>]

    /// Speaking and playing: `STEPS`.
    static let blue = palette(0x000000, 0x09032E, 0x1A0A8B, 0x2B11E8, 0x432BEB, 0x7260F0, 0xCAC4FA, 0xFFFFFF)
    /// Listening: `LISTEN`.
    static let warm = palette(0x000000, 0x300402, 0x920C05, 0xF41509, 0xF2700C, 0xF6A05D, 0xFCDBC2, 0xFFFFFF)
    /// Idle agents: `IDLE`.
    static let grey = palette(0x000000, 0x141414, 0x2A2A2A, 0x474747, 0x6B6B6B, 0x969696, 0xC8C8C8, 0xFFFFFF)

    private static func palette(_ hex: Int...) -> Palette {
        hex.map { SIMD3(Double(($0 >> 16) & 0xFF), Double(($0 >> 8) & 0xFF), Double($0 & 0xFF)) / 255 }
    }

    static let bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// `step()`: the palette index for `level` (0 to 1) at grid cell
    /// (`ix`, `iy`), dithered.
    static func step(_ level: Double, ix: Int, iy: Int, spread: Double = 0.1) -> Int {
        if level < 0 { return 0 }
        let b = level + (Double(bayer[(iy & 3) * 4 + (ix & 3)]) / 16 - 0.47) * spread
        return b < 0.1 ? 0 : b < 0.25 ? 1 : b < 0.4 ? 2 : b < 0.56 ? 3 : b < 0.66 ? 4 : b < 0.76 ? 5 : b < 0.88 ? 6 : 7
    }

    /// A dot's centre and palette index.
    struct Dot: Equatable {
        let x: CGFloat
        let y: CGFloat
        let step: Int
    }

    /// `Dots.draw`: every dot of one step in one fill, off dots skipped.
    static func draw(_ dots: [Dot], palette: Palette, in context: CGContext) {
        let radius = diameter / 2
        for step in 1..<palette.count {
            var any = false
            for dot in dots where dot.step == step {
                context.addEllipse(in: CGRect(x: dot.x - radius, y: dot.y - radius, width: diameter, height: diameter))
                any = true
            }
            guard any else { continue }
            let rgb = palette[step]
            context.setFillColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
            context.fillPath()
        }
    }

    /// `hash()`: a value in [0, 1) for an integer cell, as the board's
    /// 32-bit integer hash.
    static func hash(_ x: Int, _ y: Int, _ z: Int = 0) -> Double {
        let h = Int32(truncatingIfNeeded: x) &* 374_761_393
            &+ Int32(truncatingIfNeeded: y) &* 668_265_263
            &+ Int32(truncatingIfNeeded: z) &* 982_451_653
        var u = UInt32(bitPattern: h)
        u = (u ^ (u >> 13)) &* 1_274_126_177
        return Double(u ^ (u >> 16)) / 4_294_967_296
    }

    /// `noise()`: smooth value noise.
    static func noise(_ x: Double, _ y: Double, _ z: Double = 0) -> Double {
        let xi = Int(x.rounded(.down)), yi = Int(y.rounded(.down)), zi = Int(z.rounded(.down))
        let xf = smooth(x - Double(xi)), yf = smooth(y - Double(yi)), zf = smooth(z - Double(zi))
        func n(_ a: Int, _ b: Int, _ c: Int) -> Double { hash(xi + a, yi + b, zi + c) }
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        return lerp(
            lerp(lerp(n(0, 0, 0), n(1, 0, 0), xf), lerp(n(0, 1, 0), n(1, 1, 0), xf), yf),
            lerp(lerp(n(0, 0, 1), n(1, 0, 1), xf), lerp(n(0, 1, 1), n(1, 1, 1), xf), yf), zf)
    }

    /// `sm()`.
    static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
