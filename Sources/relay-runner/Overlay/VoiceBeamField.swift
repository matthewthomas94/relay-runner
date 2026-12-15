import CoreGraphics
import Foundation
import QuartzCore

/// The voice field along the base of the screen in the dot-matrix style:
/// same-size dots on the glyph's grid, a bell of light rising from the
/// bottom centre with the voice and rippling sideways, a bright row along
/// the edge. Warm while listening, blue while speaking.
///
/// While listening it follows the microphone (`InputLevelMeter.voice`);
/// while speaking, the reply playing on this Mac (`SpeechOutputLevel`). With
/// no level to read, as while a reply is still being prepared, it rests at
/// its quiet height (user, 2026-12-13). `ParticleFieldRenderer` owns the layer, timer and the
/// overlay's entrance and exit; this only keeps the level and draws a frame.
final class VoiceBeamField {
    enum Mode: Equatable {
        case listening
        case speaking

        var palette: DotMatrixStyle.Palette { self == .listening ? .warm : .blue }
    }

    /// Level smoothing time constants (s): rising, falling.
    static let micSmoothing = (rise: 0.05, fall: 0.22)
    /// The frayed top edge, as on the agent card's orb: every dot above
    /// `solid` is drawn, none below `gone`, and in between each survives on a
    /// fixed per-dot chance that falls toward the outside, so the field
    /// breaks up into scattered dots instead of ending on a clean line.
    static let fray = (gone: 0.05, solid: 0.5)

    static func keepsDot(value: Double, column: Int, row: Int) -> Bool {
        if value >= fray.solid { return true }
        if value <= fray.gone { return false }
        let t = (value - fray.gone) / (fray.solid - fray.gone)
        let chance = t * t * (3 - 2 * t)
        return DotMatrixStyle.hash(column, row, 11) < chance * chance
    }

    /// The microphone level, 0...1. Tests replace it.
    var microphoneLevel: () -> Double = { InputLevelMeter.voice.level() }
    /// The playing reply's level, 0...1, or nil when none plays here.
    var speechLevel: () -> Double? = { SpeechOutputLevel.shared.level() }

    private(set) var mode: Mode = .listening
    private(set) var level: Double = 0
    private var phase: Double = 0
    private var lastTick: CFTimeInterval?
    private var startedAt: CFTimeInterval?

    func setMode(_ mode: Mode) {
        guard mode != self.mode else { return }
        self.mode = mode
    }

    /// Advances the level and ripple to `now`.
    func advance(to now: CFTimeInterval, reduceMotion: Bool) {
        let dt = lastTick.map { min(0.05, max(0, now - $0)) } ?? 0
        lastTick = now
        let t = now - (startedAt ?? now)
        if startedAt == nil { startedAt = now }

        let heard = mode == .listening ? microphoneLevel() : speechLevel() ?? 0
        let raw = min(1, max(0, heard))
        if dt > 0 {
            let tau = raw > level ? Self.micSmoothing.rise : Self.micSmoothing.fall
            level += (raw - level) * (1 - exp(-dt / tau))
        }
        if !reduceMotion {
            phase += dt * (1.4 + 2.6 * voiced(at: t, reduceMotion: reduceMotion))
        }
    }

    private func voiced(at t: Double, reduceMotion: Bool) -> Double {
        let breathe = reduceMotion ? 0 : 0.05 * sin(2 * .pi * t / 4.6)
        return min(1, max(0, 0.16 + 0.84 * level + breathe))
    }

    /// The field's dot grid over `size` (points): dot centres sit at
    /// `originX + column * pitch`, `originY + row * pitch`, on whole points.
    struct Grid: Equatable {
        let cols: Int
        let rows: Int
        let originX: Double
        let originY: Double
    }

    static func grid(size: CGSize) -> Grid {
        let width = Double(size.width)
        let pitch = Double(DotMatrixStyle.pitch)
        let cols = max(0, Int(width / pitch))
        let rows = max(0, Int(Double(size.height) / pitch))
        let originX = ((width - Double(max(cols, 1) - 1) * pitch) / 2).rounded()
        return Grid(cols: cols, rows: rows, originX: originX, originY: (pitch / 2).rounded())
    }

    /// Visits each lit dot of the field over `size` (points, y up from the
    /// bottom edge), rising at most `maxRise` points: its centre and palette
    /// step. Centres sit on whole points so they land on device pixels.
    /// `rise` (0...1) lifts the field out of the bottom edge as it arrives.
    func forEachDot(size: CGSize, maxRise: Double, rise: Double = 1, now: CFTimeInterval, reduceMotion: Bool,
                    _ visit: (_ x: CGFloat, _ y: CGFloat, _ step: Int) -> Void) {
        let voiced = voiced(at: now - (startedAt ?? now), reduceMotion: reduceMotion)
        let width = Double(size.width)
        let pitch = Double(DotMatrixStyle.pitch)
        let grid = Self.grid(size: size)
        let cols = grid.cols, rows = grid.rows
        guard cols > 0, rows > 0 else { return }
        let originX = grid.originX
        let originY = grid.originY

        for col in 0..<cols {
            let x = originX + Double(col) * pitch
            let u = (x - width / 2) / (width / 2)
            let across = max(0, 1 - u * u)
            let bell = across * across
            let ripple = 0.6 + 0.25 * sin(4.7 * u - phase) + 0.15 * sin(8.3 * u + 0.6 * phase + 1.3)
            let crest = rise * bell * ripple * (0.2 + 0.8 * voiced) * maxRise
            let edge = rise * (0.3 + 0.45 * voiced) * pow(across, 0.7)
            // Above both the crest and the edge glow nothing is lit.
            let glow = edge > Self.fray.gone ? 4.5 * log(edge / Self.fray.gone) : 0
            let top = max(crest, glow)
            for row in 0..<rows {
                let y = originY + Double(row) * pitch
                if y > top { break }
                let body = crest > 0 ? max(0, 1 - (y / crest) * (y / crest)) : 0
                let value = max(body * (0.5 + 0.5 * voiced), edge * exp(-y / 4.5))
                guard Self.keepsDot(value: value, column: col, row: row) else { continue }
                let step = DotMatrixStyle.step(level: 0.04 + 0.96 * value, column: col, row: row)
                guard step > 0 else { continue }
                visit(CGFloat(x), CGFloat(y), step)
            }
        }
    }
}
