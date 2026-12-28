import AppKit
import CoreImage
import QuartzCore
import RelayAgentOrb

/// Renders an animated halftone dot particle field.
/// Dots are arranged in a grid with size varying across the presentation area.
/// Screen fields use diagonal waves; the agent card uses a deforming liquid volume.
final class ParticleFieldRenderer {

    enum Theme: Hashable {
        case idle   // white orb
        case stt    // yellow/amber
        case tts    // blue/purple

        var baseHue: CGFloat {
            switch self {
            case .stt: return 0.04    // deeper blood orange
            case .tts: return 0.68    // blue-purple
            case .idle: return 0
            }
        }

        var baseSaturation: CGFloat {
            switch self {
            case .stt: return 0.95
            case .tts: return 0.80
            case .idle: return 0
            }
        }

        /// Fraction of screen height the field covers.
        var fieldFraction: CGFloat {
            switch self {
            case .stt: return 0.32
            case .tts: return 0.44
            case .idle: return 1
            }
        }

        /// RGB tint blended into dots at the base of the field. Sampled from
        /// the Figma mocks — STT base dots are nearly white (faintest warm
        /// tint), TTS base dots are #FDEADB cream.
        var baseHighlight: (r: CGFloat, g: CGFloat, b: CGFloat) {
            switch self {
            case .idle: return (1, 1, 1)
            case .stt: return (1.000, 0.965, 0.900)
            case .tts: return (0.992, 0.918, 0.859)
            }
        }
    }

    enum Coverage {
        case lowerScreen
        case agentOrb

        var boundsFraction: CGFloat {
            switch self {
            case .lowerScreen: return 0.44
            case .agentOrb: return 1
            }
        }
    }

    /// How the card orb moves for what its agent is doing. It is one liquid
    /// volume throughout: a little quicker and looser the more the agent does.
    /// RR-648: the motion per state lives with the 3D orb (`AgentOrbState.motion`).
    enum OrbActivity: Hashable {
        case stopped, starting, standingBy, listening, thinking, responding

        var motion: AgentOrbMotion { orbState.motion }

        /// Only a listening or speaking agent is in colour; every other orb is greyscale.
        var palette: DotMatrixStyle.Palette { DotMatrixStyle.Palette(motion.palette) }

        /// The brightest level the orb's core reaches.
        var brightness: Double { motion.cap }
    }

    private let gradientLayer = CAGradientLayer()
    private let particleLayer = CALayer()

    private var currentTheme: Theme?
    private var intensityMultiplier: Double = 0.6
    private var reduceMotion = false
    private var departure: CGFloat = 0

    private var animationTimer: Timer?
    /// The screen field steps on its display's refresh, not a timer: a 30 Hz
    /// timer on a 120 Hz screen landed frames 3 to 5 refreshes apart, and
    /// the rise from the bottom edge stuttered (user, 2026-12-15).
    private var displayLink: CADisplayLink?
    private let frameTarget = FrameTarget()
    static let screenFrameRate = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    /// The overlay's travel, read at each frame's own time, so the rise moves
    /// on every frame instead of with the overlay's 30 Hz tick.
    var departureClock: ((CFTimeInterval) -> CGFloat)?

    private final class FrameTarget: NSObject {
        weak var renderer: ParticleFieldRenderer?
        @objc func step(_ link: CADisplayLink) {
            renderer?.renderFrame(at: link.targetTimestamp)
        }
    }
    private var startTime: CFTimeInterval = 0

    /// Two bitmaps drawn in turn. The layer holds the image of the last
    /// frame; drawing into that same bitmap again made Core Graphics copy all
    /// of it first, every frame (user, 2026-12-15: the beam lagged).
    private var bitmapContexts: [CGContext] = []
    private var frameIndex = 0
    private var bitmapContext: CGContext? {
        if bitmapContexts.isEmpty { buildBitmapContexts() }
        return bitmapContexts.isEmpty ? nil : bitmapContexts[frameIndex % bitmapContexts.count]
    }
    private var bitmapColorSpace = CGColorSpaceCreateDeviceRGB()
    private weak var hostView: NSView?
    private var latestParticleImage: CGImage?
    private var fieldSize: CGSize = .zero
    private var screenSize: CGSize = .zero
    private var screenScale: CGFloat = 2.0

    /// Inputs of the last applied layer presentation.
    private struct PresentationInputs: Equatable {
        let fieldSize: CGSize
        let departure: CGFloat
        let intensity: Double
        let visible: Bool
        let reduceMotion: Bool
    }
    private var appliedPresentation: PresentationInputs?

    /// The screen field draws one pixel per dot cell, and Core Animation
    /// scales the cells up behind a fixed mask of round dots. Drawing every
    /// dot into a full-width bitmap sent about 300 MB a second to the window
    /// server, and the beam stuttered beside the Agents browser (user,
    /// 2026-12-15).
    private let cellLayer = CALayer()
    private let dotMaskLayer = CALayer()
    private var cellContexts: [CGContext] = []
    private var cellGrid: VoiceBeamField.Grid?
    /// The mask's dot coverage, one byte per device pixel, top row first.
    private var maskCoverage: (width: Int, height: Int, bytes: [UInt8])?
    private var latestCellImage: CGImage?
    /// Tests render the CoreGraphics reference the cells must match.
    var drawsDotsWithCoreGraphics = false

    // Pre-computed dot grid (position + base radius + color components)
    private struct Dot {
        let x: CGFloat, y: CGFloat
        let baseRadius: CGFloat
        let baseAlpha: CGFloat
        let r: CGFloat, g: CGFloat, b: CGFloat
    }
    /// The screen field: the voice beam, warm while listening, blue while speaking.
    let beam = VoiceBeamField()
    /// How much of the theme's field height the beam may rise into.
    static let beamRiseShare: CGFloat = 0.54
    /// A palette change crossfades the orb's colours from what it showed.
    static let orbPaletteCrossfadeDuration: TimeInterval = 0.3
    /// Palette steps converted once from sRGB into the bitmap's colour space.
    private var paletteColors: [DotMatrixStyle.Palette: [SIMD3<Double>]] = [:]
    /// RR-648: the 3D orb's behaviour and what drives it.
    private var orbActivity: OrbActivity = .standingBy
    private var orbState: AgentOrbState = .idle
    private var orbBehaviour = AgentOrbBehaviour()
    /// Where the orb starts in its cycle; Reduce Motion holds it there.
    private var orbRestPhase: Double = 0
    /// The colours shown when the palette last changed, while it crossfades.
    private var orbColorsFrom: [SIMD3<Double>]?
    private var orbPaletteChangedAt: CFTimeInterval = 0
    /// RR-648: the agent's cue, read every frame; nil for an orb nothing drives.
    var orbCueSource: (() -> AgentOrbCue)?
    /// RR-648: the voice the orb follows while listening or responding:
    /// the Mac's microphone and the reply playing here, as the notch reads them.
    var orbLevelSource: (AgentOrbState) -> Double = { state in
        switch state {
        case .listening: return InputLevelMeter.voice.level()
        case .responding: return SpeechOutputLevel.shared.level() ?? 0
        default: return 0
        }
    }
    /// RR-665: lip calibration's person, drawn instead of the orb; read every
    /// frame. It minds Reduce Motion itself, because it still follows the user.
    var personSource: ((CFTimeInterval) -> AgentPersonPose)?
    /// A frame is being drawn off the main thread; the next tick waits for it.
    private var orbFrameInFlight = false
    /// Bumped whenever the bitmaps are rebuilt, so a late frame is dropped.
    private var orbGeneration = 0
    /// RR-648: the march and drawing run here, never on the main thread.
    private static let orbQueue = DispatchQueue(label: "com.relayrunner.agent-orb", qos: .userInitiated)
    /// Card height the orb leaves free, half above it for the name and picker.
    static let orbVerticalReserve: CGFloat = 150
    /// The card orb's frame rate.
    static let orbFrameRate: Double = 30
    /// Screen fields crossfade from the theme they were showing.
    private var previousTheme: Theme?
    private var themeChangedAt: CFTimeInterval = 0
    static let themeCrossfadeDuration: TimeInterval = 0.45 * RelayMotion.durationScale

    private let coverage: Coverage
    private let orbFit: OrbFit

    /// How an agent orb sits in its view: its dots against the shared grid,
    /// and the room it leaves free across and down.
    struct OrbFit: Equatable {
        var dotScale: CGFloat
        var horizontalReserve: CGFloat
        var verticalReserve: CGFloat

        /// An agent's card: full-size dots, clear of the name and picker.
        static let card = OrbFit(dotScale: 1, horizontalReserve: 28,
                                 verticalReserve: ParticleFieldRenderer.orbVerticalReserve)
        /// The chat's working row: the same orb, its dots full size, filling
        /// its small frame, so it shows fewer of them (user, 2026-12-15).
        static let preview = OrbFit(dotScale: 1, horizontalReserve: 0, verticalReserve: 0)
        /// RR-651: the Agents browser with no page: the draft's large orb,
        /// 0.62 of the pane's shorter side, turning to the cursor as there.
        /// The march costs as the orb's area, so its side stops at 440 points:
        /// about 6 ms of CPU a frame with -O, against 14 ms at 620 (2026-12-19).
        static let pane = OrbFit(dotScale: 1, horizontalReserve: 0, verticalReserve: 0, share: 0.62,
                                 maxSide: 440, cursorGain: 1 / 2.2)

        /// RR-651: the share of the free square the orb is fitted into.
        var share: CGFloat = 1
        /// RR-651: the largest square the orb is fitted into.
        var maxSide: CGFloat = .infinity
        /// RR-651: how far the cursor turns the orb, per orb half-width it
        /// lies from the centre (×1.3 on a card, as the draft's tiles).
        var cursorGain: Double = 1.3

        var pitch: CGFloat { DotMatrixStyle.pitch * dotScale }
        var dotRadius: CGFloat { DotMatrixStyle.dotRadius * dotScale }

        /// The side of the square the orb is fitted into in a view this size.
        func side(in size: CGSize) -> CGFloat {
            min(min(max(1, size.width - horizontalReserve), max(1, size.height - verticalReserve)) * share, maxSide)
        }
    }

    init(coverage: Coverage = .lowerScreen, orbFit: OrbFit = .card) {
        self.coverage = coverage
        self.orbFit = orbFit
        // Dark gradient behind particles: transparent at top, dark at bottom
        gradientLayer.colors = [
            NSColor(white: 0, alpha: 0).cgColor,
            NSColor(white: 0, alpha: 0.75).cgColor,
        ]
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 1)  // top in AppKit coords
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 0)    // bottom
        gradientLayer.opacity = 0
        gradientLayer.isHidden = coverage == .agentOrb
        gradientLayer.actions = ["opacity": NSNull()]

        particleLayer.opacity = 0
        particleLayer.actions = ["opacity": NSNull()]
        // RR-648: the card orb draws cells too: one pixel per dot, which
        // Core Animation scales up behind the round dot mask.
        cellLayer.magnificationFilter = .nearest
        cellLayer.minificationFilter = .nearest
        cellLayer.mask = dotMaskLayer
        particleLayer.addSublayer(cellLayer)
    }

    deinit {
        animationTimer?.invalidate()
        displayLink?.invalidate()
    }

    /// One orb frame to draw on any thread, into cells of its own.
    private struct OrbDraw {
        enum Body {
            case orb(AgentOrbFrame)
            case person(AgentPersonPose)
        }
        let body: Body
        let colors: [SIMD3<Double>]
        let grid: AgentOrbGrid
    }

    // MARK: - Public

    func attach(to hostView: NSView) {
        self.hostView = hostView
        if let layer = hostView.layer {
            layer.addSublayer(gradientLayer)
            layer.addSublayer(particleLayer)
        }
        layoutInBounds(hostView.bounds)
    }

    func layoutInBounds(_ bounds: CGRect, backingScale: CGFloat? = nil) {
        let fieldH = bounds.height * coverage.boundsFraction
        gradientLayer.frame = bounds

        let resolvedScale = backingScale ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let resolvedColorSpace = displayColorSpace()
        if bounds.size != screenSize || resolvedScale != screenScale
            || resolvedColorSpace != bitmapColorSpace {
            screenSize = bounds.size
            fieldSize = CGSize(width: bounds.width, height: fieldH)
            screenScale = resolvedScale
            bitmapColorSpace = resolvedColorSpace
            rebuildContext()
            paletteColors.removeAll()
            if currentTheme != nil, reduceMotion {
                renderFrame()
            }
        }
        applyPresentation()
    }

    func setIntensity(_ value: Double) {
        intensityMultiplier = max(0, min(1, value))
        applyPresentation()
    }

    /// How far the field has left: 0 shown, 1 gone. The dots sink into the
    /// bottom edge as they fade and rise out of it as they return.
    func setDeparture(_ value: CGFloat) {
        // While frames run on the clock, each frame sets its own.
        if departureClock != nil, displayLink != nil { return }
        applyDeparture(value)
    }

    private func applyDeparture(_ value: CGFloat) {
        departure = max(0, min(1, value))
        applyPresentation()
    }

    private func applyPresentation() {
        // The overlay re-applies its presentation on every 30 Hz display tick.
        // Unchanged inputs must not dirty the layer tree each tick (RR-440).
        let inputs = PresentationInputs(
            fieldSize: fieldSize,
            departure: departure,
            intensity: intensityMultiplier,
            visible: currentTheme != nil,
            reduceMotion: reduceMotion
        )
        guard inputs != appliedPresentation else { return }
        appliedPresentation = inputs
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        particleLayer.frame = CGRect(origin: .zero, size: fieldSize)
        particleLayer.opacity = currentTheme == nil ? 0 : Float(intensityMultiplier * (1 - departure))
        gradientLayer.opacity = currentTheme == nil ? 0 : Float(intensityMultiplier * (1 - departure))
        CATransaction.commit()
    }

    func transition(to theme: Theme?, reduceMotion: Bool = false,
                    now: CFTimeInterval = CACurrentMediaTime()) {
        guard theme != currentTheme || reduceMotion != self.reduceMotion else { return }
        if coverage != .agentOrb, let currentTheme, let theme, currentTheme != theme,
           !reduceMotion {
            previousTheme = currentTheme
            themeChangedAt = now
        } else if theme != currentTheme {
            previousTheme = nil
        }
        currentTheme = theme
        self.reduceMotion = reduceMotion
        if theme == .tts { beam.setMode(.speaking) } else if theme == .stt { beam.setMode(.listening) }
        applyPresentation()

        guard theme != nil else {
            orbColorsFrom = nil
            stopAnimation()
            return
        }

        if reduceMotion {
            stopAnimation()
            renderFrame(at: now)
        } else {
            startAnimation(now: now)
        }
    }

    /// Where in its cycle the orb starts, so neighbouring orbs do not move in
    /// step; it also seeds the orb's glances, so each agent looks its own way.
    func setOrbPhase(_ phase: Double) {
        orbRestPhase = phase
        orbBehaviour = AgentOrbBehaviour(state: orbState, phase: phase,
                                         seed: UInt64(bitPattern: Int64((phase * 1000).rounded())))
    }

    /// What the agent's card shows it doing. With a cue, the chat's view of
    /// its turn refines it (`AgentOrbEvents.cardState`).
    func setOrbActivity(_ activity: OrbActivity, now: CFTimeInterval = CACurrentMediaTime()) {
        orbActivity = activity
        let cued = orbCueSource.map { AgentOrbEvents.cardState(activity: activity, cue: $0().state) }
        setOrbState(cued ?? activity.orbState, now: now)
    }

    /// RR-648: the state the orb holds. Its motion eases in and its colours
    /// crossfade from what it showed; the shape never restarts.
    func setOrbState(_ state: AgentOrbState, now: CFTimeInterval = CACurrentMediaTime()) {
        guard state != orbState else { return }
        if state.motion.palette != orbState.motion.palette, isAnimationRunning, !reduceMotion {
            orbColorsFrom = orbColors(at: now)
            orbPaletteChangedAt = now
        } else if state.motion.palette != orbState.motion.palette {
            orbColorsFrom = nil
        }
        orbState = state
        orbBehaviour.setState(state, now: now)
        if currentTheme != nil, reduceMotion { renderFrame(at: now) }
    }

    /// RR-648: the cursor over the orb's card, in orb half-widths with y
    /// down; nil when it leaves. The orb turns to it, leans in and brightens.
    func setOrbCursor(dx: Double, dy: Double) {
        orbBehaviour.cursor = (dx, dy)
        orbBehaviour.hover = true
    }

    func clearOrbCursor() {
        orbBehaviour.cursor = nil
        orbBehaviour.hover = false
    }

    var orbCurrentState: AgentOrbState { orbState }
    var orbActiveMoment: AgentOrbMoment? { orbBehaviour.activeMoment }
    var orbPose: AgentOrbPose { orbBehaviour.pose }

    /// The colours the orb shows at `now`, mid-crossfade or settled.
    private func orbColors(at now: CFTimeInterval) -> [SIMD3<Double>] {
        let target = paletteColors(DotMatrixStyle.Palette(orbState.motion.palette))
        guard let from = orbColorsFrom else { return target }
        let progress = Double(RelayMotion.changeCurve.progress(
            CGFloat((now - orbPaletteChangedAt) / Self.orbPaletteCrossfadeDuration)))
        if progress >= 1 {
            orbColorsFrom = nil
            return target
        }
        return zip(from, target).map { $0 + ($1 - $0) * progress }
    }

    /// Steps the behaviour to `now` on the main thread and takes the frame to draw.
    private func orbFrame(at now: CFTimeInterval) -> AgentOrbFrame {
        if let orbCueSource {
            var cue = orbCueSource()
            setOrbState(AgentOrbEvents.cardState(activity: orbActivity, cue: cue.state), now: now)
            cue.state = nil
            if !reduceMotion { orbBehaviour.apply(cue, now: now) }
        }
        guard !reduceMotion else {
            // A still, front-facing orb: no glances, no gestures.
            return AgentOrbFrame(pose: .rest, motion: orbState.motion, phase: orbRestPhase)
        }
        orbBehaviour.level = orbState.followsVoice ? orbLevelSource(orbState) : 0
        orbBehaviour.advance(to: now)
        return orbBehaviour.frame
    }

    // MARK: - Animation loop

    private func startAnimation(now: CFTimeInterval) {
        guard animationTimer == nil, displayLink == nil else { return }
        startTime = now
        renderFrame(at: now)
        if coverage != .agentOrb, let hostView, hostView.window != nil {
            frameTarget.renderer = self
            let link = hostView.displayLink(target: frameTarget, selector: #selector(FrameTarget.step(_:)))
            link.preferredFrameRateRange = Self.screenFrameRate
            link.add(to: .main, forMode: .common)
            displayLink = link
            return
        }
        let timer = Timer(timeInterval: 1.0 / Self.orbFrameRate, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.coverage == .agentOrb { self.renderOrbOffMain(at: CACurrentMediaTime()) } else { self.renderFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stopAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    func renderFrame(at time: CFTimeInterval = CACurrentMediaTime()) {
        guard let theme = currentTheme else { return }
        let size = fieldSize
        guard size.width > 0, size.height > 0 else { return }

        let elapsed = reduceMotion ? 0 : time - startTime
        let scale = screenScale

        if coverage == .agentOrb {
            guard let draw = orbDraw(at: time) else { return }
            showOrbCells(Self.drawOrb(draw, in: cellContexts[frameIndex % cellContexts.count]))
            frameIndex &+= 1
            return
        }
        if let departureClock, displayLink != nil { applyDeparture(departureClock(time)) }
        beam.advance(to: time, reduceMotion: reduceMotion)

        var passes: [(theme: Theme, alpha: CGFloat)] = []
        var arrival: CGFloat = 1
        if let previousTheme {
            arrival = RelayMotion.changeCurve.progress(
                CGFloat((time - themeChangedAt) / Self.themeCrossfadeDuration)
            )
            if arrival < 1 {
                passes.append((previousTheme, 1 - arrival))
            } else {
                self.previousTheme = nil
                arrival = 1
            }
        }
        passes.append((theme, arrival))

        if !drawsDotsWithCoreGraphics, let grid = cellGrid, !cellContexts.isEmpty {
            drawCells(passes.map { (beamDots(theme: $0.theme, size: size, time: time), $0.alpha) }, grid: grid)
            return
        }
        guard let ctx = bitmapContext else { return }
        ctx.clear(CGRect(x: 0, y: 0, width: Int(size.width * scale), height: Int(size.height * scale)))
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        for pass in passes {
            drawDots(beamDots(theme: pass.theme, size: size, time: time),
                     theme: pass.theme, elapsed: elapsed, alphaScale: pass.alpha, in: ctx)
        }
        ctx.restoreGState()
        let image = ctx.makeImage()
        latestParticleImage = image
        latestCellImage = nil
        particleLayer.contents = image
        cellLayer.contents = nil
        frameIndex &+= 1
    }

    /// Source-over composites each dot's colour into its cell, one pixel per
    /// dot, and shows the cells behind the dot mask.
    private func drawCells(_ passes: [(dots: [Dot], alpha: CGFloat)], grid: VoiceBeamField.Grid) {
        let ctx = cellContexts[frameIndex % cellContexts.count]
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let bytesPerRow = ctx.bytesPerRow
        pixels.update(repeating: 0, count: bytesPerRow * ctx.height)
        let pitch = Double(DotMatrixStyle.pitch)
        for pass in passes where pass.alpha > 0.001 {
            for dot in pass.dots {
                let opacity = Float(max(0, min(1, dot.baseAlpha * pass.alpha)))
                guard opacity > 0.002 else { continue }
                let column = Int(((Double(dot.x) - grid.originX) / pitch).rounded())
                let row = Int(((Double(dot.y) - grid.originY) / pitch).rounded())
                guard column >= 0, column < grid.cols, row >= 0, row < grid.rows else { continue }
                // Bitmap memory runs top-down; rows count up from the bottom.
                let pixel = pixels + (grid.rows - 1 - row) * bytesPerRow + column * 4
                let keep = 1 - opacity
                pixel[0] = UInt8(min(255, (Float(max(0, min(1, dot.r))) * opacity * 255 + Float(pixel[0]) * keep).rounded()))
                pixel[1] = UInt8(min(255, (Float(max(0, min(1, dot.g))) * opacity * 255 + Float(pixel[1]) * keep).rounded()))
                pixel[2] = UInt8(min(255, (Float(max(0, min(1, dot.b))) * opacity * 255 + Float(pixel[2]) * keep).rounded()))
                pixel[3] = UInt8(min(255, (opacity * 255 + Float(pixel[3]) * keep).rounded()))
            }
        }
        let image = ctx.makeImage()
        latestCellImage = image
        latestParticleImage = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cellLayer.contents = image
        particleLayer.contents = nil
        CATransaction.commit()
        frameIndex &+= 1
    }

    private func paletteColors(_ palette: DotMatrixStyle.Palette) -> [SIMD3<Double>] {
        if let known = paletteColors[palette] { return known }
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let converted = palette.steps.map { step -> SIMD3<Double> in
            let components = CGColor(colorSpace: sRGB, components: [step.x, step.y, step.z, 1])?
                .converted(to: bitmapColorSpace, intent: .defaultIntent, options: nil)?
                .components
            guard let components, components.count >= 3 else { return step }
            return SIMD3(Double(components[0]), Double(components[1]), Double(components[2]))
        }
        paletteColors[palette] = converted
        return converted
    }

    /// The beam's dots this frame in the theme's palette.
    private func beamDots(theme: Theme, size: CGSize, time: CFTimeInterval) -> [Dot] {
        let palette: DotMatrixStyle.Palette = theme == .stt ? .warm : theme == .tts ? .blue : .grey
        let colors = paletteColors(palette)
        let maxRise = Double(min(size.height, screenSize.height * theme.fieldFraction * Self.beamRiseShare))
        let rise = reduceMotion ? 1 : Double(1 - departure)
        var result: [Dot] = []
        beam.forEachDot(size: size, maxRise: maxRise, rise: rise, now: time, reduceMotion: reduceMotion) { x, y, step in
            let rgb = colors[step]
            result.append(Dot(x: x, y: y, baseRadius: DotMatrixStyle.dotRadius, baseAlpha: 1,
                              r: rgb.x, g: rgb.y, b: rgb.z))
        }
        return result
    }

    private func drawDots(
        _ grid: [Dot],
        theme: Theme,
        elapsed: Double,
        alphaScale: CGFloat,
        in ctx: CGContext
    ) {
        guard alphaScale > 0.001 else { return }
        for dot in grid {
            // Dot centres and sizes stay fixed so the grid stays crisp.
            let radius = dot.baseRadius
            let alpha = dot.baseAlpha * alphaScale
            guard alpha > 0.002 else { continue }
            ctx.setFillColor(red: dot.r, green: dot.g, blue: dot.b, alpha: alpha)
            ctx.fillEllipse(in: CGRect(
                x: dot.x - radius, y: dot.y - radius,
                width: radius * 2, height: radius * 2))
        }
    }

    // MARK: - Dot grid generation

    /// RR-648: one frame of the 3D orb on a timer tick. The behaviour steps
    /// here; the march and the drawing run on `orbQueue`, and the cells are
    /// shown back on the main thread. A tick while a frame is still being
    /// drawn is skipped rather than queued.
    private func renderOrbOffMain(at time: CFTimeInterval) {
        guard currentTheme != nil, !orbFrameInFlight, let draw = orbDraw(at: time) else { return }
        let ctx = cellContexts[frameIndex % cellContexts.count]
        frameIndex &+= 1
        orbFrameInFlight = true
        let generation = orbGeneration
        Self.orbQueue.async { [weak self] in
            let image = Self.drawOrb(draw, in: ctx)
            DispatchQueue.main.async {
                guard let self else { return }
                self.orbFrameInFlight = false
                guard generation == self.orbGeneration, self.currentTheme != nil else { return }
                self.showOrbCells(image)
            }
        }
    }

    /// The frame to draw at `time` on the orb's cells; nil before they exist.
    private func orbDraw(at time: CFTimeInterval) -> OrbDraw? {
        guard let cells = cellGrid, !cellContexts.isEmpty, fieldSize.width > 0, fieldSize.height > 0 else { return nil }
        if let personSource {
            let grid = AgentPersonBody.grid(columns: cells.cols, rows: cells.rows, pitch: Double(DotMatrixStyle.pitch),
                                            originX: cells.originX, originY: cells.originY)
            return OrbDraw(body: .person(personSource(time)), colors: paletteColors(.grey), grid: grid)
        }
        let side = orbFit.side(in: fieldSize)
        let grid = AgentOrbGrid(columns: cells.cols, rows: cells.rows, pitch: Double(DotMatrixStyle.pitch),
                                originX: cells.originX, originY: cells.originY,
                                centreX: Double(fieldSize.width) / 2, centreY: Double(fieldSize.height) / 2,
                                scale: Double(side) / AgentOrbBody.fitSpan)
        return OrbDraw(body: .orb(orbFrame(at: time)), colors: orbColors(at: time), grid: grid)
    }

    private func showOrbCells(_ image: CGImage?) {
        latestCellImage = image
        latestParticleImage = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cellLayer.contents = image
        CATransaction.commit()
    }

    /// The orb's cells for a frame: the body marched on the dot grid, one
    /// opaque pixel per lit dot in its step's colour. Safe on any thread
    /// with a context of its own.
    private static func drawOrb(_ draw: OrbDraw, in ctx: CGContext) -> CGImage? {
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let bytesPerRow = ctx.bytesPerRow
        pixels.update(repeating: 0, count: bytesPerRow * ctx.height)
        var dots: [AgentOrbDot] = []
        dots.reserveCapacity(draw.grid.columns * draw.grid.rows / 2)
        switch draw.body {
        case .orb(let frame): AgentOrbBody.render(frame, grid: draw.grid, into: &dots)
        case .person(let pose): AgentPersonBody.render(pose, grid: draw.grid, into: &dots)
        }
        let colors = draw.colors.map { rgb in
            (UInt8((max(0, min(1, rgb.x)) * 255).rounded()), UInt8((max(0, min(1, rgb.y)) * 255).rounded()),
             UInt8((max(0, min(1, rgb.z)) * 255).rounded()))
        }
        for dot in dots where dot.step < colors.count {
            guard dot.column < ctx.width, dot.row < ctx.height else { continue }
            // Bitmap memory runs top-down; rows count up from the bottom.
            let pixel = pixels + (ctx.height - 1 - dot.row) * bytesPerRow + dot.column * 4
            let rgb = colors[dot.step]
            pixel[0] = rgb.0
            pixel[1] = rgb.1
            pixel[2] = rgb.2
            pixel[3] = 255
        }
        return ctx.makeImage()
    }

    /// The orb's dot grid: whole cells across the view, centred, each dot
    /// on a whole point so it lands on device pixels.
    static func orbCellGrid(size: CGSize) -> VoiceBeamField.Grid {
        let pitch = Double(DotMatrixStyle.pitch)
        let cols = max(0, Int(Double(size.width) / pitch))
        let rows = max(0, Int(Double(size.height) / pitch))
        return VoiceBeamField.Grid(
            cols: cols, rows: rows,
            originX: ((Double(size.width) - Double(max(cols, 1) - 1) * pitch) / 2).rounded(),
            originY: ((Double(size.height) - Double(max(rows, 1) - 1) * pitch) / 2).rounded()
        )
    }

    // MARK: - Context management

    private func rebuildContext() {
        orbGeneration &+= 1
        latestParticleImage = nil
        latestCellImage = nil
        bitmapContexts = []
        rebuildCells()
    }

    /// The full-size bitmaps: the card orb's frames, and the screen field's
    /// CoreGraphics reference. Made when first needed.
    private func buildBitmapContexts() {
        let w = Int(fieldSize.width * screenScale)
        let h = Int(fieldSize.height * screenScale)
        guard w > 0, h > 0 else {
            bitmapContexts = []
            return
        }
        bitmapContexts = (0..<2).compactMap { _ in
            CGContext(
                data: nil, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: bitmapColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        if bitmapContexts.count < 2 { bitmapContexts = [] }
        if bitmapContexts.isEmpty, bitmapColorSpace != CGColorSpaceCreateDeviceRGB() {
            bitmapColorSpace = CGColorSpaceCreateDeviceRGB()
            buildBitmapContexts()
        }
    }

    /// The screen field's cells, one pixel per dot, and the dot mask over
    /// them, drawn once per size: each dot sits inside its own cell.
    private func rebuildCells() {
        cellContexts = []
        cellGrid = nil
        maskCoverage = nil
        let grid = coverage == .agentOrb ? Self.orbCellGrid(size: fieldSize) : VoiceBeamField.grid(size: fieldSize)
        guard grid.cols > 0, grid.rows > 0 else { return }
        let pitch = DotMatrixStyle.pitch
        let radius = DotMatrixStyle.dotRadius
        // Cells start on a whole point, so they land on device pixels.
        let inset = (pitch / 2).rounded(.down)
        let maskWidth = Int((CGFloat(grid.cols) * pitch * screenScale).rounded())
        let maskHeight = Int((CGFloat(grid.rows) * pitch * screenScale).rounded())
        guard maskWidth > 0, maskHeight > 0 else { return }
        var bytes = [UInt8](repeating: 0, count: maskWidth * maskHeight)
        bytes.withUnsafeMutableBytes { buffer in
            guard let mask = CGContext(
                data: buffer.baseAddress, width: maskWidth, height: maskHeight,
                bitsPerComponent: 8, bytesPerRow: maskWidth,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            mask.scaleBy(x: screenScale, y: screenScale)
            mask.setFillColor(gray: 1, alpha: 1)
            for column in 0..<grid.cols {
                for row in 0..<grid.rows {
                    let x = inset + CGFloat(column) * pitch
                    let y = inset + CGFloat(row) * pitch
                    mask.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                }
            }
        }
        // Core Animation masks by alpha: white, premultiplied by coverage.
        var rgba = [UInt8](repeating: 0, count: bytes.count * 4)
        for index in bytes.indices where bytes[index] > 0 {
            let value = bytes[index]
            rgba[index * 4] = value
            rgba[index * 4 + 1] = value
            rgba[index * 4 + 2] = value
            rgba[index * 4 + 3] = value
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let maskImage = CGImage(
                width: maskWidth, height: maskHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: maskWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return }

        func cells(_ space: CGColorSpace) -> [CGContext] {
            (0..<2).compactMap { _ in
                CGContext(data: nil, width: grid.cols, height: grid.rows, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            }
        }
        var made = cells(bitmapColorSpace)
        if made.count < 2, bitmapColorSpace != CGColorSpaceCreateDeviceRGB() {
            bitmapColorSpace = CGColorSpaceCreateDeviceRGB()
            made = cells(bitmapColorSpace)
        }
        guard made.count == 2 else { return }
        cellContexts = made
        cellGrid = grid
        maskCoverage = (maskWidth, maskHeight, bytes)

        let frame = CGRect(x: CGFloat(grid.originX) - inset, y: CGFloat(grid.originY) - inset,
                           width: CGFloat(grid.cols) * pitch, height: CGFloat(grid.rows) * pitch)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cellLayer.frame = frame
        cellLayer.contents = nil
        cellLayer.contentsScale = 1
        dotMaskLayer.frame = CGRect(origin: .zero, size: frame.size)
        dotMaskLayer.contentsScale = screenScale
        dotMaskLayer.contents = maskImage
        CATransaction.commit()
    }

    /// Screen fields render in their window's colour space. A device-RGB
    /// bitmap made Core Animation colour-convert every frame on the main
    /// thread (RR-440). The card orb rebuilds its colours every frame, and a
    /// view outside a window keeps device RGB.
    private func displayColorSpace() -> CGColorSpace {
        let deviceRGB = CGColorSpaceCreateDeviceRGB()
        guard coverage != .agentOrb, let window = hostView?.window else { return deviceRGB }
        let space = (window.colorSpace ?? window.screen?.colorSpace ?? NSScreen.main?.colorSpace)?
            .cgColorSpace
        guard let space, space.model == .rgb else { return deviceRGB }
        return space
    }

    var isAnimationRunning: Bool {
        animationTimer != nil || displayLink != nil
    }

    var isOnDisplayClock: Bool { displayLink != nil }
    var currentDeparture: CGFloat { departure }

    var renderedParticleFrame: CGRect {
        particleLayer.frame
    }

    var renderedGradientFrame: CGRect {
        gradientLayer.frame
    }

    /// The last frame as one image. For the cells, composited here the way
    /// Core Animation shows them; only tests read it.
    var renderedParticleImage: CGImage? {
        if let latestParticleImage { return latestParticleImage }
        guard let cells = latestCellImage, let grid = cellGrid, let mask = maskCoverage else { return nil }
        let width = Int(fieldSize.width * screenScale)
        let height = Int(fieldSize.height * screenScale)
        guard width > 0, height > 0, let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: bitmapColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let inset = (DotMatrixStyle.pitch / 2).rounded(.down)
        let left = Int(((CGFloat(grid.originX) - inset) * screenScale).rounded())
        let bottom = Int(((CGFloat(grid.originY) - inset) * screenScale).rounded())
        ctx.interpolationQuality = .none
        ctx.draw(cells, in: CGRect(x: left, y: bottom, width: mask.width, height: mask.height))
        let top = height - bottom - mask.height
        for maskRow in 0..<mask.height {
            let y = top + maskRow
            guard y >= 0, y < height else { continue }
            let line = pixels + y * ctx.bytesPerRow
            for maskColumn in 0..<mask.width {
                let x = left + maskColumn
                guard x >= 0, x < width else { continue }
                let cover = UInt16(mask.bytes[maskRow * mask.width + maskColumn])
                let pixel = line + x * 4
                for channel in 0..<4 {
                    pixel[channel] = UInt8((UInt16(pixel[channel]) * cover + 127) / 255)
                }
            }
        }
        return ctx.makeImage()
    }
}
