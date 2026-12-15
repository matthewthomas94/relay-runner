import AppKit
import CoreImage
import QuartzCore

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
    enum OrbActivity: Hashable {
        case stopped, standingBy, listening, thinking, responding

        var motion: OrbMotion {
            switch self {
            case .stopped: return OrbMotion(speed: 1.4, stretch: 0.9, wander: 0.9, spread: 0.85)
            case .standingBy: return OrbMotion(speed: 1.8, stretch: 1.2, wander: 1.2, spread: 1)
            case .listening: return OrbMotion(speed: 2.4, stretch: 1.6, wander: 1.1, spread: 0.95)
            case .thinking: return OrbMotion(speed: 3.2, stretch: 1.1, wander: 2, spread: 1.12)
            case .responding: return OrbMotion(speed: 2.8, stretch: 2, wander: 1.5, spread: 1.05)
            }
        }

        /// Only a listening or speaking agent is in colour; every other orb is greyscale.
        var palette: DotMatrixStyle.Palette {
            switch self {
            case .listening: return .warm
            case .responding: return .blue
            case .stopped, .standingBy, .thinking: return .grey
            }
        }

        /// The brightest level the orb's core reaches.
        var brightness: Double {
            switch self {
            case .stopped: return 0.74
            case .standingBy: return 0.86
            case .listening, .thinking: return 0.96
            case .responding: return 1.04
            }
        }
    }

    /// Multipliers on the orb's resting motion: how fast its lobes cycle, how
    /// far they stretch, how far their centres travel and how far apart they sit.
    struct OrbMotion: Equatable {
        var speed: Double
        var stretch: Double
        var wander: Double
        var spread: Double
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
    /// Each activity change crossfades the orb's colours and brightness from
    /// what it showed, oldest first; the last entry is the current activity.
    private var orbLayers: [(activity: OrbActivity, since: CFTimeInterval)] = []
    static let orbPaletteCrossfadeDuration: TimeInterval = 0.3
    /// Palette steps converted once from sRGB into the bitmap's colour space.
    private var paletteColors: [DotMatrixStyle.Palette: [SIMD3<Double>]] = [:]
    private var orbActivity: OrbActivity = .standingBy
    /// The motion and phase the orb had when its activity last changed.
    private var orbMotionFrom = OrbActivity.standingBy.motion
    private var orbMotionChangedAt: CFTimeInterval = 0
    private var orbPhaseAtChange: Double = 0
    static let orbMotionBlendDuration: TimeInterval = 0.8
    /// Card height the orb leaves free, half above it for the name and picker.
    static let orbVerticalReserve: CGFloat = 150
    /// The lobe density where the orb's body ends; sparks stay inside it.
    static let orbEdgeDensity: Double = 0.13
    /// The frayed outer edge: every dot above `solid` density is drawn, none
    /// below `gone`, and in between each survives on a fixed per-dot chance
    /// that falls toward the outside, so the edge breaks up like the inner
    /// rings instead of ending on a clean line.
    static let orbFray = (gone: 0.05, solid: 0.24)

    static func orbKeepsDot(density: Double, column: Int, row: Int) -> Bool {
        if density >= orbFray.solid { return true }
        if density <= orbFray.gone { return false }
        let t = (density - orbFray.gone) / (orbFray.solid - orbFray.gone)
        let chance = t * t * (3 - 2 * t)
        return DotMatrixStyle.hash(column, row, 7) < chance * chance
    }
    /// How far past each lobe's radius the orb is fitted, in lobe radii:
    /// just past where `orbEdgeDensity` ends it.
    static let orbReach: Double = 1.12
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

        var pitch: CGFloat { DotMatrixStyle.pitch * dotScale }
        var dotRadius: CGFloat { DotMatrixStyle.dotRadius * dotScale }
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
        if coverage != .agentOrb {
            cellLayer.magnificationFilter = .nearest
            cellLayer.minificationFilter = .nearest
            cellLayer.mask = dotMaskLayer
            particleLayer.addSublayer(cellLayer)
        }
    }

    deinit {
        animationTimer?.invalidate()
        displayLink?.invalidate()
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
            orbLayers = []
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

    /// Where in its cycle the orb starts, so neighbouring orbs do not move in step.
    func setOrbPhase(_ phase: Double) {
        orbPhaseAtChange = phase
    }

    /// The orb eases from the motion it is showing into the new activity's.
    func setOrbActivity(_ activity: OrbActivity, now: CFTimeInterval = CACurrentMediaTime()) {
        guard activity != orbActivity else { return }
        if animationTimer != nil {
            let shown = orbMotion(at: now)
            orbMotionFrom = shown.motion
            orbPhaseAtChange = shown.phase
            orbMotionChangedAt = now
        }
        if animationTimer != nil, !reduceMotion {
            if orbLayers.isEmpty { orbLayers = [(orbActivity, -.infinity)] }
            orbLayers.append((activity, now))
        } else {
            orbLayers = []
        }
        orbActivity = activity
        if currentTheme != nil, reduceMotion { renderFrame(at: now) }
    }

    /// The orb's motion and phase at `now`. Speed ramps linearly over the
    /// blend, so the phase it integrates to never jumps.
    private func orbMotion(at now: CFTimeInterval) -> (motion: OrbMotion, phase: Double) {
        let target = orbActivity.motion
        guard !reduceMotion else { return (target, orbPhaseAtChange) }
        let duration = Self.orbMotionBlendDuration
        let since = max(0, now - orbMotionChangedAt)
        let ramp = min(since, duration)
        let progress = ramp / duration
        let ease = progress * progress * (3 - 2 * progress)
        func mix(_ from: Double, _ to: Double, _ amount: Double) -> Double { from + (to - from) * amount }
        let phase = orbPhaseAtChange + orbMotionFrom.speed * ramp
            + (target.speed - orbMotionFrom.speed) * ramp * ramp / (2 * duration)
            + target.speed * (since - ramp)
        return (OrbMotion(
            speed: mix(orbMotionFrom.speed, target.speed, progress),
            stretch: mix(orbMotionFrom.stretch, target.stretch, ease),
            wander: mix(orbMotionFrom.wander, target.wander, ease),
            spread: mix(orbMotionFrom.spread, target.spread, ease)
        ), phase)
    }

    // MARK: - Animation loop

    private func startAnimation(now: CFTimeInterval) {
        guard animationTimer == nil, displayLink == nil else { return }
        startTime = now
        orbMotionFrom = orbActivity.motion
        orbMotionChangedAt = now
        renderFrame(at: now)
        if coverage != .agentOrb, let hostView, hostView.window != nil {
            frameTarget.renderer = self
            let link = hostView.displayLink(target: frameTarget, selector: #selector(FrameTarget.step(_:)))
            link.preferredFrameRateRange = Self.screenFrameRate
            link.add(to: .main, forMode: .common)
            displayLink = link
            return
        }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            self?.renderFrame()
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
            guard let ctx = bitmapContext else { return }
            ctx.clear(CGRect(x: 0, y: 0, width: Int(size.width * scale), height: Int(size.height * scale)))
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            if orbLayers.isEmpty || reduceMotion { orbLayers = [(orbActivity, -.infinity)] }
            var arrivals = orbLayers.map { layer -> CGFloat in
                layer.since == -.infinity ? 1 : RelayMotion.changeCurve.progress(
                    CGFloat((time - layer.since) / Self.orbPaletteCrossfadeDuration))
            }
            // Layers under one that has fully arrived are hidden: drop them.
            if let settled = arrivals.lastIndex(where: { $0 >= 1 }), settled > 0 {
                orbLayers.removeFirst(settled)
                arrivals.removeFirst(settled)
            }
            for (index, layer) in orbLayers.enumerated() {
                let covered = arrivals[(index + 1)...].reduce(CGFloat(1)) { $0 * (1 - $1) }
                drawDots(buildOrbGrid(activity: layer.activity, size: size, now: time), theme: theme,
                         elapsed: elapsed, alphaScale: arrivals[index] * covered, in: ctx)
            }
            ctx.restoreGState()
            let image = ctx.makeImage()
            latestParticleImage = image
            particleLayer.contents = image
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

    /// The orb in the dot-matrix rule: same-size dots on the 8 pt grid, its
    /// brightness stepping through the activity's palette, dithered so the
    /// hot core blends out through every step.
    private func buildOrbGrid(activity: OrbActivity, size: CGSize, now: CFTimeInterval) -> [Dot] {
        let colors = paletteColors(activity.palette)
        let cap = activity.brightness
        let sparks = activity == .thinking && !reduceMotion
        // Overlapping, deforming lobes form one continuous liquid volume.
        // Opposing stretches redistribute its shape without a breathing scale
        // animation or moving the grid itself. Reduced Motion freezes this field.
        // The agent's activity sets how fast and how far the lobes move.
        let (motion, phase) = orbMotion(at: now)
        let spread = motion.spread
        let stretch = sin(phase * 0.72) * 0.10 * motion.stretch
        let curl = sin(phase * 0.53) * 0.055 * motion.wander
        let lobes: [(x: Double, y: Double, rx: Double, ry: Double)] = [
            (-0.27 * spread + curl, -0.15 * spread + sin(phase * 0.61) * 0.055 * motion.wander,
             0.64 + stretch, 0.59 / (1 + stretch)),
            (0.26 * spread - curl, 0.28 * spread + sin(phase * 0.47) * 0.055 * motion.wander,
             0.54 - stretch * 0.4, 0.57 + sin(phase * 0.58) * 0.045 * motion.stretch),
            (0.20 * spread + sin(phase * 0.43) * 0.065 * motion.wander, -0.26 * spread - curl * 0.5,
             0.50 + sin(phase * 0.67) * 0.035 * motion.stretch, 0.47 + stretch * 0.4)
        ]
        // Keep the changing volume centred and clear of the title and card edges.
        let left = lobes.map { $0.x - $0.rx * Self.orbReach }.min()!
        let right = lobes.map { $0.x + $0.rx * Self.orbReach }.max()!
        let bottom = lobes.map { $0.y - $0.ry * Self.orbReach }.min()!
        let top = lobes.map { $0.y + $0.ry * Self.orbReach }.max()!
        let scale = min(max(1, size.width - orbFit.horizontalReserve) / (right - left),
                        max(1, size.height - orbFit.verticalReserve) / (top - bottom))
        let step = orbFit.pitch
        let cols = Int(size.width / step)
        let rows = Int(size.height / step)
        var result: [Dot] = []
        result.reserveCapacity(cols * rows)
        for row in 0..<rows {
            for col in 0..<cols {
                let x = CGFloat(col) * step + (size.width - CGFloat(cols - 1) * step) / 2
                let y = CGFloat(row) * step + (size.height - CGFloat(rows - 1) * step) / 2
                let nx = Double(x - size.width / 2) / scale + (left + right) / 2
                let ny = Double(y - size.height / 2) / scale + (bottom + top) / 2
                var density = 0.0
                for lobe in lobes {
                    let dx = (nx - lobe.x) / lobe.rx
                    let dy = (ny - lobe.y) / lobe.ry
                    density += exp(-2 * (dx * dx + dy * dy))
                }
                let body = max(0, min(1, (density - Self.orbEdgeDensity) / 0.85))
                guard Self.orbKeepsDot(density: density, column: col, row: row) else { continue }
                // Brightness follows the lobes' full density, so only a few dots reach the top step.
                var level = 0.12 + (cap - 0.12) * pow(max(0, min(1, (density - 0.035) / 1.75)), 1.1)
                if sparks, body > 0.5, DotMatrixStyle.hash(col, row, Int(now * 5)) > 0.97 { level = 1 }
                let index = DotMatrixStyle.step(level: level, column: col, row: row)
                guard index > 0 else { continue }
                let rgb = colors[index]
                result.append(Dot(
                    x: x, y: y,
                    baseRadius: orbFit.dotRadius,
                    baseAlpha: 1,
                    r: rgb.x, g: rgb.y, b: rgb.z
                ))
            }
        }
        return result
    }

    // MARK: - Context management

    private func rebuildContext() {
        latestParticleImage = nil
        latestCellImage = nil
        bitmapContexts = []
        if coverage == .agentOrb {
            buildBitmapContexts()
        } else {
            rebuildCells()
        }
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
        let grid = VoiceBeamField.grid(size: fieldSize)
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
