import AppKit
import Metal
import QuartzCore

/// ActionGlow's dots: a band of Relay's dot matrix around the screen edges.
/// Every dot is the notch glyph's 3 pt dot on the 5 pt grid
/// (`DotMatrixStyle`); brightness only picks one of the palette's eight
/// solid colours through the shared 4 x 4 dither. The band runs round the
/// screen's physical edge, its corners only as round as the display's, and the slow waves
/// the glow always had swing it from white-hot to nothing: bright patches
/// drift around the perimeter and stretches of the edge go dark, an
/// amorphous glow rather than a steady frame (user, 2026-12-13).
///
/// Rendering runs on the GPU (RR-610): the band's dots are uploaded once per
/// layout, the per-frame field and colour step live in a Metal vertex
/// shader, and each display refresh only encodes one instanced draw into a
/// `CAMetalLayer`. Dots too far in to ever light are never uploaded.
///
/// One instance per connected screen, owned by `PerimeterOverlayManager` and
/// hosted inside a screen-saver-level NSPanel.
///
/// Pulsing: while a `propose_action` confirmation is pending the band's
/// brightness swells and settles, stepping colours rather than fading.
final class PerimeterParticleField {

    private let palette: DotMatrixStyle.Palette

    /// Fraction of the smaller screen dimension the band's falloff spans.
    private let thicknessFraction: CGFloat

    /// Computed during layout from `thicknessFraction × min(width, height)`.
    private var thickness: CGFloat = 100

    private let particleLayer = CAMetalLayer()
    private weak var hostView: NSView?

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var pulseStart: CFTimeInterval = 0
    /// How far the band has grown in from the edges: 0 at the edge, 1 full.
    /// It grows in as the glow appears and pulls back out to the edges as it
    /// goes, like the voice dots rising from and sinking into the base.
    private var revealFrom: Float = 1
    private var revealTo: Float = 1
    private var revealStart: CFTimeInterval = 0
    /// True from showing until the exit has finished.
    private var isShown = false

    private var dotBuffer: MTLBuffer?
    private(set) var dotCount = 0
    private var screenSize: CGSize = .zero
    private var screenScale: CGFloat = 2.0

    private var active = false
    private var pulsing = false

    /// RR-622: how the glow moves. With Reduce Motion it is one still frame
    /// at a steady brightness: no drifting waves and no pulse.
    struct Motion: Equatable {
        let animatesDots: Bool
        let pulses: Bool
        /// Gain on the band's brightness while shown and not pulsing.
        let brightness: Float
    }

    static func motion(pulsing: Bool, reduceMotion: Bool) -> Motion {
        if reduceMotion {
            // A pending confirmation is still brighter, without oscillating.
            return Motion(animatesDots: false, pulses: false, brightness: pulsing ? pulseRange.upperBound : 1)
        }
        return Motion(animatesDots: true, pulses: pulsing, brightness: 1)
    }

    /// Brightness gain the pulse swings between, and its half-cycle (s).
    static let pulseRange: ClosedRange<Float> = 0.75...1.3
    static let pulseHalfCycle: Double = 0.7
    /// How long the band takes to grow in from the edges and pull back out.
    static let revealDuration: TimeInterval = 0.6

    /// Shape of the field. The band falls off as (1 - inset)², scaled by
    /// `fieldLevel`; the waves swing it by ±`waveDepth`, enough to put whole
    /// patches out. Dots dimmer than `minimumLevel` are off, as in the voice beam.
    static let fieldLevel: Float = 0.7
    static let waveDepth: Float = 0.9
    /// The waves' pace against the glow's original timing: calmer.
    static let pace: Float = 0.6
    /// Where no swell is passing, the band reaches this share of its full
    /// depth; the swells carry it the rest of the way in.
    static let shallowSpan: Float = 0.45
    /// The field's brightness where no swell passes, and in a swell's peak.
    static let swellGain: ClosedRange<Float> = 0.75...1.3
    static let minimumLevel: Float = 0.08
    /// The rim row's level and how fast it fades inward, in rows. The waves
    /// gate it: `rimBase + rimSwing × wave`, clamped to 0...1, so it is
    /// white in a crest and off in a trough.
    static let rimLevel: Float = 0.92
    static let rimRows: Float = 1.0
    static let rimBase: Float = 0.6
    static let rimSwing: Float = 0.6
    /// The band's corner radius in points: the display's own rounded
    /// corners, so the glow runs round the screen's physical edge.
    static let cornerRadius: CGFloat = 10
    /// The waves' largest swing: their amplitudes over the shader's divisor.
    private static let waveMax: Float = (1 + 0.7 + 0.55 + 0.45 + 0.6 + 0.55) / 2.9
    private static let breathMax: Float = 1.04

    /// The brightest a dot at this depth can ever get. Dots that stay under
    /// `minimumLevel` are left out of the band entirely.
    static func peakLevel(inset: Float, edgeRows: Float) -> Float {
        let falloff = max(0, 1 - inset)
        let field = fieldLevel * falloff * falloff * (1 + waveDepth * waveMax) * breathMax * swellGain.upperBound
        let rim = rimLevel * exp(-edgeRows / rimRows)
        return max(field, rim) * pulseRange.upperBound
    }

    /// Read at each show, so the setting takes effect the next time the glow appears.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var motion = Motion(animatesDots: true, pulses: false, brightness: 1)

    init(palette: DotMatrixStyle.Palette = .warm, thicknessFraction: CGFloat = 0.2) {
        self.palette = palette
        self.thicknessFraction = thicknessFraction
        particleLayer.opacity = 0
        // Suppress implicit fade so our explicit animations control opacity transitions.
        particleLayer.actions = ["opacity": NSNull(), "contents": NSNull(), "bounds": NSNull(),
                                 "position": NSNull()]
        particleLayer.isOpaque = false
        particleLayer.pixelFormat = .bgra8Unorm
        // The palette is sRGB, so its colours land on screen exactly.
        particleLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        particleLayer.framebufferOnly = true
        PerimeterDotRenderer.whenReady { [weak self] renderer in
            self?.rendererBecameReady(renderer)
        }
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - Public

    func attach(to hostView: NSView) {
        self.hostView = hostView
        if let layer = hostView.layer {
            layer.addSublayer(particleLayer)
        }
        layoutInBounds(hostView.bounds)
    }

    func layoutInBounds(_ bounds: CGRect) {
        particleLayer.frame = bounds
        if bounds.size != screenSize {
            screenSize = bounds.size
            // Use the host screen's backing scale, not NSScreen.main — the
            // perimeter spans every connected screen and they may differ.
            screenScale = particleLayer.contentsScale > 0 ? particleLayer.contentsScale : 2.0
            thickness = min(bounds.width, bounds.height) * thicknessFraction
            particleLayer.drawableSize = CGSize(width: bounds.width * screenScale,
                                                height: bounds.height * screenScale)
            uploadDots()
        }
    }

    /// Override the backing scale (call before attach so layer/bitmap are sized
    /// correctly for the host screen, which may differ from the main display).
    func setBackingScale(_ scale: CGFloat) {
        screenScale = max(1.0, scale)
        particleLayer.contentsScale = screenScale
        if screenSize != .zero {
            particleLayer.drawableSize = CGSize(width: screenSize.width * screenScale,
                                                height: screenSize.height * screenScale)
        }
    }

    /// Show or hide the perimeter. When `pulsing` is true, the band's
    /// brightness swells and settles to draw attention to the pending
    /// confirmation.
    func setActive(_ active: Bool, pulsing: Bool) {
        let didChange = (self.active != active) || (self.pulsing != pulsing)
        if pulsing, !self.pulsing { pulseStart = CACurrentMediaTime() }
        self.active = active
        self.pulsing = pulsing
        guard didChange else { return }

        let now = CACurrentMediaTime()
        if active {
            motion = Self.motion(pulsing: pulsing, reduceMotion: reduceMotion())
            moveReveal(to: 1, from: isShown ? reveal(at: now) : 0, now: now)
            isShown = true
            startAnimationIfNeeded()
        } else {
            moveReveal(to: 0, from: reveal(at: now), now: now)
        }

        applyOpacity()
    }

    // MARK: - Opacity

    /// The layer fades in and out; while shown it is fully opaque, so every
    /// dot is one of the palette's solid colours.
    private func applyOpacity() {
        guard active else {
            // Fade away, easing out of view. Keep animating through the
            // fade so the dots don't freeze, then stop the display link.
            // The fade runs as long as the pull-out, easing in, so the band
            // is seen drawing back to the edges before it goes.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = particleLayer.presentation()?.opacity ?? particleLayer.opacity
            fade.toValue = 0.0
            fade.duration = motion.animatesDots ? Self.revealDuration : RelayMotion.exitDuration
            fade.timingFunction = RelayMotion.exitCurve.mediaTimingFunction
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.active else { return }
                self.isShown = false
                self.stopAnimation()
            }
            particleLayer.opacity = 0.0
            particleLayer.add(fade, forKey: "fadeOut")
            CATransaction.commit()
            return
        }

        particleLayer.removeAnimation(forKey: "fadeOut")
        // A plain opacity fade: the full-screen blur that used to ride
        // along cost a CIGaussianBlur pass per frame at entry (RR-610).
        let fromOpacity = particleLayer.presentation()?.opacity ?? particleLayer.opacity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = 1.0
        fade.duration = RelayMotion.enterDuration
        fade.timingFunction = RelayMotion.enterCurve.mediaTimingFunction
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        particleLayer.opacity = 1.0
        particleLayer.add(fade, forKey: "fadeIn")
    }

    // MARK: - Animation loop

    private func startAnimationIfNeeded() {
        guard motion.animatesDots else {
            // RR-622: Reduce Motion. One still frame, and no display link.
            stopAnimation()
            renderFrame()
            return
        }
        guard displayLink == nil else { return }
        startTime = CACurrentMediaTime()
        renderFrame()
        // Display-synced: one frame per refresh of the host view's screen,
        // capped at 60 Hz — the motion is slow, 120 Hz buys nothing.
        guard let hostView else { return }
        let link = hostView.displayLink(target: DisplayLinkTarget(self),
                                        selector: #selector(DisplayLinkTarget.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    var isAnimating: Bool { displayLink != nil }

    private func moveReveal(to target: Float, from start: Float, now: CFTimeInterval) {
        if !motion.animatesDots {
            revealFrom = target
            revealTo = target
            return
        }
        revealFrom = start
        revealTo = target
        revealStart = now
    }

    /// How far the band has grown in at `now`, easing in and out.
    func reveal(at now: CFTimeInterval) -> Float {
        let t = Float(max(0, min(1, (now - revealStart) / Self.revealDuration)))
        return revealFrom + (revealTo - revealFrom) * t * t * (3 - 2 * t)
    }

    /// The brightness gain at `now`: steady, or swinging through the pulse.
    func gain(at now: CFTimeInterval) -> Float {
        guard motion.pulses else { return motion.brightness }
        let swing = Float(0.5 - 0.5 * cos(.pi * (now - pulseStart) / Self.pulseHalfCycle))
        return Self.pulseRange.lowerBound + (Self.pulseRange.upperBound - Self.pulseRange.lowerBound) * swing
    }

    /// Encodes one instanced draw of the band's dots. The CPU side is a
    /// handful of Metal calls; the field and colour step run in the shader.
    fileprivate func renderFrame() {
        guard let drawable = nextDrawable() else { return }
        drawFrame(at: CACurrentMediaTime(), into: drawable.texture, presenting: drawable)
    }

    private func nextDrawable() -> CAMetalDrawable? {
        guard PerimeterDotRenderer.ready != nil, dotCount > 0 else { return nil }
        return particleLayer.nextDrawable()
    }

    /// Draws the frame for `now` into `texture`. Tests draw off screen here.
    @discardableResult
    func drawFrame(at now: CFTimeInterval, into texture: MTLTexture,
                   presenting drawable: CAMetalDrawable? = nil) -> MTLCommandBuffer? {
        guard let renderer = PerimeterDotRenderer.ready, let dotBuffer, dotCount > 0,
              screenSize.width > 0, screenSize.height > 0 else { return nil }
        var uniforms = PerimeterDotUniforms(
            viewWidth: Float(screenSize.width), viewHeight: Float(screenSize.height),
            scale: Float(screenScale),
            time: motion.animatesDots ? Float(now - startTime) : 0,
            gain: gain(at: now),
            dotRadius: Float(DotMatrixStyle.dotRadius),
            reveal: reveal(at: now))
        return renderer.draw(dots: dotBuffer, count: dotCount, uniforms: &uniforms,
                             palette: palette, into: texture, presenting: drawable)
    }

    private func rendererBecameReady(_ renderer: PerimeterDotRenderer) {
        particleLayer.device = renderer.device
        uploadDots()
    }

    /// Uploads the band once per layout, then draws one frame while the
    /// layer is still hidden so the first visible frame doesn't pay for
    /// drawable allocation (no hitch at entry).
    private func uploadDots() {
        guard let renderer = PerimeterDotRenderer.ready else { return }
        let gpuDots = buildBand(size: screenSize)
        dotCount = gpuDots.count
        dotBuffer = gpuDots.isEmpty ? nil : gpuDots.withUnsafeBytes {
            renderer.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        renderFrame()
    }

    // MARK: - Band

    /// The dots on the 5 pt grid that can ever light: those near an edge.
    private func buildBand(size: CGSize) -> [PerimeterGPUDot] {
        let pitch = DotMatrixStyle.pitch
        let cols = Int(size.width / pitch), rows = Int(size.height / pitch)
        guard cols > 0, rows > 0, thickness > 0 else { return [] }
        // Centred on the screen, like the voice beam's grid.
        let originX = (size.width - CGFloat(cols - 1) * pitch) / 2
        let originY = (size.height - CGFloat(rows - 1) * pitch) / 2

        // Two wave centers for radial ripples. The primary sits at the screen
        // center; the offset sits in the upper-left quadrant so the two
        // ripple patterns interfere asymmetrically rather than producing
        // symmetric moiré. Both are precomputed per-dot so the shader's
        // hot loop avoids per-frame sqrt.
        let centerX = size.width / 2, centerY = size.height / 2
        let offsetX = size.width * 0.32, offsetY = size.height * 0.68

        // Rows in from the nearest edge before no dot can light.
        let depth = (0..<max(cols, rows)).first {
            Self.peakLevel(inset: Float(CGFloat($0) * pitch / thickness), edgeRows: Float($0)) < Self.minimumLevel
        } ?? max(cols, rows)
        // Within this many rows of two edges the band curves round the corner.
        let corner = Double(Self.cornerRadius / pitch)

        var result: [PerimeterGPUDot] = []
        result.reserveCapacity(2 * depth * (cols + rows))
        for row in 0..<rows {
            let rowEdge = min(row, rows - 1 - row)
            // Inside the band only the side columns: skip straight past the middle.
            let columns: [Range<Int>] = rowEdge < depth
                ? [0..<cols]
                : [0..<min(depth, cols), max(depth, cols - depth)..<cols]
            for range in columns {
                for col in range {
                    let colEdge = min(col, cols - 1 - col)
                    guard min(rowEdge, colEdge) < depth else { continue }
                    // Rows in from the rounded rectangle's edge; the screen's
                    // corners lie outside it and stay clear.
                    let across = Double(colEdge), up = Double(rowEdge)
                    let edgeRows = across < corner && up < corner
                        ? corner - hypot(corner - across, corner - up)
                        : min(across, up)
                    guard edgeRows >= 0 else { continue }
                    let inset = Float(CGFloat(edgeRows) * pitch / thickness)
                    guard Self.peakLevel(inset: inset, edgeRows: Float(edgeRows)) >= Self.minimumLevel else { continue }
                    let x = originX + CGFloat(col) * pitch
                    let y = originY + CGFloat(row) * pitch
                    result.append(PerimeterGPUDot(
                        x: Float(x), y: Float(y),
                        cell: Float((row & 3) * 4 + (col & 3)),
                        edgeRows: Float(edgeRows),
                        inset: inset,
                        distFromCenter: Float(hypot(x - centerX, y - centerY)),
                        distFromOffsetCenter: Float(hypot(x - offsetX, y - offsetY))))
                }
            }
        }
        return result
    }
}

// MARK: - GPU

/// Weak trampoline so the display link (which retains its target) never
/// keeps a field alive.
private final class DisplayLinkTarget: NSObject {
    private weak var field: PerimeterParticleField?

    init(_ field: PerimeterParticleField) {
        self.field = field
    }

    @objc func step(_ link: CADisplayLink) {
        guard let field else {
            link.invalidate()
            return
        }
        field.renderFrame()
    }
}

/// Mirrors `struct Dot` in the shader: seven packed floats, 28-byte stride.
struct PerimeterGPUDot {
    var x: Float, y: Float
    /// The dot's cell in the 4 x 4 dither, `(row & 3) * 4 + (column & 3)`.
    var cell: Float
    /// Grid rows to the nearest screen edge; 0 is the outermost ring.
    var edgeRows: Float
    /// Distance in from the edge as a fraction of the band's thickness.
    var inset: Float
    var distFromCenter: Float, distFromOffsetCenter: Float
}

/// Mirrors `struct Uniforms` in the shader.
struct PerimeterDotUniforms {
    var viewWidth: Float, viewHeight: Float
    var scale: Float
    var time: Float
    var gain: Float
    var dotRadius: Float
    var reveal: Float
}

/// Device, queue and pipeline shared by every perimeter field. The shader
/// compiles once, off the main thread, when the first field is created at
/// app launch, so neither launch nor a glow entry waits for it.
final class PerimeterDotRenderer {
    /// The compiled renderer, published on the main thread; nil until the
    /// background compile finishes, or for good when Metal is unavailable.
    private(set) static var ready: PerimeterDotRenderer?
    private static var waiters: [(PerimeterDotRenderer) -> Void] = []
    private static var preparing = false

    /// Runs `body` on the main thread with the renderer, now if it is ready,
    /// otherwise once the background compile finishes. Main thread only.
    static func whenReady(_ body: @escaping (PerimeterDotRenderer) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let ready {
            body(ready)
            return
        }
        waiters.append(body)
        guard !preparing else { return }
        preparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let renderer = PerimeterDotRenderer()
            DispatchQueue.main.async {
                ready = renderer
                let pending = waiters
                waiters = []
                guard let renderer else { return }
                pending.forEach { $0(renderer) }
            }
        }
    }

    /// Levels the shader can look up a colour step for: 0...1 in 1/255ths.
    static let levelSteps = 256

    /// `DotMatrixStyle.step` for every dither cell and quantised level, so
    /// the shader steps colours exactly as the voice beam and orb do.
    static let stepTable: [UInt8] = (0..<16).flatMap { cell in
        (0..<levelSteps).map { level in
            UInt8(DotMatrixStyle.step(level: Double(level) / Double(levelSteps - 1),
                                      column: cell & 3, row: cell >> 2))
        }
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let steps: MTLBuffer
    private var palettes: [DotMatrixStyle.Palette: [SIMD4<Float>]] = [:]

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let steps = Self.stepTable.withUnsafeBytes({
                  device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
              }) else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "perimeterDotVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "perimeterDotFragment")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            // Premultiplied source-over, matching CoreGraphics compositing.
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("[PerimeterParticleField] Metal pipeline unavailable: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
        self.steps = steps
    }

    private func colors(_ palette: DotMatrixStyle.Palette) -> [SIMD4<Float>] {
        if let known = palettes[palette] { return known }
        let colors = palette.steps.map { SIMD4(Float($0.x), Float($0.y), Float($0.z), 1) }
        palettes[palette] = colors
        return colors
    }

    @discardableResult
    func draw(dots: MTLBuffer, count: Int, uniforms: inout PerimeterDotUniforms,
              palette: DotMatrixStyle.Palette, into texture: MTLTexture,
              presenting drawable: CAMetalDrawable? = nil) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var colors = colors(palette)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(dots, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PerimeterDotUniforms>.stride, index: 1)
        encoder.setVertexBytes(&colors, length: MemoryLayout<SIMD4<Float>>.stride * colors.count, index: 2)
        encoder.setVertexBuffer(steps, offset: 0, index: 3)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
        if let drawable { commands.present(drawable) }
        commands.commit()
        return commands
    }

    /// The glow's field per dot: the waves and breathing it has always had
    /// now swing a brightness level, not a dot's size or opacity. The level
    /// picks a palette step through the shared dither table; dim dots are
    /// off. Each lit dot is a quad one pixel larger than the 3 pt dot; the
    /// fragment stage gives it an antialiased round edge.
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Dot {
        float x; float y;
        float cell;
        float edgeRows;
        float inset;
        float distFromCenter; float distFromOffsetCenter;
    };

    struct Uniforms {
        float viewWidth; float viewHeight;
        float scale;
        float time;
        float gain;
        float dotRadius;
        float reveal;
    };

    struct VOut {
        float4 position [[position]];
        float2 local;
        float radius;
        float4 color;
    };

    vertex VOut perimeterDotVertex(uint vid [[vertex_id]],
                                   uint iid [[instance_id]],
                                   const device Dot *dots [[buffer(0)]],
                                   constant Uniforms &u [[buffer(1)]],
                                   constant float4 *palette [[buffer(2)]],
                                   const device uchar *steps [[buffer(3)]]) {
        Dot d = dots[iid];
        float t = u.time * \(PerimeterParticleField.pace);
        float breath = 0.92 + 0.12 * sin(t * 0.6);
        float w1 = sin(d.x * 0.0042 - d.y * 0.0028 - t * 2.8);
        float w2 = sin(d.x * 0.0028 + d.y * 0.0048 - t * 1.9) * 0.7;
        float w3 = sin(d.distFromCenter * 0.0095 - t * 1.4) * 0.55;
        float w4 = sin(d.distFromOffsetCenter * 0.0072 + t * 0.95) * 0.45;
        // Shorter waves break each side into several drifting patches.
        float w5 = sin(d.x * 0.013 + d.y * 0.004 + t * 1.7) * 0.6;
        float w6 = sin(d.y * 0.015 - d.x * 0.005 - t * 2.1) * 0.55;
        float wave = (w1 + w2 + w3 + w4 + w5 + w6) / 2.9;
        // How far in the glow reaches: one or two slow swells travel round
        // the edge, so it reaches deep in places and stays a thin rim
        // elsewhere, never deep on every side at once.
        float angle = atan2((d.y - u.viewHeight * 0.5) / u.viewHeight, (d.x - u.viewWidth * 0.5) / u.viewWidth);
        float swell = 0.6 * sin(angle - t * 0.35) + 0.4 * sin(2.0 * angle + t * 0.22 + 1.3);
        float reach = smoothstep(0.15, 0.85, swell);
        // Growing in from the edges and pulling back out: the band's depth
        // follows the reveal, and the rim arrives first and leaves last.
        float span = (\(PerimeterParticleField.shallowSpan) + \(1 - PerimeterParticleField.shallowSpan) * reach)
            * max(u.reveal, 0.001);
        float falloff = max(0.0, 1.0 - d.inset / span);
        float field = \(PerimeterParticleField.fieldLevel) * falloff * falloff
            * max(0.0, 1.0 + \(PerimeterParticleField.waveDepth) * wave) * breath
            * (\(PerimeterParticleField.swellGain.lowerBound)
               + \(PerimeterParticleField.swellGain.upperBound - PerimeterParticleField.swellGain.lowerBound) * reach);
        float rim = \(PerimeterParticleField.rimLevel)
            * clamp(\(PerimeterParticleField.rimBase) + \(PerimeterParticleField.rimSwing) * wave, 0.0, 1.0)
            * exp(-d.edgeRows / \(PerimeterParticleField.rimRows))
            * smoothstep(0.0, 0.35, u.reveal);
        float level = max(field, rim) * u.gain;

        uint step = 0;
        if (level >= \(PerimeterParticleField.minimumLevel)) {
            uint quantised = uint(min(level, 1.0) * \(levelSteps - 1).0 + 0.5);
            step = steps[uint(d.cell) * \(levelSteps) + quantised];
        }

        VOut o;
        o.local = float2(0.0);
        o.radius = 0.0;
        o.color = float4(0.0);
        if (step <= 1) {
            // Off: a degenerate, off-screen quad, so nothing rasterizes.
            // The near-black first step is left out too: over light pages
            // it reads as a dark dotted frame, so the band ends on red.
            o.position = float4(-2.0, -2.0, 0.0, 1.0);
            return o;
        }
        float rpx = u.dotRadius * u.scale;
        float extent = rpx + 1.0;
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float2 viewPx = float2(u.viewWidth, u.viewHeight) * u.scale;
        float2 px = float2(d.x, d.y) * u.scale + corner * extent;
        o.position = float4(px / viewPx * 2.0 - 1.0, 0.0, 1.0);
        o.local = corner * extent;
        o.radius = rpx;
        o.color = palette[step];
        return o;
    }

    fragment float4 perimeterDotFragment(VOut in [[stage_in]]) {
        float coverage = saturate(in.radius + 0.5 - length(in.local));
        return float4(in.color.rgb * coverage, coverage);
    }
    """
}
