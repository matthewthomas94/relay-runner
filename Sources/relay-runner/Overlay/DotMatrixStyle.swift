import CoreGraphics
import Foundation

/// Relay's dot matrix: dots are pixels on a fixed grid, all one size, and
/// brightness picks one of eight solid colours instead of changing a dot's
/// size or opacity. A 4 x 4 ordered dither breaks ramps into pixels instead
/// of bands. The branding board (taste/relay-dot-matrix-v2) is the reference.
enum DotMatrixStyle {
    /// Grid pitch shared by the voice beam and the agent orb.
    /// Matches the notch glyph and skeleton loader: 3 pt dots, 5 pt apart.
    static let pitch: CGFloat = SkeletonLoaderView.dotPitch
    /// Every dot is the glyph's 3 pt circle.
    static let dotRadius: CGFloat = SkeletonLoaderView.dotDiameter / 2

    enum Palette: Hashable {
        /// Speaking and playback: indigo through core blue and lavender to white.
        case blue
        /// Listening: ember through red and orange to peach and white.
        case warm
        /// Agents that are neither listening nor speaking.
        case grey

        /// Eight sRGB steps; step 0 is off and never drawn.
        var steps: [SIMD3<Double>] {
            switch self {
            case .blue: return Self.hex([0x000000, 0x09032E, 0x1A0A8B, 0x2B11E8, 0x432BEB, 0x7260F0, 0xCAC4FA, 0xFFFFFF])
            case .warm: return Self.hex([0x000000, 0x300402, 0x920C05, 0xF41509, 0xF2700C, 0xF6A05D, 0xFCDBC2, 0xFFFFFF])
            case .grey: return Self.hex([0x000000, 0x141414, 0x2A2A2A, 0x474747, 0x6B6B6B, 0x969696, 0xC8C8C8, 0xFFFFFF])
            }
        }

        private static func hex(_ values: [UInt32]) -> [SIMD3<Double>] {
            values.map {
                SIMD3(Double(($0 >> 16) & 0xFF) / 255, Double(($0 >> 8) & 0xFF) / 255, Double($0 & 0xFF) / 255)
            }
        }
    }

    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
    private static let cutoffs: [Double] = [0.1, 0.25, 0.4, 0.56, 0.66, 0.76, 0.88]

    /// The colour step (0 = off, 7 = white) for a brightness level at a grid cell.
    static func step(level: Double, column: Int, row: Int, spread: Double = 0.1) -> Int {
        guard level >= 0 else { return 0 }
        let threshold = bayer[(row & 3) * 4 + (column & 3)] / 16 - 0.47
        let dithered = level + threshold * spread
        return cutoffs.firstIndex { dithered < $0 } ?? 7
    }

    /// A stable per-cell random value in 0..<1.
    static func hash(_ x: Int, _ y: Int, _ z: Int = 0) -> Double {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393
        h = h &+ UInt32(truncatingIfNeeded: y) &* 668_265_263
        h = h &+ UInt32(truncatingIfNeeded: z) &* 982_451_653
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Double(h ^ (h >> 16)) / 4_294_967_296
    }

    /// Smooth value noise in 0...1.
    static func noise(_ x: Double, _ y: Double) -> Double {
        let xi = Int(floor(x)), yi = Int(floor(y))
        func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        let xf = smooth(x - floor(x)), yf = smooth(y - floor(y))
        func n(_ a: Int, _ b: Int) -> Double { hash(xi + a, yi + b) }
        let top = n(0, 0) + (n(1, 0) - n(0, 0)) * xf
        let bottom = n(0, 1) + (n(1, 1) - n(0, 1)) * xf
        return top + (bottom - top) * yf
    }
}
