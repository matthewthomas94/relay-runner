import AppKit
import Metal
import QuartzCore

/// Perimeter-masked sibling of `ParticleFieldRenderer`. Reuses the same
/// halftone-dot grid + sin-wave animation + per-dot color pipeline, but the
/// visibility mask favors dots near the screen edges instead of along the
/// bottom — so the field paints the perimeter rather than the bottom band.
///
/// Rendering runs on the GPU (RR-610): the dot grid is uploaded once, the
/// per-frame wave math lives in a Metal vertex shader, and each display
/// refresh only encodes one instanced draw of the band's dots into a
/// `CAMetalLayer`. The main thread no longer clears, fills or uploads a
/// full-screen bitmap per frame.
///
/// One instance per connected screen, owned by `PerimeterOverlayManager` and
/// hosted inside a screen-saver-level NSPanel.
///
/// Pulsing: animates the host layer opacity between two values when
/// `setActive(true, pulsing: true)` — used while a `propose_action`
/// confirmation is pending.
final class PerimeterParticleField {

    // Reuse ParticleFieldRenderer.Theme so the colors are guaranteed identical
    // to the existing reply state — no risk of drift when the theme is tuned.
    private let theme: ParticleFieldRenderer.Theme

    /// Fraction of the smaller screen dimension the visible band spans.
    /// At 0.55, the four edge falloffs overlap inside the middle ~10% — every
    /// dot on screen has some opacity, with a clear edge bias. Tunable via
    /// init for testing tighter / wider bands.
    private let thicknessFraction: CGFloat

    /// Falloff exponent. Lower = softer (dots stay visible deeper inward),
    /// higher = sharper edge band. 0.9 reads as "wide perimeter glow" —
    /// matches the design reference where dots span most of the screen.
    private let falloffExponent: CGFloat

    /// Computed during layout from `thicknessFraction × min(width, height)`.
    private var thickness: CGFloat = 100

    private let particleLayer = CAMetalLayer()
    private weak var hostView: NSView?

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0

    private var dotBuffer: MTLBuffer?
    private var dotCount = 0
    private var screenSize: CGSize = .zero
    private var screenScale: CGFloat = 2.0

    private var active = false
    private var pulsing = false

    /// RR-622: how the glow moves. With Reduce Motion it is one still frame
    /// at a steady opacity: no drifting dots and no pulse.
    struct Motion: Equatable {
        let animatesDots: Bool
        let pulses: Bool
        /// The opacity the glow rests at while shown.
        let opacity: Float
    }

    static func motion(pulsing: Bool, reduceMotion: Bool) -> Motion {
        if reduceMotion {
            // A pending confirmation is still brighter, without oscillating.
            return Motion(animatesDots: false, pulses: false, opacity: pulsing ? 1.0 : 0.75)
        }
        return Motion(animatesDots: true, pulses: pulsing, opacity: pulsing ? 0.78 : 0.75)
    }

    /// Read at each show, so the setting takes effect the next time the glow appears.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var motion = Motion(animatesDots: true, pulses: false, opacity: 0.75)

    // Same dot model as ParticleFieldRenderer — kept private so this file
    // stays self-contained. Adds precomputed radial distances from two
    // "wave centers" so the vertex shader doesn't repeat sqrt per dot per
    // frame. Two centers means two overlapping radial ripples,
    // which destroys the linear-stripe character a single planar sin
    // produces and matches the soft cloud-like motion in the design ref.
    private struct Dot {
        let x: CGFloat, y: CGFloat
        let baseRadius: CGFloat
        let baseAlpha: CGFloat
        let r: CGFloat, g: CGFloat, b: CGFloat
        let distFromCenter: CGFloat       // ripple from screen center
        let distFromOffsetCenter: CGFloat // ripple from off-axis point
    }
    private var dots: [Dot] = []

    private let spacing: CGFloat = 8
    private let maxDotRadius: CGFloat = 3.0
    private let minDotRadius: CGFloat = 0.3

    init(theme: ParticleFieldRenderer.Theme = .tts,
         thicknessFraction: CGFloat = 0.35,
         falloffExponent: CGFloat = 0.9) {
        self.theme = theme
        self.thicknessFraction = thicknessFraction
        self.falloffExponent = falloffExponent
        particleLayer.opacity = 0
        // Suppress implicit fade so our explicit animations control opacity transitions.
        particleLayer.actions = ["opacity": NSNull(), "contents": NSNull(), "bounds": NSNull(),
                                 "position": NSNull()]
        particleLayer.isOpaque = false
        particleLayer.pixelFormat = .bgra8Unorm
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
            // Recompute thickness for this screen — at 0.55 of the shorter
            // edge, a 1080p display gets ~600pt of falloff, a 27" 5K gets
            // ~830pt. The four edges' falloffs overlap inside the middle so
            // every dot on screen has some opacity.
            thickness = min(bounds.width, bounds.height) * thicknessFraction
            particleLayer.drawableSize = CGSize(width: bounds.width * screenScale,
                                                height: bounds.height * screenScale)
            dots = buildDotGrid(size: bounds.size)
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

    /// Show or hide the perimeter. When `pulsing` is true, the layer opacity
    /// oscillates to draw attention to the pending confirmation. When false,
    /// it sits at a calmer steady opacity.
    func setActive(_ active: Bool, pulsing: Bool) {
        let didChange = (self.active != active) || (self.pulsing != pulsing)
        self.active = active
        self.pulsing = pulsing
        guard didChange else { return }

        if active {
            motion = Self.motion(pulsing: pulsing, reduceMotion: reduceMotion())
            startAnimationIfNeeded()
        }

        applyOpacity()
    }

    // MARK: - Opacity / pulse

    private func applyOpacity() {
        particleLayer.removeAnimation(forKey: "pulse")

        guard active else {
            // Fade away, easing out of view. Keep animating through the
            // fade so the dots don't freeze, then stop the display link.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = particleLayer.presentation()?.opacity ?? particleLayer.opacity
            fade.toValue = 0.0
            fade.duration = RelayMotion.exitDuration
            fade.timingFunction = RelayMotion.exitCurve.mediaTimingFunction
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.active else { return }
                self.stopAnimation()
            }
            particleLayer.opacity = 0.0
            particleLayer.add(fade, forKey: "fadeOut")
            CATransaction.commit()
            return
        }

        particleLayer.removeAnimation(forKey: "fadeOut")

        if motion.pulses {
            // Pull eyes — oscillate between an attention-getting bright opacity
            // and a calmer level. ~0.7s per half-cycle reads as "I want a
            // response" without being annoying.
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.55
            pulse.toValue = 1.0
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            particleLayer.opacity = 0.78          // mid-point — settles here on stop
            particleLayer.add(pulse, forKey: "pulse")
        } else {
            // Steady "ActionGlow active, no decision needed" state.
            // A plain opacity fade: the full-screen blur that used to ride
            // along cost a CIGaussianBlur pass per frame at entry (RR-610).
            let fromOpacity = particleLayer.presentation()?.opacity ?? particleLayer.opacity
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = motion.opacity
            fade.duration = RelayMotion.enterDuration
            fade.timingFunction = RelayMotion.enterCurve.mediaTimingFunction
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            particleLayer.opacity = motion.opacity
            particleLayer.add(fade, forKey: "fadeIn")
        }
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

    /// Encodes one instanced draw of the band's dots. The CPU side is a
    /// handful of Metal calls; the per-dot waves run in the vertex shader.
    fileprivate func renderFrame() {
        guard let renderer = PerimeterDotRenderer.ready, let dotBuffer, dotCount > 0,
              screenSize.width > 0, screenSize.height > 0,
              let drawable = particleLayer.nextDrawable() else { return }
        var uniforms = PerimeterDotUniforms(
            viewWidth: Float(screenSize.width), viewHeight: Float(screenSize.height),
            scale: Float(screenScale),
            time: motion.animatesDots ? Float(CACurrentMediaTime() - startTime) : 0)
        renderer.draw(dots: dotBuffer, count: dotCount, uniforms: &uniforms, into: drawable)
    }

    private func rendererBecameReady(_ renderer: PerimeterDotRenderer) {
        particleLayer.device = renderer.device
        uploadDots()
    }

    /// Uploads the dot grid once per layout, then draws one frame while the
    /// layer is still hidden so the first visible frame doesn't pay for
    /// drawable allocation (no hitch at entry).
    private func uploadDots() {
        guard let renderer = PerimeterDotRenderer.ready else { return }
        let gpuDots = dots.map {
            PerimeterGPUDot(x: Float($0.x), y: Float($0.y),
                            baseRadius: Float($0.baseRadius), baseAlpha: Float($0.baseAlpha),
                            r: Float($0.r), g: Float($0.g), b: Float($0.b),
                            distFromCenter: Float($0.distFromCenter),
                            distFromOffsetCenter: Float($0.distFromOffsetCenter))
        }
        dotCount = gpuDots.count
        dotBuffer = gpuDots.isEmpty ? nil : gpuDots.withUnsafeBytes {
            renderer.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        renderFrame()
    }

    // MARK: - Dot grid generation (perimeter mask)

    private func buildDotGrid(size: CGSize) -> [Dot] {
        let cols = Int(size.width / spacing) + 1
        let rows = Int(size.height / spacing) + 1

        var result: [Dot] = []
        result.reserveCapacity(cols * rows / 4)

        // Two wave centers for radial ripples. The primary sits at the screen
        // center; the offset sits in the upper-left quadrant so the two
        // ripple patterns interfere asymmetrically rather than producing
        // symmetric moiré. Both are precomputed per-dot so the shader's
        // hot loop avoids per-frame sqrt.
        let centerX = size.width / 2
        let centerY = size.height / 2
        let offsetX = size.width * 0.32
        let offsetY = size.height * 0.68

        // Deterministic pseudo-random for color variation — same constants as
        // ParticleFieldRenderer.buildDotGrid so colors come from the same
        // distribution.
        var seed: UInt64 = 12345

        for row in 0..<rows {
            for col in 0..<cols {
                let x = CGFloat(col) * spacing + spacing / 2
                let y = CGFloat(row) * spacing + spacing / 2

                // Perimeter mask. distFromEdge is the L∞ distance to the
                // nearest screen edge — small near edges, large in the center.
                // The falloff curve uses `falloffExponent` (default 0.9 for
                // a soft, wide band) so dots stay readable well into the
                // screen rather than vanishing right after the edge.
                let distLeft = x
                let distRight = size.width - x
                let distBottom = y
                let distTop = size.height - y
                let distFromEdge = min(distLeft, distRight, distBottom, distTop)

                guard distFromEdge < thickness else { continue }
                let t = distFromEdge / thickness                  // 0 at edge, 1 at inner cutoff
                let edgeFactor = pow(1.0 - t, falloffExponent)
                guard edgeFactor > 0.015 else { continue }        // tighter cutoff: keep faint center dots

                let dotRadius = minDotRadius + (maxDotRadius - minDotRadius) * edgeFactor
                let dotAlpha = 0.2 + 0.6 * edgeFactor

                // Per-dot color variation — same hue/sat/bri jitter recipe as
                // ParticleFieldRenderer so the perimeter palette matches the
                // bottom-of-screen reply field exactly.
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let r1 = CGFloat(seed >> 33) / CGFloat(UInt32.max)
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let r2 = CGFloat(seed >> 33) / CGFloat(UInt32.max)
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let r3 = CGFloat(seed >> 33) / CGFloat(UInt32.max)

                let hue = theme.baseHue + (r1 - 0.5) * 0.08
                let sat = max(0.1, min(1.0, theme.baseSaturation + (r2 - 0.5) * 0.2))
                let bri = max(0.4, min(1.0, 0.7 + (r3 - 0.5) * 0.3))

                let c = NSColor(hue: hue, saturation: sat, brightness: bri, alpha: 1.0)
                var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, ca: CGFloat = 0
                c.usingColorSpace(.sRGB)?.getRed(&cr, green: &cg, blue: &cb, alpha: &ca)

                // Lift dots at the very edge toward the theme highlight — same
                // device the bottom field uses to pop the leading edge.
                let liftWeight = pow(edgeFactor, 3.0) * 0.70
                let h = theme.baseHighlight
                let fr = cr * (1 - liftWeight) + h.r * liftWeight
                let fg = cg * (1 - liftWeight) + h.g * liftWeight
                let fb = cb * (1 - liftWeight) + h.b * liftWeight

                let dxC = x - centerX, dyC = y - centerY
                let dxO = x - offsetX, dyO = y - offsetY
                let distFromCenter = sqrt(dxC * dxC + dyC * dyC)
                let distFromOffsetCenter = sqrt(dxO * dxO + dyO * dyO)

                result.append(Dot(
                    x: x, y: y,
                    baseRadius: dotRadius, baseAlpha: dotAlpha,
                    r: fr, g: fg, b: fb,
                    distFromCenter: distFromCenter,
                    distFromOffsetCenter: distFromOffsetCenter))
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

/// Mirrors `struct Dot` in the shader: nine packed floats, 36-byte stride.
struct PerimeterGPUDot {
    var x: Float, y: Float
    var baseRadius: Float, baseAlpha: Float
    var r: Float, g: Float, b: Float
    var distFromCenter: Float, distFromOffsetCenter: Float
}

/// Mirrors `struct Uniforms` in the shader.
struct PerimeterDotUniforms {
    var viewWidth: Float, viewHeight: Float
    var scale: Float
    var time: Float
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

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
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
    }

    func draw(dots: MTLBuffer, count: Int, uniforms: inout PerimeterDotUniforms, into drawable: CAMetalDrawable) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(dots, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PerimeterDotUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// Same waves, breathing and radius/alpha modulation the CPU renderer
    /// applied per dot, now evaluated per instance on the GPU. Each dot is a
    /// quad one pixel larger than its radius; the fragment stage gives it
    /// an antialiased round edge.
    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Dot {
        float x; float y;
        float baseRadius; float baseAlpha;
        float r; float g; float b;
        float distFromCenter; float distFromOffsetCenter;
    };

    struct Uniforms {
        float viewWidth; float viewHeight;
        float scale;
        float time;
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
                                   constant Uniforms &u [[buffer(1)]]) {
        Dot d = dots[iid];
        float t = u.time;
        float breath = 0.92 + 0.12 * sin(t * 0.6);
        float w1 = sin(d.x * 0.0042 - d.y * 0.0028 - t * 2.8);
        float w2 = sin(d.x * 0.0028 + d.y * 0.0048 - t * 1.9) * 0.7;
        float w3 = sin(d.distFromCenter * 0.0095 - t * 1.4) * 0.55;
        float w4 = sin(d.distFromOffsetCenter * 0.0072 + t * 0.95) * 0.45;
        float wave = (w1 + w2 + w3 + w4) / 2.2;
        float radius = d.baseRadius * (1.0 + wave * 0.55) * breath;
        float alpha = d.baseAlpha * (1.0 + wave * 0.45) * breath;

        VOut o;
        o.local = float2(0.0);
        o.radius = 0.0;
        o.color = float4(0.0);
        if (radius <= 0.1 || alpha <= 0.02) {
            // Degenerate, off-screen quad: nothing rasterizes.
            o.position = float4(-2.0, -2.0, 0.0, 1.0);
            return o;
        }
        float rpx = radius * u.scale;
        float extent = rpx + 1.0;
        float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        float2 viewPx = float2(u.viewWidth, u.viewHeight) * u.scale;
        float2 px = float2(d.x, d.y) * u.scale + corner * extent;
        o.position = float4(px / viewPx * 2.0 - 1.0, 0.0, 1.0);
        o.local = corner * extent;
        o.radius = rpx;
        o.color = float4(d.r, d.g, d.b, min(alpha, 1.0));
        return o;
    }

    fragment float4 perimeterDotFragment(VOut in [[stage_in]]) {
        float coverage = saturate(in.radius + 0.5 - length(in.local));
        float a = in.color.a * coverage;
        return float4(in.color.rgb * a, a);
    }
    """
}
