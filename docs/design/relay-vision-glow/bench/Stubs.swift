import AppKit
import QuartzCore

final class ParticleFieldRenderer {
    enum Theme: Hashable {
        case idle, stt, tts
        var baseHue: CGFloat { switch self { case .stt: return 0.04; case .tts: return 0.68; case .idle: return 0 } }
        var baseSaturation: CGFloat { switch self { case .stt: return 0.95; case .tts: return 0.80; case .idle: return 0 } }
        var baseHighlight: (r: CGFloat, g: CGFloat, b: CGFloat) {
            switch self { case .idle: return (1, 1, 1); case .stt: return (1.000, 0.965, 0.900); case .tts: return (0.992, 0.918, 0.859) }
        }
    }
}

enum RelayMotion {
    static let enterDuration: TimeInterval = 0.2
    static let exitDuration: TimeInterval = 0.16
    struct Curve {
        let x1: Double, y1: Double, x2: Double, y2: Double
        var mediaTimingFunction: CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
        }
    }
    static let enterCurve = Curve(x1: 0.16, y1: 1, x2: 0.3, y2: 1)
    static let exitCurve = Curve(x1: 0.4, y1: 0, x2: 1, y2: 1)
}
