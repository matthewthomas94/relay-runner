import AppKit
import QuartzCore
import SwiftUI

/// The colour and opacity of shimmering dots. Every style shares the
/// skeleton loader's dot size, spacing and shimmer.
struct FluxDotStyle: Equatable {
    /// The dots' colour when lit; the shimmer moves only their opacity.
    let highlight: NSColor
    let opacity: Float

    /// The skeleton loaders and the hover on the Workspace tabs and the
    /// Settings sidebar: opaque, so the dots show on black.
    static let standard = FluxDotStyle(
        highlight: SkeletonLoaderView.boneHighlightColor,
        opacity: 1
    )
}

/// Round dots that shimmer by the skeleton loader's rules: its dot size and
/// spacing, and the Gate Shift pattern, in a style's colour. The loader draws its
/// filled bones with them, and hovered navigation items their backgrounds.
///
/// Each place in a Gate Shift cell has its own shape layer, so its dots
/// light together across the field. The presence cohorts are the field's
/// mask: each cohort's layer covers its dots, and its opacity is how far
/// the cohort has arrived. A field that is all there wears no mask, since
/// masking costs an extra pass every frame the pattern moves, and one with
/// no dots there is hidden outright.
final class FluxDotLayers {
    static let presenceKey = "dotPresence"

    /// Holds the pattern layers, at the style's opacity.
    let container = CALayer()
    /// One per cohort, in the presence mask; its opacity is the cohort's
    /// presence.
    let cohortLayers = (0..<DotPresence.cohorts).map { _ in CAShapeLayer() }
    /// Holds the cohort layers. It masks the container while any dots are
    /// away or on their way.
    private let presenceMask = CALayer()
    /// Counts presence changes, so a sweep that finishes after a newer one
    /// began leaves the field to the newer one.
    private var sweep = 0
    /// The pattern layers, one per place in a Gate Shift cell.
    let patternLayers = (0..<DotGateShiftAnimation.positions).map { _ in CAShapeLayer() }
    let style: FluxDotStyle
    /// How much of the field is there, from 0 to 1.
    private(set) var presence: Double = 1
    /// Whether the dots shimmer. A field that has left stops, so a hidden
    /// hover fill costs no frames.
    private(set) var isShimmering = true

    init(style: FluxDotStyle = .standard) {
        self.style = style
        for (position, layer) in patternLayers.enumerated() {
            layer.fillColor = style.highlight.cgColor
            layer.opacity = DotGateShiftAnimation.restingOpacity(forPosition: position)
            container.addSublayer(layer)
        }
        for cohortLayer in cohortLayers {
            presenceMask.addSublayer(cohortLayer)
        }
        container.opacity = style.opacity
    }

    /// Shows the share of the dots present at `presence`, from 0 (none) to
    /// 1 (all), at once.
    func setPresence(_ presence: Double) {
        self.presence = presence
        sweep += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (cohort, layer) in cohortLayers.enumerated() {
            layer.removeAnimation(forKey: Self.presenceKey)
            layer.opacity = DotPresence.opacity(ofCohort: cohort, presence: presence)
        }
        settle()
        CATransaction.commit()
    }

    /// Masks the field only while some of its dots are away, and hides it
    /// while all of them are.
    private func settle() {
        container.mask = presence < 1 ? presenceMask : nil
        container.isHidden = presence <= 0
    }

    /// Disintegrates the dots in (to 1) or out (to 0) over `duration`: each
    /// cohort fades over its own slice of the sweep, so arriving dots
    /// scatter in and leaving dots scatter out, the last to arrive first.
    func animatePresence(to target: Double, duration: TimeInterval, completion: (() -> Void)? = nil) {
        let from = presence
        guard duration > 0, from != target else {
            setPresence(target)
            completion?()
            return
        }
        presence = target
        sweep += 1
        let sweep = self.sweep
        let arriving = target > from
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            if let self, self.sweep == sweep {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.settle()
                CATransaction.commit()
            }
            completion?()
        }
        container.mask = presenceMask
        container.isHidden = false
        for (cohort, layer) in cohortLayers.enumerated() {
            let window = DotPresence.window(ofCohort: cohort)
            // Leaving runs the sweep backwards.
            let begin = arriving ? window.start : 1 - window.end
            let end = arriving ? window.end : 1 - window.start
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = DotPresence.opacity(ofCohort: cohort, presence: from)
            fade.toValue = DotPresence.opacity(ofCohort: cohort, presence: target)
            fade.beginTime = now + begin * duration
            fade.duration = (end - begin) * duration
            fade.fillMode = .both
            fade.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.removeAnimation(forKey: Self.presenceKey)
            layer.opacity = fade.toValue as? Float ?? layer.opacity
            layer.add(fade, forKey: Self.presenceKey)
        }
        CATransaction.commit()
    }

    /// Fills each rounded shape in the view with dots and starts the
    /// shimmer. Like the notch glyph's, each dot sits on whole screen pixels,
    /// so its edges stay crisp; half a pixel off, it blurs and looks smaller.
    func fill(_ shapes: [(rect: CGRect, cornerRadius: CGFloat)], in view: NSView) {
        let diameter = SkeletonLoaderView.dotDiameter
        let patterns = patternLayers.map { _ in CGMutablePath() }
        let cohorts = cohortLayers.map { _ in CGMutablePath() }
        for shape in shapes {
            for dot in SkeletonLoaderView.dots(in: shape.rect, cornerRadius: shape.cornerRadius) {
                let rect = view.backingAlignedRect(
                    CGRect(
                        x: dot.centre.x - diameter / 2,
                        y: dot.centre.y - diameter / 2,
                        width: diameter,
                        height: diameter
                    ),
                    options: [.alignMinXNearest, .alignMinYNearest, .alignWidthNearest, .alignHeightNearest]
                )
                patterns[dot.gatePosition].addEllipse(in: rect)
                // The mask covers the dot's whole square, so the dot keeps
                // its own soft edge.
                cohorts[dot.cohort].addRect(rect)
            }
        }
        let bounds = view.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        presenceMask.frame = bounds
        for (layer, path) in zip(patternLayers, patterns) {
            layer.frame = bounds
            layer.path = path
        }
        for (layer, path) in zip(cohortLayers, cohorts) {
            layer.frame = bounds
            layer.path = path
        }
        CATransaction.commit()
        if isShimmering {
            startShimmer()
        }
    }

    func startShimmer() {
        isShimmering = true
        DotGateShiftAnimation.run(on: patternLayers)
    }

    func stopShimmer() {
        isShimmering = false
        for layer in patternLayers {
            layer.removeAnimation(forKey: SkeletonLoaderView.shimmerKey)
        }
    }
}

/// The pattern the dots play, after Gate Shift (`dotm-circular-7`) in the
/// dotmatrix loaders (github.com/zzzzshawn/matrix, main at e30b80a9,
/// `public/r/dotm-circular-7.json`): three waves cross a cell five dots a
/// side, a five-petalled one turning about its centre, a ring spreading from
/// it and a diagonal chord, so the dots light in crisp groups that shift
/// like a shutter. At the end of each cycle the waves snap back to where
/// they began, which is the shift.
///
/// A field is tiled with cells on the dot grid, every cell in step. Dotm
/// masks the cell's four corner dots off to make it round; here they play
/// the same waves instead, so a field keeps the shape it fills.
///
/// Each place in the cell has its own layer, whose opacity Core Animation
/// moves through the cycle's precomputed levels on the render server.
enum DotGateShiftAnimation {
    /// Dotm's `speed`: a cycle lasts 1.6 s divided by it.
    static let speed: Double = 1.8
    static let cycle: TimeInterval = 1.6 / speed
    /// A cell is five dots a side, so the pattern repeats every five rows
    /// and columns.
    static let side = 5
    static let positions = side * side
    /// Dotm's `BASE_OPACITY` and `GATE_OPACITY`: a dot's dimmest and brightest.
    static let baseOpacity: Double = 0.08
    static let gateOpacity: Double = 0.92
    /// How many levels a cycle is sampled into. The fastest wave turns 1.7
    /// times a cycle, so each of its turns gets some 28 of them and a dot
    /// glides between them at the display's rate.
    static let steps = 48

    /// The opacity of the dot `column` across and `row` down its cell,
    /// `phase` of the way through a cycle: Dotm's formula, with x and y
    /// measured from the cell's centre dot.
    static func opacity(column: Int, row: Int, phase: Double) -> Float {
        let x = Double(column - side / 2)
        let y = Double(row - side / 2)
        let t = phase * 2 * .pi
        let petal = pow(0.5 + 0.5 * cos(5 * atan2(y, x) - 1.7 * t), 2.2)
        let ring = 0.5 + 0.5 * cos(3.3 * hypot(x, y) - 1.2 * t)
        let chord = 0.5 + 0.5 * cos(1.6 * (x + y) + 1.35 * t)
        let blend = 0.68 * petal + 0.22 * ring + 0.1 * chord
        return Float(baseOpacity + (gateOpacity - baseOpacity) * blend)
    }

    /// A dot's place in its cell, from 0 to 24 row by row, by where it sits
    /// on the field's grid.
    static func position(column: Int, row: Int) -> Int {
        let column = (column % side + side) % side
        let row = (row % side + side) % side
        return row * side + column
    }

    /// Each level is reached an even step after the last.
    static let keyTimes: [Double] = (0...steps).map { Double($0) / Double(steps) }

    /// The levels each place steps through over a cycle, from its start to
    /// its end. The end differs from the start: the loop jumps back, as
    /// Dotm's does.
    static let loopValues: [[Float]] = (0..<positions).map { position in
        keyTimes.map { opacity(column: position % side, row: position / side, phase: $0) }
    }

    /// The brightness a place holds when the pattern cannot move: the
    /// start of the cycle, as Dotm shows under Reduce Motion.
    static func restingOpacity(forPosition position: Int) -> Float {
        loopValues[position][0]
    }

    /// Starts the pattern on a cell's layers, one per place in order. Under
    /// Reduce Motion they hold the resting pattern instead.
    static func run(on layers: [CAShapeLayer], reduceMotion: Bool = RelayLayerMotion.reduceMotion) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (position, layer) in layers.enumerated() {
            layer.opacity = restingOpacity(forPosition: position)
            guard !reduceMotion else {
                layer.removeAnimation(forKey: SkeletonLoaderView.shimmerKey)
                continue
            }
            guard layer.animation(forKey: SkeletonLoaderView.shimmerKey) == nil else { continue }
            let gate = CAKeyframeAnimation(keyPath: "opacity")
            gate.values = loopValues[position]
            gate.keyTimes = keyTimes.map { NSNumber(value: $0) }
            gate.calculationMode = .linear
            gate.duration = cycle
            gate.repeatCount = .infinity
            layer.add(gate, forKey: SkeletonLoaderView.shimmerKey)
        }
    }
}

/// A rounded shape filled with shimmering dots. It takes no clicks.
final class FluxDotsView: NSView {
    var cornerRadius: CGFloat {
        didSet { needsLayout = true }
    }

    let dots: FluxDotLayers
    private(set) var isVisible = true

    override var isFlipped: Bool { true }

    /// Disintegrates the dots in or out. Core Animation runs the sweep, so
    /// leaving plays as fully as arriving and both run at the display rate.
    func setVisible(_ visible: Bool, animated: Bool = true) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible {
            dots.startShimmer()
        }
        let duration = animated ? (visible ? DotPresence.enterDuration : DotPresence.exitDuration) : 0
        dots.animatePresence(to: visible ? 1 : 0, duration: duration) { [weak self] in
            guard let self, !self.isVisible else { return }
            self.dots.stopShimmer()
        }
    }

    init(cornerRadius: CGFloat, style: FluxDotStyle) {
        self.cornerRadius = cornerRadius
        dots = FluxDotLayers(style: style)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(dots.container)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        dots.fill([(bounds, cornerRadius)], in: self)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}

/// The hover background for navigation items: shimmering dots in place of
/// a solid fill. It stays mounted and disintegrates in and out with
/// `isVisible`; a SwiftUI removal transition stops updating the view, so it
/// could only animate the dots in.
struct FluxDotsBackground: NSViewRepresentable {
    let cornerRadius: CGFloat
    let style: FluxDotStyle
    let isVisible: Bool

    func makeNSView(context: Context) -> FluxDotsView {
        let view = FluxDotsView(cornerRadius: cornerRadius, style: style)
        view.setVisible(isVisible, animated: false)
        return view
    }

    func updateNSView(_ view: FluxDotsView, context: Context) {
        view.cornerRadius = cornerRadius
        view.setVisible(isVisible)
    }
}

// MARK: - Disintegrate transition

private struct DotPresenceKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// How much of a dot field is there, from 0 to 1. The disintegrate
    /// transition drives it; a field outside one is all there.
    var dotPresence: Double {
        get { self[DotPresenceKey.self] }
        set { self[DotPresenceKey.self] = newValue }
    }
}

/// Carries an animated presence down to the dot fields beneath it.
struct DotPresenceModifier: ViewModifier, Animatable {
    var presence: Double

    var animatableData: Double {
        get { presence }
        set { presence = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.dotPresence, presence)
    }
}

/// Dot fields arrive and leave by disintegrating: their dots scatter in
/// until the field is full, and scatter out until none are left.
struct DotDisintegrateTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(DotPresenceModifier(presence: phase.isIdentity ? 1 : 0))
    }
}

extension AnyTransition {
    /// A dot field that takes the place of content leaving, such as a
    /// skeleton loader in an `if`/`else`: it arrives only once the outgoing
    /// content has finished its exit.
    static var dotDisintegrateReplacing: AnyTransition {
        .asymmetric(
            insertion: AnyTransition(DotDisintegrateTransition()).animation(
                DotPresence.enter.delay(RelayMotion.replacementDelay)
            ),
            removal: AnyTransition(DotDisintegrateTransition()).animation(DotPresence.exit)
        )
    }

    /// Content that takes the place of a disintegrating dot field: it
    /// arrives once the dots have finished leaving, so the two never overlap.
    static func relayAfterDots(_ style: RelayMotion.Style = .surface) -> AnyTransition {
        .asymmetric(
            insertion: AnyTransition(RelayTransition(style: style)).animation(
                RelayMotion.enter.delay(DotPresence.replacementDelay)
            ),
            removal: AnyTransition(RelayTransition(style: style)).animation(RelayMotion.exit)
        )
    }
}
