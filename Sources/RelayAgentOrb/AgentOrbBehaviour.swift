import Foundation

/// RR-648: what the agent is doing, held until it changes.
public enum AgentOrbState: String, CaseIterable, Sendable {
    /// The agent is not running: a dimmer, slower orb that looks straight ahead.
    case stopped
    /// Its session is starting: rings of light run through it from back to
    /// front, one after another, until it is ready.
    case starting
    /// Standing by: it glances around every 1–3 s, sometimes back at you.
    case idle
    /// The mic is open for it: it faces you, leans in and brightens with your voice.
    case listening
    /// A turn was sent and nothing runs yet: it looks up and away.
    case thinking
    /// Between tool calls: it faces forward, busy, a little down.
    case working
    /// Its reply is playing: it talks to you, brightening as it speaks.
    case responding

    /// The flat orb's motion per state (`ParticleFieldRenderer.OrbActivity`):
    /// speed, stretch, wander, spread, palette and cap are unchanged.
    public var motion: AgentOrbMotion {
        switch self {
        case .stopped: return AgentOrbMotion(speed: 1.4, stretch: 0.9, wander: 0.9, spread: 0.85, palette: .grey, cap: 0.74)
        case .starting: return AgentOrbMotion(speed: 2.6, stretch: 1.2, wander: 1.2, spread: 1, palette: .grey, cap: 1)
        case .idle: return AgentOrbMotion(speed: 1.8, stretch: 1.2, wander: 1.2, spread: 1, palette: .grey, cap: 0.86)
        case .listening: return AgentOrbMotion(speed: 2.4, stretch: 1.6, wander: 1.1, spread: 0.95, palette: .warm, cap: 0.96)
        case .thinking, .working:
            return AgentOrbMotion(speed: 3.2, stretch: 1.1, wander: 2, spread: 1.12, palette: .grey, cap: 0.96)
        case .responding: return AgentOrbMotion(speed: 2.8, stretch: 2, wander: 1.5, spread: 1.05, palette: .blue, cap: 1.04)
        }
    }

    /// Listening and responding follow a voice's level.
    public var followsVoice: Bool { self == .listening || self == .responding }
}

/// RR-648: a short gesture the orb plays over its state.
public enum AgentOrbMoment: String, CaseIterable, Sendable {
    case heard, nod, shake, question, permission, done
    case command, read, edit, search, web, fetch, agent
    case compact, ticket, dispatch, failed

    /// How long it plays once. A held moment repeats its motion instead.
    public var duration: Double {
        switch self {
        case .heard: return 0.8
        case .nod, .shake: return 0.9
        case .question, .fetch, .compact: return 2.6
        case .permission, .command, .read, .edit, .web, .agent: return 3.2
        case .done, .ticket: return 1.3
        case .search: return 2.8
        case .dispatch: return 1.9
        case .failed: return 1.1
        }
    }

    /// A tool's moment, by the chat's verb for the call (`AgentChatToolStep.verb`).
    /// Nil for any other tool, which gets the gentle working look.
    public static func tool(verb: String) -> AgentOrbMoment? {
        switch verb {
        case "Ran": return .command
        case "Read": return .read
        case "Edited", "Wrote": return .edit
        case "Searched": return .search
        case "Searched the web": return .web
        case "Fetched": return .fetch
        case "Asked": return .agent
        default: return nil
        }
    }

    /// A tool's moment plays at least this long, so a quick tool still reads.
    public static let minimumHold: Double = 0.8
    /// Ease in and out of every moment, s.
    public static let easeIn: Double = 0.22
    public static let easeOut: Double = 0.32
}

/// A small piece of business the orb plays while it thinks or works with no
/// moment playing, so a long turn never holds one pose.
public enum AgentOrbBeat: String, CaseIterable, Sendable {
    case scan, glance, nod, ponder, checkIn, gather, lookUp, hmm

    /// The beats each state draws from. Other states play none.
    public static func pool(for state: AgentOrbState) -> [AgentOrbBeat] {
        switch state {
        case .working: return [.scan, .glance, .nod, .ponder, .checkIn, .gather]
        case .thinking: return [.lookUp, .ponder, .hmm, .gather, .glance, .checkIn]
        default: return []
        }
    }

    /// How long one plays, s.
    public var duration: ClosedRange<Double> {
        switch self {
        case .scan: return 2.4...3.4
        case .glance: return 1.3...1.9
        case .nod: return 1.0...1.2
        case .ponder: return 2.0...3.0
        case .checkIn: return 1.3...1.7
        case .gather: return 1.4...1.8
        case .lookUp: return 1.8...2.6
        case .hmm: return 1.1...1.4
        }
    }

    /// Before the first beat of a state, s.
    public static let firstDelay = 0.8
    /// Between beats, s.
    public static let rest: ClosedRange<Double> = 0.4...1.4
    /// After a moment ends, before the next beat, s.
    public static let restAfterMoment = 0.6
    public static let easeIn = 0.35
    public static let easeOut = 0.4
}

/// What drives one agent's orb from outside: the state it holds, a moment it
/// holds while something lasts (a tool running, a permission waiting), and
/// the one-shot moments posted so far, each with a serial so a view that
/// reads the cue every frame plays each one once.
public struct AgentOrbCue: Equatable, Sendable {
    public var state: AgentOrbState?
    public var hold: AgentOrbMoment?
    public var pulses: [Pulse] = []

    public struct Pulse: Equatable, Sendable {
        public var serial: Int
        public var moment: AgentOrbMoment
        public init(serial: Int, moment: AgentOrbMoment) {
            self.serial = serial
            self.moment = moment
        }
    }

    public init(state: AgentOrbState? = nil, hold: AgentOrbMoment? = nil, pulses: [Pulse] = []) {
        self.state = state
        self.hold = hold
        self.pulses = pulses
    }

    /// How many recent pulses a cue keeps.
    public static let pulseMemory = 8

    public mutating func post(_ moment: AgentOrbMoment) {
        pulses.append(Pulse(serial: (pulses.last?.serial ?? 0) + 1, moment: moment))
        if pulses.count > Self.pulseMemory { pulses.removeFirst(pulses.count - Self.pulseMemory) }
    }
}

/// RR-648: one agent orb's behaviour, the draft's `Agent`: yaw, pitch, roll,
/// focus, lean, scale, spread and glow on critically damped springs, a state
/// it holds, moments it plays with ease in and out, and fast additive
/// offsets for nods and taps. Time is in seconds on any monotonic clock.
public struct AgentOrbBehaviour: Sendable {
    public private(set) var state: AgentOrbState
    public private(set) var stateStart: Double
    /// The motion shown now, easing toward the state's.
    public private(set) var motion: AgentOrbMotion
    public private(set) var phase: Double
    /// The cursor's offset from the orb's centre in orb half-widths, y down,
    /// while it tracks the cursor; nil otherwise.
    public var cursor: (dx: Double, dy: Double)? {
        didSet { if cursor == nil, oldValue != nil { settling = true } }
    }
    /// The pointer is over the orb's card: it leans in and brightens.
    public var hover = false
    /// The voice it listens to or speaks with, 0...1.
    public var level = 0.0

    private var springs = [Spring](repeating: Spring(), count: Channel.allCases.count)
    private var goal = (yaw: 0.0, pitch: 0.0, roll: 0.0)
    private var nextGlance = 0.0
    /// The cursor just left: face forward before glancing around again.
    private var settling = false
    private var amp = 0.0
    private var offset = (yaw: 0.0, pitch: 0.0, roll: 0.0)
    private var held: Playing?
    private var pulse: Playing?
    private var lastPulseSerial: Int?
    private var rng: SplitMix
    /// Its own generator, so beats never change where idle glances go.
    private var beatRng: SplitMix
    private var beat: PlayingBeat?
    private var lastBeat: AgentOrbBeat?
    private var nextBeat = 0.0
    private var lastToolSide: Double = 0
    private var sameSideRun = 0
    private var clock: Double?
    /// How long the starting rings have run; they run on while they fade out.
    private var pulseTime = 0.0

    struct Playing: Sendable {
        var moment: AgentOrbMoment
        var start: Double
        /// When it has eased out; nil while held.
        var end: Double?
        var held: Bool
        /// -1 or 1: which side a tool's pose turns to, chosen as it starts,
        /// so the orb doesn't always look the same way (user, 2026-12-20:
        /// it looked to the right far too much while working).
        var side: Double = 1
    }

    enum Channel: Int, CaseIterable {
        case yaw, pitch, roll, focus, lean, scale, spread, glow, pulse

        var rest: Double {
            switch self {
            case .scale, .spread, .glow: return 1
            default: return 0
            }
        }

        var stiffness: Double {
            switch self {
            case .yaw: return 55
            case .pitch: return 60
            case .roll: return 40
            case .focus: return 70
            case .lean: return 30
            case .scale: return 45
            case .spread: return 40
            case .glow: return 30
            case .pulse: return 40
            }
        }
    }

    struct Spring: Sendable {
        var x = 0.0
        var v = 0.0
    }

    /// The longest stretch of time one advance simulates; after a pause the
    /// orb picks up where it was instead of replaying what it missed.
    public static let maximumCatchUp: Double = 0.5
    /// The spring step.
    public static let step: Double = 1.0 / 60

    public init(state: AgentOrbState = .idle, phase: Double = 0, seed: UInt64 = 0, now: Double = 0) {
        self.state = state
        stateStart = now
        motion = state.motion
        self.phase = phase
        rng = SplitMix(seed: seed)
        beatRng = SplitMix(seed: seed ^ 0xB3A7_0F5E_ED12_9C41)
        nextBeat = now + AgentOrbBeat.firstDelay
        for channel in Channel.allCases { springs[channel.rawValue].x = channel.rest }
    }

    // MARK: Driving it

    public mutating func setState(_ next: AgentOrbState, now: Double) {
        guard next != state else { return }
        // Powered up: it perks up and nods at you.
        if state == .starting, next != .stopped { play(.done, now: now) }
        if next == .starting { pulseTime = 0 }
        state = next
        stateStart = now
        // Let the new state's pose settle before any business.
        beat = nil
        nextBeat = now + AgentOrbBeat.firstDelay
    }

    /// Plays a moment once. A tool's moment plays for `minimumHold`.
    public mutating func play(_ moment: AgentOrbMoment, now: Double) {
        if Self.isToolMoment(moment) {
            // Already holding it: the running tool carries on.
            if let held, held.moment == moment, held.end == nil { return }
            held = Playing(moment: moment, start: now, end: nil, held: true, side: nextToolSide())
            release(now: now)
            return
        }
        pulse = Playing(moment: moment, start: now, end: now + moment.duration, held: false)
    }

    /// Holds a moment until it changes or is released with nil. Nil also
    /// ends a held moment, after its minimum and an ease out.
    public mutating func hold(_ moment: AgentOrbMoment?, now: Double) {
        if let moment {
            if let held, held.moment == moment, held.end == nil { return }
            held = Playing(moment: moment, start: now, end: nil, held: true, side: nextToolSide())
        } else {
            release(now: now)
        }
    }

    /// The side the next tool turns to: either way at random, but never the
    /// same side more than twice running.
    private mutating func nextToolSide() -> Double {
        var side: Double = beatRng.next() < 0.5 ? -1 : 1
        if sameSideRun >= 2, side == lastToolSide { side = -side }
        sameSideRun = side == lastToolSide ? sameSideRun + 1 : 1
        lastToolSide = side
        return side
    }

    private mutating func release(now: Double) {
        guard var playing = held, playing.end == nil else { return }
        playing.end = max(now + AgentOrbMoment.easeOut, playing.start + AgentOrbMoment.minimumHold)
        held = playing
    }

    /// Takes the cue: its state, its held moment and any pulse not yet played.
    /// The first cue a behaviour sees plays none of its old pulses.
    public mutating func apply(_ cue: AgentOrbCue, now: Double) {
        if let state = cue.state { setState(state, now: now) }
        hold(cue.hold, now: now)
        // Several since the last frame: only the newest plays.
        if let seen = lastPulseSerial, let latest = cue.pulses.last(where: { $0.serial > seen }) {
            play(latest.moment, now: now)
        }
        lastPulseSerial = max(lastPulseSerial ?? 0, cue.pulses.last?.serial ?? 0)
    }

    static func isToolMoment(_ moment: AgentOrbMoment) -> Bool {
        switch moment {
        case .command, .read, .edit, .search, .web, .fetch, .agent: return true
        default: return false
        }
    }

    /// The moment playing now, if any: a one-shot over a held one.
    public var activeMoment: AgentOrbMoment? { pulse?.moment ?? held?.moment }

    // MARK: Time

    /// Advances to `now` in spring steps, at most `maximumCatchUp` at a time.
    public mutating func advance(to now: Double) {
        guard let last = clock else { clock = now; return }
        guard now > last else { return }
        var remaining = min(now - last, Self.maximumCatchUp)
        var time = now - remaining
        while remaining > 1e-9 {
            let dt = min(remaining, Self.step)
            time += dt
            update(now: time, dt: dt)
            remaining -= dt
        }
        clock = now
    }

    /// The pose to draw: the springs plus the fast offsets.
    public var pose: AgentOrbPose {
        func x(_ channel: Channel) -> Double { springs[channel.rawValue].x }
        return AgentOrbPose(
            yaw: x(.yaw) + offset.yaw, pitch: x(.pitch) + offset.pitch, roll: x(.roll) + offset.roll,
            focus: max(0, x(.focus)), lean: x(.lean), scale: x(.scale), spread: x(.spread), glow: x(.glow),
            pulse: min(1, max(0, x(.pulse))), pulseTime: pulseTime
        )
    }

    /// One frame to draw with this behaviour as it is now.
    public var frame: AgentOrbFrame { AgentOrbFrame(pose: pose, motion: motion, phase: phase) }

    /// Targets the springs move toward this step.
    struct Targets {
        var values: [Double]
        var stiffness = 1.0

        subscript(_ channel: Channel) -> Double {
            get { values[channel.rawValue] }
            set { values[channel.rawValue] = newValue }
        }

        /// The draft's `set`: eases a target toward `value` by the moment's envelope.
        mutating func ease(_ channel: Channel, _ value: Double, _ e: Double) {
            values[channel.rawValue] += (value - values[channel.rawValue]) * e
        }
    }

    private mutating func update(now: Double, dt: Double) {
        let target = state.motion
        let blend = min(1, dt * 2.5)
        motion.speed += (target.speed - motion.speed) * blend
        motion.stretch += (target.stretch - motion.stretch) * blend
        motion.wander += (target.wander - motion.wander) * blend
        motion.spread += (target.spread - motion.spread) * blend
        motion.cap += (target.cap - motion.cap) * blend
        motion.palette = target.palette
        phase += motion.speed * dt
        pulseTime += dt

        let cursorGaze = cursor.map { (yaw: atan2($0.dx, 1.4), pitch: atan2($0.dy, 1.8)) }
        gazeGoals(now: now, cursor: cursorGaze)
        var o = Targets(values: Channel.allCases.map(\.rest))
        o[.yaw] = goal.yaw
        o[.pitch] = goal.pitch
        o[.roll] = goal.roll
        var add = (yaw: 0.0, pitch: 0.0, roll: 0.0)
        let heard = state.followsVoice ? max(0, min(1, level)) : 0
        amp += (heard - amp) * min(1, dt * 14)
        holdState(now - stateStart, &o, &add, cursor: cursorGaze)
        if hover {
            o[.scale] *= 1.04
            o[.glow] *= 1.08
        }
        if let playing = pulse, let end = playing.end, now >= end { pulse = nil }
        if let playing = held, let end = playing.end, now >= end { held = nil }
        if let playing = pulse ?? held {
            let t = now - playing.start
            var envelope = smoothstep(0, AgentOrbMoment.easeIn, t)
            if let end = playing.end { envelope = min(envelope, smoothstep(0, AgentOrbMoment.easeOut, end - now)) }
            let duration = playing.moment.duration
            // A held moment sweeps back and forth instead of jumping back to its start.
            var u = t / duration
            if playing.held { let cycle = u.truncatingRemainder(dividingBy: 2); u = cycle > 1 ? 2 - cycle : cycle }
            let tool = playing.held && pulse == nil && Self.isToolMoment(playing.moment)
            // A long tool turns to the other side after each look away.
            let side = tool ? Self.toolSide(playing.side, t: t) : playing.side
            Self.motion(playing.moment, t: t, u: min(1, max(0, u)), side: side, &o, &add, envelope)
            // A long tool doesn't hold one pose: now and then it looks away from it.
            if tool, playing.end == nil {
                Self.interlude(t, side: side, &o, &add)
            }
            beat = nil
            nextBeat = max(nextBeat, now + AgentOrbBeat.restAfterMoment)
        } else {
            scheduleBeat(now: now)
            if let beat {
                let t = now - beat.start
                let e = smoothstep(0, AgentOrbBeat.easeIn, t) * smoothstep(0, AgentOrbBeat.easeOut, beat.end - now)
                Self.beatMotion(beat.kind, t: t, u: min(1, t / (beat.end - beat.start)), side: beat.side, &o, &add, e)
            }
        }
        for channel in Channel.allCases {
            let k = channel.stiffness * o.stiffness
            let damping = 2 * k.squareRoot() * 0.9
            var spring = springs[channel.rawValue]
            spring.v += (k * (o[channel] - spring.x) - damping * spring.v) * dt
            spring.x += spring.v * dt
            springs[channel.rawValue] = spring
        }
        offset = add
    }

    private mutating func gazeGoals(now: Double, cursor: (yaw: Double, pitch: Double)?) {
        if let cursor {
            goal = (cursor.yaw, cursor.pitch, -cursor.yaw * 0.12)
        } else if state == .stopped || state == .starting {
            goal = (0, 0, 0)
        } else if settling {
            settling = false
            goal = (0, 0, 0)
            nextGlance = now + rng.range(1.1, 3.0)
        } else if now > nextGlance {
            if rng.next() < 0.3 {
                goal = (0, 0, 0)
            } else {
                let yaw = rng.range(-1.15, 1.15)
                goal = (yaw, rng.range(-0.45, 0.4), -yaw * 0.07 + rng.range(-0.05, 0.05))
            }
            nextGlance = now + rng.range(1.1, 3.0)
        }
    }

    /// The held state's motion, `t` seconds in.
    private func holdState(_ t: Double, _ o: inout Targets, _ add: inout (yaw: Double, pitch: Double, roll: Double),
                           cursor: (yaw: Double, pitch: Double)?) {
        switch state {
        case .stopped, .idle:
            break
        case .starting:
            // Turns slowly, so the rings read as running through a body, and
            // its face brightens and swells a little as each one reaches it.
            let arrival = AgentOrbPulse.arrival(at: pulseTime)
            o[.pulse] = 1
            o[.yaw] = cursor?.yaw ?? 0.5 * sin(t * 0.8)
            o[.pitch] = cursor?.pitch ?? 0.2 + 0.12 * sin(t * 0.55)
            o[.scale] = 0.97 + 0.07 * arrival
            o[.glow] = 0.6 + 0.9 * arrival
        case .listening:
            // Faces you, leans in, tilts with interest, nods along, brightens with your voice.
            let fy = cursor?.yaw ?? 0.08 * sin(t * 0.4), fp = cursor?.pitch ?? 0.05
            o[.yaw] = fy
            o[.pitch] = fp
            o[.roll] = 0.10 * sin(t * 0.5) + 0.06
            o[.focus] = 0
            o[.lean] = 0
            o[.scale] = 1.05
            o[.glow] = 1 + 0.45 * amp
            let c = t.truncatingRemainder(dividingBy: 2.7) / 2.7
            if c > 0.72 { add.pitch += 0.14 * sin((c - 0.72) / 0.28 * .pi) }
            if cursor == nil, t.truncatingRemainder(dividingBy: 7.3) > 6.4 {
                // A glance aside, taking it in.
                o[.yaw] = fy + 0.42
                o[.pitch] = fp - 0.12
            }
        case .thinking:
            // Looks up and away, turns it over slowly, gathers itself in.
            o[.yaw] = -0.3 + 0.12 * sin(t * 0.6)
            o[.pitch] = -0.32 + 0.05 * sin(t * 0.8)
            o[.roll] = 0.12 * sin(t * 0.45)
            o[.focus] = 0
            o[.lean] = 0
            o[.spread] = 0.9
            o[.scale] = 0.98
            o[.glow] = 0.85 + 0.12 * sin(t * 2.4)
        case .working:
            // Between tools: faces forward, busy, a little down.
            o[.yaw] = 0.05 * sin(t * 0.7)
            o[.pitch] = 0.1
            o[.roll] = 0
            o[.focus] = 0
            o[.lean] = 0
        case .responding:
            // Talks to you: gentle sweeps, nods on stressed syllables, brightens as it speaks.
            let fy = cursor?.yaw ?? 0.16 * sin(t * 0.7), fp = cursor?.pitch ?? 0
            o[.yaw] = fy
            o[.pitch] = fp
            o[.roll] = 0.06 * sin(t * 0.9)
            o[.focus] = 0
            o[.lean] = 0
            add.pitch += 0.10 * amp * sin(t * 7.5)
            add.yaw += 0.04 * amp * sin(t * 5.1)
            o[.glow] = 1 + 0.5 * amp
            o[.scale] = 1 + 0.035 * amp
            if cursor == nil, t.truncatingRemainder(dividingBy: 6.1) > 5.3 {
                // Recalling something.
                o[.yaw] = 0.5
                o[.pitch] = -0.3
            }
        }
    }

    // MARK: Beats

    struct PlayingBeat: Sendable {
        var kind: AgentOrbBeat
        var start: Double
        var end: Double
        /// -1 or 1: which way a sideways beat goes.
        var side: Double
    }

    /// While it thinks or works with no moment playing, it plays one beat
    /// after another with a short rest between, never the same one twice running.
    private mutating func scheduleBeat(now: Double) {
        let pool = AgentOrbBeat.pool(for: state)
        guard !pool.isEmpty else { beat = nil; return }
        if let current = beat {
            guard now >= current.end else { return }
            beat = nil
            nextBeat = now + beatRng.range(AgentOrbBeat.rest.lowerBound, AgentOrbBeat.rest.upperBound)
            return
        }
        guard now >= nextBeat else { return }
        var kind = pool[min(pool.count - 1, Int(beatRng.next() * Double(pool.count)))]
        if kind == lastBeat, let index = pool.firstIndex(of: kind) { kind = pool[(index + 1) % pool.count] }
        lastBeat = kind
        let length = beatRng.range(kind.duration.lowerBound, kind.duration.upperBound)
        beat = PlayingBeat(kind: kind, start: now, end: now + length, side: beatRng.next() < 0.5 ? -1 : 1)
    }

    /// The beat playing now, if any.
    public var activeBeat: AgentOrbBeat? { beat?.kind }

    /// A beat's motion over the held state: `t` seconds in, `u` through it, `e` its envelope.
    static func beatMotion(_ kind: AgentOrbBeat, t: Double, u: Double, side: Double, _ o: inout Targets,
                           _ add: inout (yaw: Double, pitch: Double, roll: Double), _ e: Double) {
        switch kind {
        case .scan:
            // Looks down over the work, sweeping slowly across it.
            let f = t.truncatingRemainder(dividingBy: 1.6) / 1.6
            let sweep = f < 0.8 ? -0.35 + 0.7 * (f / 0.8) : 0.35 - 0.7 * ((f - 0.8) / 0.2)
            o.ease(.pitch, 0.3, e); o.ease(.yaw, sweep * side, e); o.ease(.roll, 0.03 * side, e)
        case .glance:
            // Checks something off to one side.
            o.ease(.yaw, 0.7 * side, e); o.ease(.pitch, -0.08, e); o.ease(.roll, -0.06 * side, e)
            o.stiffness = 1.5
        case .nod:
            // "Right, right": two small nods to itself.
            o.ease(.yaw, 0.1 * side, e); o.ease(.pitch, 0.06, e)
            add.pitch += 0.16 * sin(u * 4 * .pi) * e
        case .ponder:
            // Tilts its head and turns it over.
            o.ease(.yaw, 0.25 * side, e); o.ease(.pitch, -0.12, e); o.ease(.roll, 0.22 * side, e)
            o.ease(.scale, 0.97, e)
            add.yaw += 0.03 * sin(t * 1.7) * e
        case .checkIn:
            // Looks back at you for a moment, a little brighter.
            o.ease(.yaw, 0, e); o.ease(.pitch, 0, e); o.ease(.roll, 0, e)
            o.ease(.scale, 1.04, e); o.ease(.glow, 1.12, e)
            add.pitch += 0.08 * sin(min(1, u * 2) * .pi) * e
        case .gather:
            // Draws itself in and brightens, then lets go.
            let s = sin(u * .pi)
            o.ease(.spread, 1 - 0.25 * s, e); o.ease(.scale, 1 - 0.06 * s, e); o.ease(.glow, 1 + 0.3 * s, e)
            add.roll += 0.08 * sin(u * 2 * .pi) * side * e
        case .lookUp:
            // Looks up to the other side, searching for the idea.
            o.ease(.yaw, 0.55 * side, e); o.ease(.pitch, -0.4, e); o.ease(.roll, 0.1 * side, e)
            add.yaw += 0.04 * sin(t * 1.3) * e
        case .hmm:
            // A small "hmm": a tilt and a slow bob.
            o.ease(.pitch, -0.15, e); o.ease(.roll, -0.12 * side, e)
            add.pitch += 0.1 * sin(u * 3 * .pi) * e
        }
    }

    /// Every `interludePeriod` after the first `interludeStart` seconds of a
    /// held tool, it looks away from the tool for `interludeLength`: back at
    /// you, down at what came out, then up to think, in turn.
    public static let interludeStart = 3.0
    public static let interludePeriod = 4.5
    public static let interludeLength = 2.0

    /// A held tool's side `t` seconds in: it changes sides halfway through
    /// each look away, while the look away hides the turn.
    static func toolSide(_ side: Double, t: Double) -> Double {
        let k = t - interludeStart - interludeLength / 2
        guard k >= 0 else { return side }
        return (Int(k / interludePeriod) + 1).isMultiple(of: 2) ? side : -side
    }

    static func interlude(_ t: Double, side: Double, _ o: inout Targets,
                          _ add: inout (yaw: Double, pitch: Double, roll: Double)) {
        guard t >= interludeStart else { return }
        let k = t - interludeStart
        let cycle = Int(k / interludePeriod)
        let local = k - Double(cycle) * interludePeriod
        guard local < interludeLength else { return }
        let e = smoothstep(0, 0.35, local) * smoothstep(0, 0.45, interludeLength - local)
        let u = local / interludeLength
        switch cycle % 4 {
        case 0:
            beatMotion(.checkIn, t: local, u: u, side: side, &o, &add, e)
        case 1:
            beatMotion(.scan, t: local, u: u, side: side, &o, &add, e)
        case 2:
            beatMotion(.lookUp, t: local, u: u, side: -side, &o, &add, e)
        default:
            beatMotion(.ponder, t: local, u: u, side: side, &o, &add, e)
        }
        o.ease(.focus, 0, e)
        o.ease(.lean, 0, e)
    }

    /// A moment's motion: `t` seconds in, `u` through its duration, `e` its envelope.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func motion(_ moment: AgentOrbMoment, t: Double, u: Double, side: Double = 1, _ o: inout Targets,
                       _ add: inout (yaw: Double, pitch: Double, roll: Double), _ e: Double) {
        switch moment {
        case .heard:
            o.ease(.yaw, 0, e); o.ease(.pitch, 0, e)
            add.pitch += 0.17 * sin(u * 4 * .pi) * e
            o.ease(.glow, 1.35, e)
        case .nod:
            add.pitch += sin(t * 15) * 0.32 * e
        case .shake:
            add.yaw += sin(t * 13) * 0.42 * e
        case .question:
            o.ease(.yaw, 0.12, e); o.ease(.pitch, -0.06, e); o.ease(.roll, 0.28, e); o.ease(.scale, 1.05, e)
            o.ease(.glow, 1.15, e)
            add.pitch += 0.03 * sin(t * 3) * e
        case .permission:
            o.ease(.yaw, 0, e); o.ease(.pitch, -0.14, e); o.ease(.roll, -0.16, e); o.ease(.scale, 1.04, e)
            o.ease(.glow, 1 + 0.3 * (0.5 + 0.5 * sin(t * 4.5)), e)
        case .done:
            o.ease(.yaw, 0, e); o.ease(.pitch, 0, e); o.ease(.roll, 0, e)
            add.pitch += 0.22 * sin(min(1, u * 1.6) * .pi) * e
            o.ease(.glow, 1.15, e)
            o.ease(.scale, 1 + 0.04 * sin(u * .pi), e)
        case .command:
            // Turns to the terminal and focuses on it, ticking along while it runs.
            o.ease(.yaw, (0.9 + 0.1 * sin(t * 0.55)) * side, e); o.ease(.pitch, 0.12 + 0.06 * sin(t * 0.8), e)
            o.ease(.roll, -0.08 * side, e)
            o.ease(.focus, 0.6, e); o.ease(.lean, 0.6, e); o.stiffness = 1.6
            add.pitch += 0.035 * sin(t * 11) * e
            o.ease(.glow, 1.05, e)
        case .read:
            // Eyes down, sweeping line by line.
            let f = t.truncatingRemainder(dividingBy: 0.95) / 0.95
            let scan = f < 0.82 ? -0.4 + 0.8 * (f / 0.82) : 0.4 - 0.8 * ((f - 0.82) / 0.18)
            o.ease(.pitch, 0.36, e); o.ease(.yaw, scan * side, e); o.ease(.roll, 0.04 * side, e); o.stiffness = 1.4
        case .edit:
            // Head down over the keys, small quick taps.
            o.ease(.pitch, 0.42, e); o.ease(.yaw, 0.12 * side, e); o.ease(.focus, 0.25, e)
            add.pitch += 0.022 * sin(t * 23) * e
            add.roll += 0.03 * sin(t * 17) * e
            o.ease(.glow, 1.05, e)
        case .search:
            // Darting glances, hunting for something.
            let i = Int(floor(t / 0.36))
            o.ease(.yaw, (AgentOrbDither.hash(i, 1, 99) - 0.5) * 1.7 * side, e)
            o.ease(.pitch, (AgentOrbDither.hash(i, 2, 99) - 0.5) * 0.6 + 0.08, e)
            o.ease(.roll, (AgentOrbDither.hash(i, 3, 99) - 0.5) * 0.12, e)
            o.stiffness = 2.2
        case .web:
            // Looks up and out into the distance, sweeping across.
            o.ease(.pitch, -0.42, e); o.ease(.yaw, (-0.6 + 1.2 * u) * side, e); o.ease(.roll, 0.05 * side, e)
            o.ease(.scale, 0.97, e); o.ease(.glow, 0.92, e)
        case .fetch:
            o.ease(.pitch, -0.25, e); o.ease(.yaw, 0.55 * side, e); o.ease(.focus, 0.35, e); o.ease(.scale, 0.98, e)
            add.yaw += 0.05 * sin(t * 4) * e
        case .agent:
            // Turns to its colleague on the other side and talks it through.
            o.ease(.yaw, -1.0 * side, e); o.ease(.pitch, 0.05, e); o.ease(.roll, 0.12 * side, e)
            add.pitch += 0.08 * sin(t * 5.5) * e
            o.ease(.glow, 1.1, e)
        case .compact:
            // Squeezes in tight, bright, with a twist, then lets go.
            let s = sin(u * .pi)
            o.ease(.yaw, 0, e); o.ease(.pitch, 0, e)
            o[.spread] = 1 - 0.45 * s
            o[.scale] = 1 - 0.18 * s
            o[.glow] = 1 + 0.5 * s
            add.roll += 0.25 * sin(u * .pi * 2) * e
        case .ticket:
            // Looks down at the board and taps it: noted.
            o.ease(.pitch, 0.32, e); o.ease(.yaw, 0.1, e); o.ease(.focus, 0.45, e)
            add.pitch += 0.12 * sin(u * .pi * 2) * e
        case .dispatch:
            // Winds back, then throws it off to the side.
            if u < 0.35 {
                o.ease(.yaw, -0.55, e); o.ease(.lean, -0.5, e); o.ease(.scale, 0.94, e); o.ease(.pitch, -0.05, e)
            } else if u < 0.7 {
                o.ease(.yaw, 0.95, e); o.ease(.focus, 1, e); o.ease(.lean, 0.9, e)
                o.ease(.scale, 1.06, e); o.ease(.glow, 1.45, e); o.stiffness = 2.6
            } else {
                o.ease(.yaw, 0.6, e); o.ease(.focus, 0.5, e); o.ease(.lean, 0.4, e)
            }
        case .failed:
            // A short wince: shakes it off, dims, droops.
            add.yaw += 0.28 * sin(t * 17) * e
            o.ease(.glow, 0.65, e); o.ease(.scale, 0.95, e); o.ease(.pitch, 0.12, e)
        }
    }
}

@inline(__always)
func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

/// A small seeded generator, so an orb's glances repeat for the same seed.
struct SplitMix: Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    /// 0..<1.
    mutating func next() -> Double {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }

    mutating func range(_ low: Double, _ high: Double) -> Double { low + next() * (high - low) }
}
