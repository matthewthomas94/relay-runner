import Foundation

// RR-648: the agent orb as a 3D body, ported from the approved draft
// (docs/design/agent-orb-3d/index.html). Pure Swift with no AppKit or UIKit,
// so the Mac app and Relay Remote (RR-649) draw the same orb.

/// The dot matrix's three palettes; each app maps a step to its own colours.
public enum AgentOrbPalette: Hashable, Sendable {
    case grey, warm, blue
}

/// How the orb's three lobes move for a state, and how bright it gets:
/// how fast they cycle, how far they stretch, how far their centres travel,
/// how far apart they sit, its palette and the brightest level it reaches.
public struct AgentOrbMotion: Equatable, Sendable {
    public var speed: Double
    public var stretch: Double
    public var wander: Double
    public var spread: Double
    public var palette: AgentOrbPalette
    public var cap: Double

    public init(speed: Double, stretch: Double, wander: Double, spread: Double,
                palette: AgentOrbPalette, cap: Double) {
        self.speed = speed
        self.stretch = stretch
        self.wander = wander
        self.spread = spread
        self.palette = palette
        self.cap = cap
    }
}

/// Where the body points and how it holds itself, in radians and multipliers.
/// `focus` is how hard it looks at something: the lobes draw in about 7 %
/// and the face brightens about 12 %. Nothing ever grows out of the body.
public struct AgentOrbPose: Equatable, Sendable {
    public var yaw = 0.0
    public var pitch = 0.0
    public var roll = 0.0
    public var focus = 0.0
    public var lean = 0.0
    public var scale = 1.0
    public var spread = 1.0
    public var glow = 1.0
    /// How far the body has dimmed to a shell that rings of light run
    /// through from back to front, 0...1. Over 0 only while the agent starts.
    public var pulse = 0.0
    /// How long the rings have been running, s.
    public var pulseTime = 0.0

    public init(yaw: Double = 0, pitch: Double = 0, roll: Double = 0, focus: Double = 0,
                lean: Double = 0, scale: Double = 1, spread: Double = 1, glow: Double = 1,
                pulse: Double = 0, pulseTime: Double = 0) {
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
        self.focus = focus
        self.lean = lean
        self.scale = scale
        self.spread = spread
        self.glow = glow
        self.pulse = pulse
        self.pulseTime = pulseTime
    }

    /// Facing the viewer, at rest: Reduce Motion's pose.
    public static let rest = AgentOrbPose()
}

/// Everything one frame of the orb needs, taken from the behaviour on the
/// thread that owns it and drawn on any other.
public struct AgentOrbFrame: Equatable, Sendable {
    public var pose: AgentOrbPose
    public var motion: AgentOrbMotion
    public var phase: Double

    public init(pose: AgentOrbPose, motion: AgentOrbMotion, phase: Double) {
        self.pose = pose
        self.motion = motion
        self.phase = phase
    }
}

/// The dot grid the orb is drawn on: `columns` by `rows` cells, `pitch`
/// apart, cell (0, 0) at `origin`. Rows count up the screen (y up), and
/// `centre` is the orb's centre in the same points.
public struct AgentOrbGrid: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var pitch: Double
    public var originX: Double
    public var originY: Double
    public var centreX: Double
    public var centreY: Double
    /// Points per body unit. The body's silhouette is about 2.3 units across.
    public var scale: Double

    public init(columns: Int, rows: Int, pitch: Double, originX: Double, originY: Double,
                centreX: Double, centreY: Double, scale: Double) {
        self.columns = columns
        self.rows = rows
        self.pitch = pitch
        self.originX = originX
        self.originY = originY
        self.centreX = centreX
        self.centreY = centreY
        self.scale = scale
    }

    /// Whole cells filling `width` by `height`, centred, with the orb in the
    /// middle at `scale`.
    public static func centred(width: Double, height: Double, pitch: Double, scale: Double) -> AgentOrbGrid {
        let columns = max(0, Int(width / pitch))
        let rows = max(0, Int(height / pitch))
        return AgentOrbGrid(
            columns: columns, rows: rows, pitch: pitch,
            originX: (width - Double(max(columns - 1, 0)) * pitch) / 2,
            originY: (height - Double(max(rows - 1, 0)) * pitch) / 2,
            centreX: width / 2, centreY: height / 2, scale: scale
        )
    }
}

/// One lit dot: its cell and its palette step, 1 (darkest) to 7 (white).
public struct AgentOrbDot: Equatable, Sendable {
    public var column: Int
    public var row: Int
    public var step: Int

    public init(column: Int, row: Int, step: Int) {
        self.column = column
        self.row = row
        self.step = step
    }
}

/// The body: the flat orb's three lobes as 3D ellipsoids, ray-marched per
/// dot cell to the field's surface and lit from the viewer's upper left.
public enum AgentOrbBody {
    /// The field's surface level.
    public static let surface: Float = 0.30
    /// Lobe radii against the flat orb's, so the three read as one blob.
    public static let grow: Double = 1.4
    /// How far from the body's centre any of it reaches, in body units. A
    /// ray outside this circle is skipped without marching.
    public static let bound: Float = 1.75
    /// The body units across the square an orb is fitted into: the frayed
    /// edge stays inside it whatever the body does.
    public static let fitSpan: Double = 2.9
    /// Samples along each ray, then bisections to the surface.
    static let marchSteps = 30
    static let bisections = 5
    /// The frayed edge, as `DotMatrix` keeps it: every dot above `solid`
    /// density, none below `gone`, a falling per-dot chance in between.
    public static let fray = (gone: 0.05, solid: 0.24)

    struct Lobe {
        var x: Float, y: Float, z: Float
        /// -2 / radius², per axis.
        var kx: Float, ky: Float, kz: Float
    }

    /// The lobes at `phase`: the flat orb's travel, the z offsets and radii
    /// of the draft, every radius ×`grow`, centred on the body so it pivots
    /// about itself.
    static func lobes(phase: Double, motion: AgentOrbMotion, spread: Double) -> [Lobe] {
        let sm = motion.stretch, w = motion.wander, sp = spread
        let st = sin(phase * 0.72) * 0.10 * sm
        let curl = sin(phase * 0.53) * 0.055 * w
        var raw: [(Double, Double, Double, Double, Double, Double)] = [
            (-0.27 * sp + curl, -0.15 * sp + sin(phase * 0.61) * 0.055 * w, 0.08 + sin(phase * 0.49) * 0.05 * w,
             0.64 + st, 0.59 / (1 + st), 0.60),
            (0.26 * sp - curl, 0.28 * sp + sin(phase * 0.47) * 0.055 * w, -0.14 + sin(phase * 0.39) * 0.05 * w,
             0.54 - st * 0.4, 0.57 + sin(phase * 0.58) * 0.045 * sm, 0.54),
            (0.20 * sp + sin(phase * 0.43) * 0.065 * w, -0.26 * sp - curl * 0.5, 0.06 + sin(phase * 0.57) * 0.05 * w,
             0.50 + sin(phase * 0.67) * 0.035 * sm, 0.47 + st * 0.4, 0.50),
        ]
        let cx = raw.reduce(0) { $0 + $1.0 } / 3
        let cy = raw.reduce(0) { $0 + $1.1 } / 3
        let cz = raw.reduce(0) { $0 + $1.2 } / 3
        for index in raw.indices {
            raw[index].0 -= cx
            raw[index].1 -= cy
            raw[index].2 -= cz
            raw[index].3 *= grow
            raw[index].4 *= grow
            raw[index].5 *= grow
        }
        return raw.map {
            Lobe(x: Float($0.0), y: Float($0.1), z: Float($0.2),
                 kx: Float(-2 / ($0.3 * $0.3)), ky: Float(-2 / ($0.4 * $0.4)), kz: Float(-2 / ($0.5 * $0.5)))
        }
    }

    @inline(__always)
    static func field(_ lobes: UnsafeBufferPointer<Lobe>, _ x: Float, _ y: Float, _ z: Float) -> Float {
        var f: Float = 0
        for l in lobes {
            let dx = x - l.x, dy = y - l.y, dz = z - l.z
            f += expf(l.kx * dx * dx + l.ky * dy * dy + l.kz * dz * dz)
        }
        return f
    }

    /// The field's gradient, which points into the body.
    @inline(__always)
    static func gradient(_ lobes: UnsafeBufferPointer<Lobe>, _ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> {
        var g = SIMD3<Float>(repeating: 0)
        for l in lobes {
            let dx = x - l.x, dy = y - l.y, dz = z - l.z
            let e = expf(l.kx * dx * dx + l.ky * dy * dy + l.kz * dz * dz)
            g += e * SIMD3(l.kx * dx, l.ky * dy, l.kz * dz)
        }
        return g * 2
    }

    /// The exponent of the most a lobe adds anywhere along a ray.
    @inline(__always)
    static func peak(_ l: Lobe, from o: SIMD3<Float>, along d: SIMD3<Float>) -> Float {
        let k = SIMD3(l.kx, l.ky, l.kz), p = o - SIMD3(l.x, l.y, l.z)
        let a = (k * d * d).sum(), b = (k * p * d).sum(), c = (k * p * p).sum()
        return c - b * b / a
    }

    /// body → world rotation, `Rz(roll) · Ry(yaw) · Rx(pitch)`, rows first.
    static func rotation(yaw: Double, pitch: Double, roll: Double) -> [[Float]] {
        let cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch), cr = cos(roll), sr = sin(roll)
        let ry: [[Double]] = [[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]]
        let rx: [[Double]] = [[1, 0, 0], [0, cp, -sp], [0, sp, cp]]
        let rz: [[Double]] = [[cr, -sr, 0], [sr, cr, 0], [0, 0, 1]]
        func mul(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
            var out: [[Double]] = [[0, 0, 0], [0, 0, 0], [0, 0, 0]]
            for i in 0..<3 {
                for j in 0..<3 {
                    var sum = 0.0
                    for k in 0..<3 { sum += a[i][k] * b[k][j] }
                    out[i][j] = sum
                }
            }
            return out
        }
        return mul(rz, mul(ry, rx)).map { $0.map(Float.init) }
    }

    /// Whether the frayed edge keeps the dot at a cell for a density.
    public static func keeps(density: Double, column: Int, row: Int) -> Bool {
        if density >= fray.solid { return true }
        if density <= fray.gone { return false }
        let t = (density - fray.gone) / (fray.solid - fray.gone)
        let chance = t * t * (3 - 2 * t)
        return AgentOrbDither.hash(column, row, 7) < chance * chance
    }

    /// The lit dots of one frame on `grid`, appended to `dots`.
    public static func render(_ frame: AgentOrbFrame, grid: AgentOrbGrid, into dots: inout [AgentOrbDot]) {
        let pose = frame.pose
        // Focus draws the whole orb in a touch; nothing pulls out of it.
        let spread = frame.motion.spread * pose.spread * (1 - 0.07 * max(0, pose.focus))
        march(Figure(
            lobes: lobes(phase: frame.phase, motion: frame.motion, spread: spread),
            rotation: rotation(yaw: pose.yaw, pitch: pose.pitch, roll: pose.roll),
            bound: bound, scale: pose.scale, lean: pose.lean * 0.12,
            glow: pose.glow * (1 + 0.12 * max(0, pose.focus)), cap: frame.motion.cap,
            pulse: pose.pulse, pulseTime: pose.pulseTime
        ), grid: grid, into: &dots)
    }

    /// Lobes to march, and how they are held and lit. The orb is one, and
    /// lip calibration's person (`AgentPersonBody`) another.
    struct Figure {
        var lobes: [Lobe]
        /// body → world, rows first.
        var rotation: [[Float]]
        /// Where the face looks out along the body's +z axis.
        var faceX: Float = 0
        var faceY: Float = 0
        /// A ray further than this from the centre is skipped.
        var bound: Float
        /// The world z every lobe lies between; nil for the `bound` sphere.
        var depth: (near: Float, far: Float)?
        /// Times the grid's scale.
        var scale = 1.0
        var lean = 0.0
        var glow = 1.0
        /// The brightest level it reaches.
        var cap: Double
        var pulse = 0.0
        var pulseTime = 0.0
    }

    static func march(_ figure: Figure, grid: AgentOrbGrid, into dots: inout [AgentOrbDot]) {
        guard grid.columns > 0, grid.rows > 0, grid.scale > 0 else { return }
        let scale = grid.scale * figure.scale
        let r = figure.rotation
        // world → body is Rᵀ. The ray's world direction (0, 0, -1) in body space:
        let db = SIMD3<Float>(-r[2][0], -r[2][1], -r[2][2])
        // Light from the viewer's upper left, in body space.
        let lw = simd_normalize3(SIMD3<Float>(-0.45, 0.55, 0.75))
        let lb = SIMD3<Float>(r[0][0] * lw.x + r[1][0] * lw.y + r[2][0] * lw.z,
                              r[0][1] * lw.x + r[1][1] * lw.y + r[2][1] * lw.z,
                              r[0][2] * lw.x + r[1][2] * lw.y + r[2][2] * lw.z)
        let glow = Float(figure.glow)
        let levelScale = figure.cap / 0.86
        let levelCap = figure.cap * 1.08
        let lean = Float(figure.lean)
        let pulse = figure.pulse
        let rings = pulse > 0.001 ? AgentOrbPulse.rings(at: figure.pulseTime) : []
        let bound = figure.bound, bound2 = bound * bound
        let threshold = surface
        let invScale = Float(1 / scale)
        let pitch = Float(grid.pitch)

        figure.lobes.withUnsafeBufferPointer { lobes in
            // The face: where the body's +z axis leaves the surface.
            let faceX = figure.faceX, faceY = figure.faceY
            var face = SIMD3<Float>(faceX, faceY, 0.5)
            var z: Float = 2.0
            while z > -0.2 {
                if field(lobes, faceX, faceY, z) > threshold { face.z = z; break }
                z -= 0.02
            }
            let faceNear: Float = -1 / (2 * 0.34 * 0.34), faceFar: Float = -1 / (2 * 0.7 * 0.7)

            // Only the rows and columns the bound circle covers.
            let reach = Double(bound) * scale + abs(Double(lean)) * scale + grid.pitch
            let firstColumn = max(0, Int(((grid.centreX - reach) - grid.originX) / grid.pitch))
            let lastColumn = min(grid.columns - 1, Int(((grid.centreX + reach) - grid.originX) / grid.pitch) + 1)
            let firstRow = max(0, Int(((grid.centreY - reach) - grid.originY) / grid.pitch))
            let lastRow = min(grid.rows - 1, Int(((grid.centreY + reach) - grid.originY) / grid.pitch) + 1)
            guard firstColumn <= lastColumn, firstRow <= lastRow else { return }
            // A body of many lobes: each ray meets only a few of them.
            let sorts = lobes.count > 3
            var met = Array(lobes)
            let originX = Float(grid.originX - grid.centreX), originY = Float(grid.originY - grid.centreY)

            for row in firstRow...lastRow {
                let wy = (originY + Float(row) * pitch) * invScale
                for column in firstColumn...lastColumn {
                    let wx = (originX + Float(column) * pitch) * invScale - lean
                    let d2 = wx * wx + wy * wy
                    if d2 > bound2 { continue }
                    // The ray starts at world z = 2, in body space.
                    let o = SIMD3<Float>(r[0][0] * wx + r[1][0] * wy + r[2][0] * 2,
                                         r[0][1] * wx + r[1][1] * wy + r[2][1] * 2,
                                         r[0][2] * wx + r[1][2] * wy + r[2][2] * 2)
                    var count = lobes.count
                    if sorts {
                        count = 0
                        for l in lobes where peak(l, from: o, along: db) > -8 {
                            met[count] = l
                            count += 1
                        }
                        if count == 0 { continue }
                    }
                    let half = (bound2 - d2).squareRoot()
                    let t0 = 2 - (figure.depth?.near ?? half), t1 = 2 - (figure.depth?.far ?? -half)
                    let dt = (t1 - t0) / Float(marchSteps)
                    var maxField: Float = 0
                    var hit: Float = -1
                    var previous = t0
                    met.withUnsafeBufferPointer { all in
                        let near = UnsafeBufferPointer(rebasing: all[..<count])
                        for i in 0...marchSteps {
                            let t = t0 + Float(i) * dt
                            let p = o + db * t
                            let f = field(near, p.x, p.y, p.z)
                            if f > maxField { maxField = f }
                            if f > threshold {
                                var lo = previous, hi = t
                                for _ in 0..<bisections {
                                    let mid = (lo + hi) / 2
                                    let q = o + db * mid
                                    if field(near, q.x, q.y, q.z) > threshold { hi = mid } else { lo = mid }
                                }
                                hit = hi
                                break
                            }
                            previous = t
                        }
                    }
                    var level: Double
                    if hit < 0 {
                        // The frayed edge: sparse dim dots where the body almost reaches.
                        guard keeps(density: Double(maxField / threshold * 0.24), column: column, row: row) else { continue }
                        level = 0.12
                    } else {
                        let p = o + db * hit
                        let g = gradient(lobes, p.x, p.y, p.z)
                        let length = (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot()
                        let n = length > 0 ? -g / length : SIMD3<Float>(0, 0, 1)
                        let lambert = max(0, n.x * lb.x + n.y * lb.y + n.z * lb.z)
                        let toEye = max(0, -(n.x * db.x + n.y * db.y + n.z * db.z))
                        let fd = p - face
                        let fd2 = fd.x * fd.x + fd.y * fd.y + fd.z * fd.z
                        let faceGlow = 0.7 * expf(fd2 * faceNear) + 0.3 * expf(fd2 * faceFar)
                        if toEye < 0.18, !keeps(density: Double(0.05 + toEye), column: column, row: row) { continue }
                        let lit = 0.12 + 0.38 * lambert * (0.55 + 0.45 * toEye) + 0.56 * faceGlow * glow
                        level = min(levelCap, Double(lit) * levelScale)
                        if pulse > 0.001 {
                            // The rings run along the body's own axis, to its
                            // face. The far side shows through, fainter: its
                            // surface is about as deep as the near one is high.
                            let far = o + db * (4 - hit)
                            let light = AgentOrbPulse.light(rings, at: Double(p.z))
                                + 0.75 * AgentOrbPulse.light(rings, at: Double(far.z))
                            level = level * (1 - 0.66 * pulse) + 0.8 * pulse * light
                        }
                    }
                    let step = AgentOrbDither.step(level: level, column: column, row: row)
                    if step > 0 { dots.append(AgentOrbDot(column: column, row: row, step: step)) }
                }
            }
        }
    }

    @inline(__always)
    private static func simd_normalize3(_ v: SIMD3<Float>) -> SIMD3<Float> {
        v / (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
    }
}

/// The rings of light that run through the body from its back to its face
/// while the agent starts, one after another for as long as that takes.
public enum AgentOrbPulse {
    /// A new ring leaves the back this often, s.
    public static let interval = 1.3
    /// One ring's way from the back to the face, s.
    static let travel = 2.3
    /// Where a ring starts and ends along the body's axis, in body units.
    static let span = (back: -1.15, front: 1.05)
    /// A ring's soft edge ahead of it, and the wake it leaves.
    static let edge = 0.13
    static let wake = 0.32

    struct Ring {
        var position: Double
        var strength: Double
    }

    /// The rings on their way `time` seconds in, brighter as they near the face.
    static func rings(at time: Double) -> [Ring] {
        guard time > 0 else { return [] }
        let newest = Int(time / interval)
        return (max(0, newest - Int(travel / interval) - 1)...newest).compactMap { index in
            let u = (time - Double(index) * interval) / travel
            guard u > 0, u < 1 else { return nil }
            let fade = smoothstep(0, 0.18, u) * (1 - smoothstep(0.86, 1, u))
            return Ring(position: span.back + (span.front - span.back) * u, strength: fade * (0.5 + 0.5 * u))
        }
    }

    /// The rings' light at a point along the axis.
    static func light(_ rings: [Ring], at position: Double) -> Double {
        rings.reduce(0) { sum, ring in
            let d = (position - ring.position) / (position > ring.position ? edge : wake)
            return max(sum, ring.strength * exp(-d * d))
        }
    }

    /// How strongly a ring is reaching the face now, 0...1.
    static func arrival(at time: Double) -> Double {
        let since = time - travel * 0.86
        guard since > -0.3 else { return 0 }
        let c = (since + 0.3).truncatingRemainder(dividingBy: interval)
        return smoothstep(0, 0.3, c) * (1 - smoothstep(0.3, 0.95, c))
    }
}

/// The dot matrix's 4 × 4 ordered dither and per-cell hash, as `DotMatrixStyle` has them.
public enum AgentOrbDither {
    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
    private static let cutoffs: [Double] = [0.1, 0.25, 0.4, 0.56, 0.66, 0.76, 0.88]

    /// The colour step (0 = off, 7 = white) for a brightness level at a cell.
    public static func step(level: Double, column: Int, row: Int, spread: Double = 0.1) -> Int {
        guard level >= 0 else { return 0 }
        let dithered = level + (bayer[(row & 3) * 4 + (column & 3)] / 16 - 0.47) * spread
        for (index, cutoff) in cutoffs.enumerated() where dithered < cutoff { return index }
        return 7
    }

    /// A stable per-cell random value in 0..<1.
    public static func hash(_ x: Int, _ y: Int, _ z: Int = 0) -> Double {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393
        h = h &+ UInt32(truncatingIfNeeded: y) &* 668_265_263
        h = h &+ UInt32(truncatingIfNeeded: z) &* 982_451_653
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return Double(h ^ (h >> 16)) / 4_294_967_296
    }
}
