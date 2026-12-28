import Foundation

// RR-665: the person of lip calibration's screen: a head and shoulders with
// no features, drawn by the agent orb's own march and light. The lobes and
// the framing are the approved design's (Figma, "Lip calibration (Dec 2026)").

/// How the person is held, as offsets from the design's own pose. Distances
/// are in body units and angles in radians; positive is towards the right and
/// the top of the picture, and counter-clockwise.
public struct AgentPersonPose: Equatable, Sendable {
    public var x = 0.0
    public var y = 0.0
    /// The nose towards the right.
    public var yaw = 0.0
    public var roll = 0.0
    /// How far a breath lifts the shoulders.
    public var lift = 0.0
    /// 1 with the user's face in view, 0 dimmed without it.
    public var presence = 1.0

    public init(x: Double = 0, y: Double = 0, yaw: Double = 0, roll: Double = 0,
                lift: Double = 0, presence: Double = 1) {
        self.x = x
        self.y = y
        self.yaw = yaw
        self.roll = roll
        self.lift = lift
        self.presence = presence
    }
}

public enum AgentPersonBody {
    /// The design's picture, in points.
    public static let width = 420.0
    public static let height = 300.0
    /// Points per body unit, and the head's middle from the left and the bottom.
    static let scale = 134.0
    static let centreX = 211.0
    static let centreY = 164.0
    /// The brightest level with a face in view, and without one.
    static let cap = (present: 0.86, absent: 0.36)

    /// Each lobe's middle and the half extents of its own surface.
    private typealias Ellipsoid = (x: Double, y: Double, z: Double, a: Double, b: Double, c: Double)
    private static let head: [Ellipsoid] = [
        (0, 0.32, -0.06, 0.60, 0.58, 0.62), (0.01, -0.24, 0.08, 0.48, 0.54, 0.48),
        (-0.60, -0.02, -0.10, 0.09, 0.13, 0.12), (0.60, -0.02, -0.10, 0.09, 0.13, 0.12),
    ]
    private static let neck: Ellipsoid = (0, -0.80, -0.20, 0.42, 0.40, 0.36)
    private static let shoulders: [Ellipsoid] = [
        (-0.46, -1.12, -0.22, 0.46, 0.23, 0.30), (0.46, -1.12, -0.22, 0.46, 0.23, 0.30),
        (-0.95, -1.54, -0.20, 0.58, 0.40, 0.38), (0.95, -1.54, -0.20, 0.58, 0.40, 0.38),
        (0, -1.70, -0.10, 0.95, 0.50, 0.42),
    ]
    /// The pose the design is drawn in.
    private static let rest = (headYaw: 0.10, headRoll: -0.06, bodyYaw: 0.05)
    /// A tilting head turns about the neck, not about its own middle.
    private static let pivotY = -0.75

    /// The grid of a picture `width` by `height` large.
    public static func grid(columns: Int, rows: Int, pitch: Double, originX: Double, originY: Double) -> AgentOrbGrid {
        AgentOrbGrid(columns: columns, rows: rows, pitch: pitch, originX: originX, originY: originY,
                     centreX: centreX, centreY: centreY, scale: scale)
    }

    static func figure(_ pose: AgentPersonPose) -> AgentOrbBody.Figure {
        func turned(_ lobe: Ellipsoid, yaw: Double, roll: Double = 0) -> Ellipsoid {
            var lobe = lobe
            (lobe.x, lobe.z) = (lobe.x * cos(yaw) + lobe.z * sin(yaw), lobe.z * cos(yaw) - lobe.x * sin(yaw))
            (lobe.x, lobe.y) = (lobe.x * cos(roll) - lobe.y * sin(roll), lobe.x * sin(roll) + lobe.y * cos(roll))
            return lobe
        }
        func moved(_ lobe: Ellipsoid, x: Double, y: Double) -> Ellipsoid {
            (lobe.x + x, lobe.y + y, lobe.z, lobe.a, lobe.b, lobe.c)
        }
        /// Where a point of the head comes to lie.
        func tilted(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
            let up = y - pivotY
            return (x * cos(pose.roll) - up * sin(pose.roll) + pose.x,
                    x * sin(pose.roll) + up * cos(pose.roll) + pivotY + pose.y + pose.lift * 0.4)
        }
        var lobes = head.map { lobe -> Ellipsoid in
            let held = turned(lobe, yaw: rest.headYaw + pose.yaw, roll: rest.headRoll)
            let place = tilted(held.x, held.y)
            return (place.x, place.y, held.z, held.a, held.b, held.c)
        }
        let bodyYaw = rest.bodyYaw + pose.yaw * 0.25
        // The shoulders come along less than the head.
        lobes.append(moved(turned(neck, yaw: bodyYaw), x: pose.x * 0.9, y: pose.y * 0.85 + pose.lift * 0.6))
        lobes += shoulders.map {
            moved(turned($0, yaw: bodyYaw), x: pose.x * 0.75, y: pose.y * 0.6 + pose.lift)
        }
        // The light on the face goes where the nose points.
        let face = tilted(0.5 * sin(pose.yaw), 0)
        return AgentOrbBody.Figure(
            lobes: lobes.map {
                func k(_ extent: Double) -> Float { Float(-2 / pow(extent / 0.776, 2)) }
                return AgentOrbBody.Lobe(x: Float($0.x), y: Float($0.y), z: Float($0.z),
                                         kx: k($0.a), ky: k($0.b), kz: k($0.c))
            },
            rotation: [[1, 0, 0], [0, 1, 0], [0, 0, 1]],
            faceX: Float(face.x), faceY: Float(face.y),
            bound: 2.2, depth: (near: 1, far: -0.9),
            cap: cap.absent + (cap.present - cap.absent) * pose.presence
        )
    }

    /// The lit dots of the person on `grid`, appended to `dots`.
    public static func render(_ pose: AgentPersonPose, grid: AgentOrbGrid, into dots: inout [AgentOrbDot]) {
        AgentOrbBody.march(figure(pose), grid: grid, into: &dots)
    }
}

/// Moves the person: it breathes and drifts a little by itself, and its head
/// follows the user's as in a mirror. Without a face it dims and settles in
/// the middle.
public struct AgentPersonBehaviour: Sendable {
    /// The user's head in the camera's unmirrored picture, as relay-lipread's
    /// `face` event has it (docs/specs/lipread-calibration.md).
    public struct Head: Equatable, Sendable {
        /// From 0 at the left and the top to 1.
        public var x: Double
        public var y: Double
        /// Degrees; positive with the nose towards the right.
        public var turn: Double
        /// Degrees; positive when turned clockwise.
        public var tilt: Double

        public init(x: Double, y: Double, turn: Double, tilt: Double) {
            self.x = x
            self.y = y
            self.turn = turn
            self.tilt = tilt
        }
    }

    /// Nil without a face.
    public var head: Head?
    /// No breathing and no drift; the head still follows the user.
    public var reduceMotion = false
    public private(set) var pose = AgentPersonPose(presence: 0)

    /// The part of the pose that follows the user, eased.
    private var followed = AgentPersonPose(presence: 0)
    private var target = AgentPersonPose(presence: 0)
    private var start: Double?
    private var last = 0.0
    private var seenAt = -Double.infinity

    /// How long a lost face is waited for; Vision misses single frames.
    static let patience = 0.3
    /// How fast the head follows, and how slowly it dims and settles, s.
    static let followTime = 0.16
    static let settleTime = 0.45
    static let breath = (seconds: 4.8, lift: 0.02)

    public init() {}

    /// Where the head goes for the user's, held inside the picture.
    static func target(for head: Head) -> AgentPersonPose {
        func limited(_ value: Double, _ limit: Double) -> Double { limit * tanh(value / limit) }
        return AgentPersonPose(
            x: limited(2.2 * (0.5 - head.x), 0.5),
            y: limited(1.2 * (0.47 - head.y), 0.16),
            yaw: limited(-head.turn * .pi / 180, 0.6),
            roll: limited(head.tilt * .pi / 180, 0.35)
        )
    }

    public mutating func advance(to now: Double) {
        let begun = start ?? now
        let step = start == nil ? 0 : min(max(now - last, 0), 0.1)
        start = begun
        last = now
        if let head {
            target = Self.target(for: head)
            seenAt = now
        } else if now - seenAt > Self.patience {
            target = AgentPersonPose(presence: 0)
        }
        let follow = 1 - exp(-step / (target.presence > 0 ? Self.followTime : Self.settleTime))
        func ease(_ path: WritableKeyPath<AgentPersonPose, Double>, _ share: Double) {
            followed[keyPath: path] += (target[keyPath: path] - followed[keyPath: path]) * share
        }
        for path in [\AgentPersonPose.x, \.y, \.yaw, \.roll] { ease(path, follow) }
        ease(\.presence, 1 - exp(-step / Self.settleTime))

        pose = followed
        guard !reduceMotion else { return }
        let t = now - begun
        pose.lift = Self.breath.lift * sin(t * 2 * .pi / Self.breath.seconds)
        pose.yaw += 0.045 * sin(t * 0.43) + 0.02 * sin(t * 0.97)
        pose.roll += 0.014 * sin(t * 0.35)
        pose.x += 0.012 * sin(t * 0.29)
    }
}
