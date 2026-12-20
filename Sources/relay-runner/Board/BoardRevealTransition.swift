import AppKit
import QuartzCore

enum BoardRevealTransitionTiming {
    static let firstMotionBudget: TimeInterval = 0.10
    static let contentRevealDuration: TimeInterval = 0.38 * RelayMotion.durationScale
    static let contentHideDuration: TimeInterval = 0.22 * RelayMotion.durationScale

    /// The surface widens and drops, then the content arrives.
    static var revealAnimationDuration: TimeInterval {
        surfaceOpenDuration + contentRevealDuration
    }

    /// The content hides while the surface lifts, then the surface narrows.
    static var dismissAnimationDuration: TimeInterval {
        max(contentHideDuration, WorkspaceMotion.closeLift.duration)
            + WorkspaceMotion.closeNarrow.duration
    }

    /// RR-566: past this, an opening surface that has not reached its full
    /// height is set there, so the reveal always finishes. The margin covers
    /// a slow first open, whose animation catches up by elapsed time.
    static var revealDeadline: TimeInterval {
        surfaceOpenDuration + 1
    }

    private static var surfaceOpenDuration: TimeInterval {
        WorkspaceMotion.openWiden.duration + WorkspaceMotion.openDrop.duration
    }
}

struct BoardRevealTransitionPlan: Equatable {
    let compactFrame: CGRect
    let fullWidthFrame: CGRect
    let expandedFrame: CGRect
    let glyphFrame: CGRect
    let compactLeadingSpacerWidth: CGFloat
    let compactNotchSpacerWidth: CGFloat
}

enum BoardRevealTransitionPlanner {
    static let minimumCompactWidth: CGFloat = 236
    static var expandedSurfaceHeight: CGFloat {
        ProgramBoardBackdropStyle.backdropHeight
    }
    static var expandedSurfaceCornerRadius: CGFloat {
        ProgramBoardBackdropStyle.bottomCornerRadius
    }
    static let bottomScreenMargin: CGFloat = 54

    /// The surface's bottom corner radius at `rect`, which shrinks with it.
    static func bottomCornerRadius(for rect: CGRect) -> CGFloat {
        min(expandedSurfaceCornerRadius, rect.height / 2, rect.width / 2)
    }

    static func plan(for geometry: NotchStatusDisplayGeometry) -> BoardRevealTransitionPlan {
        plan(
            for: geometry.frame,
            notchPlacement: NotchStatusPlacementPlanner.placement(for: geometry)
        )
    }

    static func plan(for screenFrame: CGRect) -> BoardRevealTransitionPlan {
        plan(for: NotchStatusDisplayGeometry(screenFrame: screenFrame))
    }

    static func plan(
        for screenFrame: CGRect,
        notchPlacement: NotchStatusPlacement?
    ) -> BoardRevealTransitionPlan {
        let glyphSize = NotchStatusPlacementPlanner.glyphSize
        let compactWidth = max(minimumCompactWidth, notchPlacement?.visibleFrame.width ?? 0)
        let compactCenterX = notchPlacement.map {
            $0.visibleFrame.midX - screenFrame.minX
        } ?? screenFrame.width / 2
        let compactX = min(
            max(0, compactCenterX - compactWidth / 2),
            max(0, screenFrame.width - compactWidth)
        )
        let compactFrame = CGRect(
            x: compactX,
            y: 0,
            width: compactWidth,
            height: glyphSize.height
        )
        let glyphX = notchPlacement.map {
            $0.glyphScreenX - screenFrame.minX
        } ?? compactFrame.maxX - glyphSize.width
        let glyphFrame = CGRect(
            x: min(max(0, glyphX), max(0, screenFrame.width - glyphSize.width)),
            y: 0,
            width: glyphSize.width,
            height: glyphSize.height
        )
        let fullWidthFrame = CGRect(
            x: 0,
            y: 0,
            width: screenFrame.width,
            height: glyphSize.height
        )
        let expandedHeight = max(
            glyphSize.height,
            min(expandedSurfaceHeight, screenFrame.height - bottomScreenMargin)
        )
        let expandedFrame = CGRect(
            x: 0,
            y: 0,
            width: screenFrame.width,
            height: expandedHeight
        )

        return BoardRevealTransitionPlan(
            compactFrame: compactFrame,
            fullWidthFrame: fullWidthFrame,
            expandedFrame: expandedFrame,
            glyphFrame: glyphFrame,
            compactLeadingSpacerWidth: notchPlacement?.leadingSpacerWidth ?? 0,
            compactNotchSpacerWidth: notchPlacement?.notchSpacerWidth ?? 0
        )
    }
}

extension NotchStatusDisplayGeometry {
    init(screenFrame: CGRect) {
        self.init(
            frame: screenFrame,
            visibleFrame: screenFrame
        )
    }
}

final class BoardRevealContainerView: NSView {
    private var plan: BoardRevealTransitionPlan
    private let revealView: BoardRevealSurfaceView
    private let glyphView: BoardRevealGlyphView
    /// RR-596: follows the surface's animated frame, so content still
    /// fading out (or in) is cropped at the surface's edge.
    private let contentClipView = BoardRevealContentClipView()
    private let contentContainerView = NSView()
    private var heldContentSize: CGSize?
    private let hostedContentView: NSView
    private let reduceMotion: Bool
    private var revealExpanded = false
    private var contentVisible = false
    private var contentBlurGeneration = 0
    /// RR-566: identifies the reveal in progress; a newer opening or a
    /// dismiss retires it.
    private var revealGeneration = 0
    private var loading: Bool

    override var isFlipped: Bool { true }

    init(
        frame: NSRect,
        contentView: NSView,
        displayGeometry: NotchStatusDisplayGeometry,
        startsLoading: Bool
    ) {
        let plan = BoardRevealTransitionPlanner.plan(for: displayGeometry)
        self.plan = plan
        self.revealView = BoardRevealSurfaceView(frame: frame, plan: plan)
        self.glyphView = BoardRevealGlyphView(frame: frame, plan: plan)
        self.hostedContentView = contentView
        self.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.loading = startsLoading
        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        revealView.setLoading(startsLoading)
        revealView.autoresizingMask = [.width, .height]
        addSubview(revealView)

        addSubview(contentClipView)
        contentContainerView.wantsLayer = true
        contentContainerView.layer?.backgroundColor = NSColor.clear.cgColor
        contentContainerView.frame = bounds
        contentContainerView.alphaValue = 0
        contentContainerView.isHidden = true
        setContentScale(hiddenContentScale)
        contentClipView.addSubview(contentContainerView)

        hostedContentView.frame = contentContainerView.bounds
        hostedContentView.autoresizingMask = [.width, .height]
        contentContainerView.addSubview(hostedContentView)

        glyphView.setLoading(startsLoading)
        glyphView.autoresizingMask = [.width, .height]
        addSubview(glyphView)

        revealView.onSurfaceChange = { [weak self] surface, moving in
            self?.clipContent(to: surface, moving: moving)
        }
        clipContent(to: revealView.surfaceFrame, moving: false)
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        revealView.cancelAnimation()
    }

    func setLoading(_ loading: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.setLoading(loading)
            }
            return
        }

        self.loading = loading
        revealView.setLoading(loading)
        glyphView.setLoading(loading)
        revealContentIfReady()
    }

    func canReuse(displayGeometry: NotchStatusDisplayGeometry) -> Bool {
        BoardRevealTransitionPlanner.plan(for: displayGeometry) == plan
    }

    /// RR-564: a detached Workspace window docks back under the notch of
    /// the built-in or main display, which may not be the one it opened on.
    func updatePlan(for displayGeometry: NotchStatusDisplayGeometry) {
        let next = BoardRevealTransitionPlanner.plan(for: displayGeometry)
        guard next != plan else { return }
        plan = next
        revealView.updatePlan(next)
        glyphView.updatePlan(next)
    }

    private(set) var isDetached = false

    /// RR-564: while the window flies between the notch and its detached
    /// frame, the content is laid out once at `size`, pinned to the top
    /// left, instead of on every step of the flight.
    func holdContentSize(_ size: CGSize) {
        heldContentSize = size
        layoutContentContainer()
    }

    func releaseContentSize() {
        heldContentSize = nil
        layoutContentContainer()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutContentContainer()
    }

    /// The content keeps the container's coordinates whatever the clip's
    /// frame, so the clip never moves or resizes it.
    private func layoutContentContainer() {
        let frame = CGRect(origin: .zero, size: heldContentSize ?? bounds.size)
        guard contentContainerView.frame != frame else { return }
        contentContainerView.frame = frame
    }

    /// RR-596: crops the content to the surface on every frame. While the
    /// surface moves, the clip also rounds its bottom corners as the surface
    /// does; at rest it is a plain rectangle, which needs no offscreen pass.
    /// The content has gone before the surface narrows into its notch shape,
    /// and only arrives once it has opened, so the rectangle suffices.
    private func clipContent(to surface: CGRect, moving: Bool) {
        contentClipView.frame = surface
        contentClipView.setBoundsOrigin(surface.origin)
        contentClipView.layer?.cornerRadius = moving
            ? BoardRevealTransitionPlanner.bottomCornerRadius(for: surface)
            : 0
    }

    /// RR-564: detached, the surface fills the window as the user moves and
    /// resizes it, and the notch glyph, which only belongs under the notch,
    /// fades out. Docking returns both before the close animation.
    func setDetached(_ detached: Bool, animated: Bool) {
        guard detached != isDetached else { return }
        isDetached = detached
        revealView.fillsBounds = detached
        let alpha: CGFloat = detached ? 0 : 1
        // The four dots stay with the notch: they go the moment the window
        // starts to drop, rather than riding down with it.
        guard animated, !reduceMotion, !detached else {
            glyphView.alphaValue = alpha
            glyphView.isHidden = detached
            return
        }
        glyphView.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = detached ? RelayMotion.exitDuration : RelayMotion.enterDuration
            context.timingFunction = detached ? Self.hideTiming : Self.revealTiming
            glyphView.animator().alphaValue = alpha
        } completionHandler: { [weak self] in
            guard let self, self.isDetached == detached else { return }
            self.glyphView.isHidden = detached
        }
    }

    var isPreparedForOpening: Bool {
        !revealExpanded
            && !contentVisible
            && contentContainerView.isHidden
            && revealView.isCompact
    }

    func prepareForOpening(startsLoading: Bool) {
        revealGeneration += 1
        revealView.cancelAnimation()
        revealView.showCompact()
        revealExpanded = false
        contentVisible = false
        contentContainerView.alphaValue = 0
        contentContainerView.isHidden = true
        setContentScale(hiddenContentScale)
        setLoading(startsLoading)
    }

    /// RR-622: reopened while its close animation is running. The surface
    /// keeps the frame it has reached, and `animateReveal` opens it again
    /// from there instead of from the notch.
    func prepareForReopening(startsLoading: Bool) {
        revealGeneration += 1
        revealView.cancelAnimation()
        revealExpanded = false
        setLoading(startsLoading)
    }

    func setUpdateCheckActive(_ active: Bool) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.setUpdateCheckActive(active)
            }
            return
        }

        glyphView.setLoading(active)
    }

    /// `surfaceExpanded` runs once the surface has opened fully, as the
    /// content starts to arrive; the Workspace detaches from there.
    ///
    /// RR-566: the surface opens whether or not the board has loaded; a
    /// loading board shows the loader. Should the surface animation not
    /// finish by `deadline`, the surface is set fully open then, so the
    /// reveal can never stop halfway.
    func animateReveal(
        firstMotion: @escaping () -> Void,
        surfaceExpanded: @escaping () -> Void = {},
        deadline: TimeInterval = BoardRevealTransitionTiming.revealDeadline,
        completion: @escaping () -> Void
    ) {
        revealGeneration += 1
        let generation = revealGeneration
        var finished = false
        let finish: (_ snap: Bool) -> Void = { [weak self] snap in
            guard let self, !finished, generation == self.revealGeneration else { return }
            finished = true
            if snap { self.revealView.showExpanded() }
            self.revealExpanded = true
            self.revealContentIfReady(completion: completion)
            surfaceExpanded()
        }

        guard !reduceMotion else {
            firstMotion()
            finish(true)
            return
        }

        if revealView.isTallerThanNotchStrip {
            // RR-622: caught mid-close while it was still lifting. It is
            // already full width, so it only drops again from where it is.
            revealView.animateToExpanded(stage: WorkspaceMotion.openDrop, firstMotion: firstMotion) {
                finish(false)
            }
        } else {
            revealView.animateToFullWidth(stage: WorkspaceMotion.openWiden, firstMotion: firstMotion) { [weak self] in
                guard let self else { return }
                self.revealView.animateToExpanded(stage: WorkspaceMotion.openDrop) { finish(false) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) {
            finish(true)
        }
    }

    /// Whether the surface has opened to its full height.
    var isRevealExpanded: Bool { revealExpanded }

    func animateReveal(completion: @escaping () -> Void) {
        animateReveal(firstMotion: {}, completion: completion)
    }

    func animateDismiss(
        firstMotion: @escaping () -> Void,
        completion: @escaping () -> Void
    ) {
        // A dismiss from any point of the reveal retires it.
        revealGeneration += 1
        guard !reduceMotion else {
            firstMotion()
            revealView.cancelAnimation()
            contentContainerView.isHidden = true
            completion()
            return
        }

        firstMotion()
        // The content leaves as the surface lifts, so nothing waits on it.
        hideContentIfNeeded {}
        revealView.setLoading(false)
        revealView.animateToFullWidth(stage: WorkspaceMotion.closeLift) { [weak self] in
            guard let self else { return }
            self.revealView.animateToCompact(stage: WorkspaceMotion.closeNarrow) {
                completion()
            }
        }
    }

    func animateDismiss(completion: @escaping () -> Void) {
        animateDismiss(firstMotion: {}, completion: completion)
    }

    private func revealContentIfReady(completion: (() -> Void)? = nil) {
        guard revealExpanded else {
            completion?()
            return
        }
        guard !loading else {
            completion?()
            return
        }
        guard !contentVisible else {
            completion?()
            return
        }

        contentVisible = true
        contentContainerView.isHidden = false
        contentContainerView.alphaValue = 0
        setContentScale(hiddenContentScale)
        // The Workspace takes the loader's place only once it has left.
        let loaderExit = revealView.loadingExitRemaining
        let delay = loaderExit > 0 ? loaderExit + RelayMotion.replacementGap : 0
        animateContentScale(
            from: hiddenContentScale,
            to: 1,
            duration: BoardRevealTransitionTiming.contentRevealDuration,
            timing: Self.revealTiming,
            delay: delay
        )
        let blurGeneration = animateContentBlur(
            from: hiddenContentBlurRadius,
            to: 0,
            duration: BoardRevealTransitionTiming.contentRevealDuration,
            timing: Self.revealTiming,
            delay: delay
        )
        let fade: () -> Void = { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = BoardRevealTransitionTiming.contentRevealDuration
                context.timingFunction = Self.revealTiming
                self.contentContainerView.animator().alphaValue = 1
            } completionHandler: { [weak self] in
                self?.removeContentBlur(ifCurrent: blurGeneration)
                completion?()
            }
        }
        guard delay > 0 else {
            fade()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            // A hide that starts during the wait supersedes this reveal.
            guard let self, blurGeneration == self.contentBlurGeneration else {
                completion?()
                return
            }
            fade()
        }
    }

    private func hideContentIfNeeded(completion: @escaping () -> Void) {
        guard contentVisible else {
            completion()
            return
        }

        contentVisible = false
        animateContentScale(
            from: 1,
            to: hiddenContentScale,
            duration: BoardRevealTransitionTiming.contentHideDuration,
            timing: Self.hideTiming
        )
        let blurGeneration = animateContentBlur(
            from: 0,
            to: hiddenContentBlurRadius,
            duration: BoardRevealTransitionTiming.contentHideDuration,
            timing: Self.hideTiming
        )
        NSAnimationContext.runAnimationGroup { context in
            context.duration = BoardRevealTransitionTiming.contentHideDuration
            context.timingFunction = Self.hideTiming
            contentContainerView.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // RR-622: a reopen during the close may have shown it again.
            if self?.contentVisible == false {
                self?.contentContainerView.isHidden = true
            }
            self?.removeContentBlur(ifCurrent: blurGeneration)
            completion()
        }
    }

    private func setContentScale(_ scale: CGFloat) {
        guard let layer = contentContainerView.layer else { return }
        layer.transform = RelayLayerMotion.centeredScale(scale, on: layer)
    }

    private func animateContentScale(
        from: CGFloat,
        to: CGFloat,
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction,
        delay: CFTimeInterval = 0
    ) {
        guard let layer = contentContainerView.layer else { return }
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = layer.animation(forKey: "boardRevealContentScale") != nil
            ? layer.presentation()?.transform ?? layer.transform
            : RelayLayerMotion.centeredScale(from, on: layer)
        animation.toValue = RelayLayerMotion.centeredScale(to, on: layer)
        animation.duration = duration
        animation.timingFunction = timing
        animation.fillMode = .forwards
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .both
        }
        animation.isRemovedOnCompletion = false
        contentContainerView.layer?.add(animation, forKey: "boardRevealContentScale")
        setContentScale(to)
    }

    /// Blurs the hosted Workspace only while it scales; the filter is
    /// removed once the content settles so the resting surface renders
    /// without an offscreen pass.
    private func animateContentBlur(
        from: CGFloat,
        to: CGFloat,
        duration: CFTimeInterval,
        timing: CAMediaTimingFunction,
        delay: CFTimeInterval = 0
    ) -> Int {
        contentBlurGeneration += 1
        guard !reduceMotion else { return contentBlurGeneration }
        RelayLayerMotion.prepare(contentContainerView)
        guard let layer = contentContainerView.layer else { return contentBlurGeneration }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(to, forKeyPath: Self.contentBlurKeyPath)
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: Self.contentBlurKeyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
        }
        layer.add(animation, forKey: Self.contentBlurAnimationKey)
        return contentBlurGeneration
    }

    private func removeContentBlur(ifCurrent generation: Int) {
        guard generation == contentBlurGeneration,
              let layer = contentContainerView.layer else { return }
        layer.removeAnimation(forKey: Self.contentBlurAnimationKey)
        layer.filters = layer.filters?.filter {
            ($0 as? CIFilter)?.name != RelayLayerMotion.blurFilterName
        }
    }

    /// Scale and blur drop out under Reduce Motion; the fade remains.
    private var hiddenContentScale: CGFloat {
        RelayMotion.Style.surface.scale(hidden: true, reduceMotion: reduceMotion)
    }

    private var hiddenContentBlurRadius: CGFloat {
        reduceMotion ? 0 : RelayMotion.Style.surface.blurRadius
    }

    private static let revealTiming = RelayMotion.enterCurve.mediaTimingFunction
    private static let hideTiming = RelayMotion.exitCurve.mediaTimingFunction
    private static let contentBlurKeyPath = "filters.\(RelayLayerMotion.blurFilterName).inputRadius"
    private static let contentBlurAnimationKey = "boardRevealContentBlur"
}

/// Clips with the layer's bounds rather than a mask, since a mask does not
/// reliably clip the behind-window blur of the Workspace's glass panels.
private final class BoardRevealContentClipView: NSView {
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        // The view is flipped, so the layer's max-Y corners are the bottom.
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    required init?(coder: NSCoder) {
        nil
    }
}

private final class BoardRevealGlassTintView: NSView {
    var solidAlpha: CGFloat = 1
    var footAlpha: CGFloat = 1

    override var isFlipped: Bool { true }

    /// Figma's shell: black, solid down to 9.6% of the height and fading to
    /// the foot.
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(
            starting: NSColor(calibratedWhite: 0, alpha: solidAlpha),
            ending: NSColor(calibratedWhite: 0, alpha: footAlpha)
        )?.draw(
            from: NSPoint(x: 0, y: bounds.height * 0.096),
            to: NSPoint(x: 0, y: bounds.height),
            options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private final class BoardRevealSurfaceView: NSView {
    private var plan: BoardRevealTransitionPlan
    private let surfaceMaskLayer = CAShapeLayer()
    /// The board's glass shell, so the loader sits on what the loaded
    /// Workspace sits on: the blurred desktop under a black that thins to
    /// 75% at the foot. All of it scales
    /// with how far the surface has opened, so the notch pill stays black.
    private let glassBackdropView = ShellGlassEffectView()
    /// Holds the tint in a view of its own, above the blur: bare
    /// sublayers of this view end up underneath a subview's layer.
    private let glassTintView = BoardRevealGlassTintView()
    private var loadingView: SkeletonLoaderView?
    private(set) var surfaceFrame: CGRect
    /// Reports the surface's frame whenever it changes, and whether it is
    /// animating.
    var onSurfaceChange: ((CGRect, Bool) -> Void)?
    private var loading = false
    private var loadingVisible = false
    private var loadingExitEndsAt: CFTimeInterval = 0
    private var animationTimer: Timer?
    private var animationCompletion: (() -> Void)?

    override var isFlipped: Bool { true }

    /// How long the loader still needs to finish leaving.
    var loadingExitRemaining: TimeInterval {
        max(0, loadingExitEndsAt - CACurrentMediaTime())
    }

    init(frame: NSRect, plan: BoardRevealTransitionPlan) {
        self.plan = plan
        self.surfaceFrame = plan.compactFrame
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        surfaceMaskLayer.fillColor = NSColor.black.cgColor
        surfaceMaskLayer.actions = [
            "bounds": NSNull(),
            "path": NSNull(),
            "position": NSNull(),
        ]
        layer?.mask = surfaceMaskLayer
        glassBackdropView.material = .hudWindow
        glassBackdropView.blendingMode = .behindWindow
        glassBackdropView.state = .active
        glassBackdropView.appearance = NSAppearance(named: .darkAqua)
        glassBackdropView.isHidden = true
        glassBackdropView.maskImage = Self.bottomRoundedMask(
            radius: BoardRevealTransitionPlanner.expandedSurfaceCornerRadius
        )
        addSubview(glassBackdropView)
        glassTintView.isHidden = true
        addSubview(glassTintView)
        updateSurfaceMask()
        updateLoadingIndicator(animated: false)
    }

    required init?(coder: NSCoder) {
        nil
    }

    /// Whether the surface hangs below the notch strip: opening, open, or
    /// lifting on its way closed.
    var isTallerThanNotchStrip: Bool {
        surfaceFrame.height > plan.fullWidthFrame.height + 0.5
    }

    var isCompact: Bool {
        animationTimer == nil && surfaceFrame == plan.compactFrame
    }

    /// RR-564: a detached Workspace's surface covers the whole window.
    var fillsBounds = false {
        didSet {
            guard fillsBounds != oldValue else { return }
            if animationTimer == nil {
                surfaceFrame = fillsBounds ? bounds : plan.expandedFrame
            }
            updateSurfaceMask()
            layoutLoadingView()
            needsDisplay = true
        }
    }

    func updatePlan(_ plan: BoardRevealTransitionPlan) {
        self.plan = plan
        showExpanded()
    }

    deinit {
        cancelAnimation()
    }

    override func layout() {
        super.layout()
        if fillsBounds, animationTimer == nil, surfaceFrame != bounds {
            surfaceFrame = bounds
            needsDisplay = true
        }
        updateSurfaceMask()
        layoutLoadingView()
        updateLoadingIndicator(animated: true)
    }

    func showExpanded() {
        cancelAnimation()
        surfaceFrame = fillsBounds ? bounds : plan.expandedFrame
        updateSurfaceMask()
        updateLoadingIndicator(animated: false)
        needsDisplay = true
    }

    func showCompact() {
        cancelAnimation()
        surfaceFrame = plan.compactFrame
        updateSurfaceMask()
        updateLoadingIndicator(animated: false)
        needsDisplay = true
    }

    func setLoading(_ loading: Bool) {
        guard self.loading != loading else { return }
        self.loading = loading
        updateLoadingIndicator(animated: true)
    }

    func animateToFullWidth(
        stage: WorkspaceMotionStage,
        firstMotion: (() -> Void)? = nil,
        completion: @escaping () -> Void
    ) {
        animate(to: plan.fullWidthFrame, stage: stage, firstMotion: firstMotion, completion: completion)
    }

    func animateToExpanded(
        stage: WorkspaceMotionStage,
        firstMotion: (() -> Void)? = nil,
        completion: @escaping () -> Void
    ) {
        animate(to: plan.expandedFrame, stage: stage, firstMotion: firstMotion, completion: completion)
    }

    func animateToCompact(
        stage: WorkspaceMotionStage,
        firstMotion: (() -> Void)? = nil,
        completion: @escaping () -> Void
    ) {
        animate(to: plan.compactFrame, stage: stage, firstMotion: firstMotion, completion: completion)
    }

    func cancelAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        animationCompletion = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        NSColor(calibratedWhite: 0, alpha: Self.surfaceBlackAlpha).setFill()
        surfacePath(in: surfaceFrame).fill()
    }

    private func animate(
        to targetFrame: CGRect,
        stage: WorkspaceMotionStage,
        firstMotion: (() -> Void)? = nil,
        completion: @escaping () -> Void
    ) {
        cancelAnimation()

        let startFrame = surfaceFrame
        let startTime = CACurrentMediaTime()
        var reportedFirstMotion = false
        animationCompletion = completion

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            let elapsed = CACurrentMediaTime() - startTime
            let rawProgress = stage.duration > 0 ? max(0, min(1, elapsed / stage.duration)) : 1
            let progress = stage.progress(CGFloat(rawProgress))
            self.surfaceFrame = Self.interpolate(from: startFrame, to: targetFrame, progress: progress)
            self.updateSurfaceMask()
            self.updateLoadingIndicator(animated: true)
            self.needsDisplay = true
            if !reportedFirstMotion {
                reportedFirstMotion = true
                firstMotion?()
            }

            if rawProgress >= 1 {
                timer.invalidate()
                self.animationTimer = nil
                self.surfaceFrame = targetFrame
                self.updateSurfaceMask()
                self.updateLoadingIndicator(animated: true)
                self.needsDisplay = true
                let completion = self.animationCompletion
                self.animationCompletion = nil
                completion?()
            }
        }

        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    /// Shows the update-check loader across the expanded surface, below the
    /// notch strip, once the surface has room for it. Its dots disintegrate
    /// in and out, and it leaves the view hierarchy once it has gone so its
    /// animation stops.
    private func updateLoadingIndicator(animated: Bool) {
        let visible = loading && surfaceFrame.height > plan.fullWidthFrame.height + 40
        guard visible != loadingVisible else { return }
        loadingVisible = visible
        let duration = animated && window != nil
            ? (visible ? DotPresence.enterDuration : DotPresence.exitDuration)
            : 0
        if visible {
            loadingExitEndsAt = 0
            let view = loadingView ?? makeLoadingView()
            view.isHidden = false
            view.animatePresence(to: 1, duration: duration)
        } else if let view = loadingView {
            loadingExitEndsAt = CACurrentMediaTime() + duration
            view.animatePresence(to: 0, duration: duration) { [weak self, weak view] in
                guard let self, !self.loadingVisible, let view, self.loadingView === view else { return }
                view.removeFromSuperview()
                self.loadingView = nil
            }
        }
    }

    private func makeLoadingView() -> SkeletonLoaderView {
        let notchStrip = plan.fullWidthFrame.height
        let view = SkeletonLoaderView(
            layout: .board(columnTop: BoardSurfaceLayout.columnTopPadding - notchStrip),
            label: BoardUpdateStatus.workingLabel
        )
        view.frame = loadingFrame
        view.isHidden = true
        view.setPresence(0)
        addSubview(view)
        loadingView = view
        return view
    }

    private var loadingFrame: CGRect {
        let notchStrip = plan.fullWidthFrame.height
        let surface = fillsBounds ? bounds : plan.expandedFrame
        return CGRect(
            x: surface.minX,
            y: surface.minY + notchStrip,
            width: surface.width,
            height: max(0, surface.height - notchStrip)
        )
    }

    private func layoutLoadingView() {
        guard let loadingView, loadingView.frame != loadingFrame else { return }
        loadingView.frame = loadingFrame
    }

    private func surfacePath(in rect: CGRect) -> NSBezierPath {
        if let compactPath = compactNotchCutoutPath(in: rect) {
            return compactPath
        }
        return bottomRoundedPath(in: rect)
    }

    private func updateSurfaceMask() {
        surfaceMaskLayer.frame = bounds
        surfaceMaskLayer.path = surfacePath(in: surfaceFrame).cgPath
        updateGlass()
        onSurfaceChange?(surfaceFrame, animationTimer != nil)
    }

    private func updateGlass() {
        let travel = plan.expandedFrame.height - plan.fullWidthFrame.height
        let opened = fillsBounds ? 1 : travel > 0
            ? max(0, min(1, (surfaceFrame.height - plan.fullWidthFrame.height) / travel))
            : 0
        let solid = Self.surfaceBlackAlpha
        let foot = solid - (solid - BoardDarkSurfaceStyle.actionOpacity) * opened
        glassBackdropView.isHidden = opened == 0
        glassBackdropView.frame = surfaceFrame
        glassTintView.isHidden = opened == 0
        // The tint covers the window and is drawn on the CPU: it is redrawn
        // only when it changes, not on every layout of the window (user,
        // 2026-12-20: switching Workspace and Agents lagged).
        guard glassTintView.frame != surfaceFrame || glassTintView.solidAlpha != solid
                || glassTintView.footAlpha != foot else { return }
        glassTintView.frame = surfaceFrame
        glassTintView.solidAlpha = solid
        glassTintView.footAlpha = foot
        glassTintView.needsDisplay = true
    }

    private static let surfaceBlackAlpha: CGFloat = 0.985

    /// A stretchable mask that rounds the blur's bottom corners; a layer
    /// mask alone does not reliably clip a behind-window blur.
    private static func bottomRoundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    private func compactNotchCutoutPath(in rect: CGRect) -> NSBezierPath? {
        guard plan.compactNotchSpacerWidth > 0,
              rect.height <= plan.compactFrame.height + 0.5,
              rect.width <= plan.compactFrame.width + NotchStatusPlacementPlanner.glyphSize.height else {
            return nil
        }
        let topContact = NotchStatusSurfaceShape.topContact(
            activityLabelWidth: 0,
            leadingSpacerWidth: plan.compactLeadingSpacerWidth,
            notchSpacerWidth: plan.compactNotchSpacerWidth,
            boundsWidth: rect.width,
            boundsHeight: rect.height
        )
        guard let topContact else { return nil }
        return NotchStatusSurfaceShape.compactNotchCutoutPath(in: rect, topContact: topContact)
    }

    private func bottomRoundedPath(in rect: CGRect) -> NSBezierPath {
        let radius = BoardRevealTransitionPlanner.bottomCornerRadius(for: rect)
        let control = radius * 0.5522847498307936
        let path = NSBezierPath()

        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - radius))
        path.curve(
            to: NSPoint(x: rect.maxX - radius, y: rect.maxY),
            controlPoint1: NSPoint(x: rect.maxX, y: rect.maxY - radius + control),
            controlPoint2: NSPoint(x: rect.maxX - radius + control, y: rect.maxY)
        )
        path.line(to: NSPoint(x: rect.minX + radius, y: rect.maxY))
        path.curve(
            to: NSPoint(x: rect.minX, y: rect.maxY - radius),
            controlPoint1: NSPoint(x: rect.minX + radius - control, y: rect.maxY),
            controlPoint2: NSPoint(x: rect.minX, y: rect.maxY - radius + control)
        )
        path.close()
        return path
    }

    private static func interpolate(from start: CGRect, to end: CGRect, progress: CGFloat) -> CGRect {
        CGRect(
            x: start.minX + (end.minX - start.minX) * progress,
            y: start.minY + (end.minY - start.minY) * progress,
            width: start.width + (end.width - start.width) * progress,
            height: start.height + (end.height - start.height) * progress
        )
    }

}

/// A scalar that eases toward its target on the caller's display timer.
struct BoardRevealEasedValue {
    private(set) var value: CGFloat
    private(set) var target: CGFloat
    private var startValue: CGFloat
    private var startTime: CFTimeInterval?
    let duration: TimeInterval
    let curve: RelayMotion.Curve

    init(_ value: CGFloat, duration: TimeInterval, curve: RelayMotion.Curve) {
        self.value = value
        self.target = value
        self.startValue = value
        self.duration = duration
        self.curve = curve
    }

    var isAnimating: Bool { startTime != nil }

    mutating func set(_ newTarget: CGFloat, animated: Bool, now: CFTimeInterval) {
        guard newTarget != target else { return }
        target = newTarget
        if animated, duration > 0 {
            startValue = value
            startTime = now
        } else {
            value = newTarget
            startTime = nil
        }
    }

    mutating func advance(to now: CFTimeInterval) {
        guard let startTime else { return }
        let fraction = CGFloat((now - startTime) / duration)
        guard fraction < 1 else {
            value = target
            self.startTime = nil
            return
        }
        value = startValue + (target - startValue) * curve.progress(fraction)
    }
}

private final class BoardRevealGlyphView: NSView {
    private var plan: BoardRevealTransitionPlan
    private var loading = false
    private var glyphHovered = false
    // Crossfades the resting glyph with the animated working glyph so a
    // loading or update-check change never snaps.
    private var activity = BoardRevealEasedValue(
        0,
        duration: RelayMotion.changeDuration,
        curve: RelayMotion.changeCurve
    )
    private var hover = BoardRevealEasedValue(
        0,
        duration: RelayMotion.hoverDuration,
        curve: RelayMotion.changeCurve
    )
    private var trackingArea: NSTrackingArea?
    private var animationTimer: Timer?

    override var isFlipped: Bool { true }

    init(frame: NSRect, plan: BoardRevealTransitionPlan) {
        self.plan = plan
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        animationTimer?.invalidate()
    }

    func setLoading(_ loading: Bool) {
        guard self.loading != loading else { return }
        self.loading = loading
        activity.set(
            loading ? 1 : 0,
            animated: window != nil && !Self.reduceMotion,
            now: CACurrentMediaTime()
        )
        updateAnimationTimer()
        needsDisplay = true
    }

    func updatePlan(_ plan: BoardRevealTransitionPlan) {
        self.plan = plan
        updateTrackingAreas()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && currentGlyphFrame().contains(point) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }

        let area = NSTrackingArea(
            rect: currentGlyphFrame(),
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        refreshHoverFromMouseLocation()
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        setHovered(false)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshHoverFromMouseLocation()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let glyphFrame = currentGlyphFrame()
        let artworkSize = NotchStatusGlyph.artworkSize
        let dotOrigin = CGPoint(
            x: glyphFrame.minX + (glyphFrame.width - artworkSize.width) / 2,
            y: glyphFrame.minY + (glyphFrame.height - artworkSize.height) / 2
        )
        let time = CACurrentMediaTime()

        if hover.value > 0 {
            NSColor(calibratedWhite: 0.85, alpha: 0.25 * hover.value).setFill()
            NSBezierPath(
                ovalIn: NSRect(x: dotOrigin.x + 2, y: dotOrigin.y + 2, width: 20, height: 20)
            ).fill()
        }

        // Under Reduce Motion the working glyph is drawn at rest, exactly
        // like the idle glyph, so only the resting pass is needed.
        let workingWeight = Self.reduceMotion ? 0 : activity.value
        if workingWeight < 1 {
            drawDots(status: .notWorking, animated: false, alpha: 1 - workingWeight, origin: dotOrigin, time: time)
        }
        if workingWeight > 0 {
            drawDots(status: .working, animated: true, alpha: workingWeight, origin: dotOrigin, time: time)
        }
    }

    private func drawDots(
        status: NotchSessionStatus,
        animated: Bool,
        alpha: CGFloat,
        origin dotOrigin: CGPoint,
        time: CFTimeInterval
    ) {
        let motionPhase = animated ? NotchStatusGlyphMotion.phase(at: time) : 0
        for (index, dot) in status.glyph.dots.enumerated() {
            let shimmer = animated
                ? 0.72 + 0.28 * ((Darwin.sin(time * 5.2 + Double(index) * 0.62) + 1) / 2)
                : 1
            let center = animated
                ? NotchStatusGlyphMotion.transformedCenter(for: dot, status: status, phase: motionPhase)
                : CGPoint(x: dot.x, y: dot.y)
            let rect = NSRect(
                x: dotOrigin.x + center.x - dot.diameter / 2,
                y: dotOrigin.y + center.y - dot.diameter / 2,
                width: dot.diameter,
                height: dot.diameter
            )
            dot.color.boardRevealNSColor.withAlphaComponent(dot.opacity * shimmer * alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    private func updateAnimationTimer() {
        let needsFrames = (loading && !Self.reduceMotion) || activity.isAnimating || hover.isAnimating
        if needsFrames {
            guard animationTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.advanceFrame()
            }
            RunLoop.main.add(timer, forMode: .common)
            animationTimer = timer
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
        }
    }

    private func advanceFrame() {
        let now = CACurrentMediaTime()
        activity.advance(to: now)
        hover.advance(to: now)
        needsDisplay = true
        if !activity.isAnimating, !hover.isAnimating {
            updateAnimationTimer()
        }
    }

    private static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func updateHover(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        setHovered(currentGlyphFrame().contains(point))
    }

    private func refreshHoverFromMouseLocation() {
        guard let window else {
            setHovered(false)
            return
        }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = convert(windowPoint, from: nil)
        setHovered(currentGlyphFrame().contains(point))
    }

    private func setHovered(_ hovered: Bool) {
        guard glyphHovered != hovered else { return }
        glyphHovered = hovered
        hover.set(hovered ? 1 : 0, animated: window != nil, now: CACurrentMediaTime())
        updateAnimationTimer()
        needsDisplay = true
    }

    private func currentGlyphFrame() -> NSRect {
        NSRect(
            x: plan.glyphFrame.minX,
            y: plan.glyphFrame.minY,
            width: plan.glyphFrame.width,
            height: plan.glyphFrame.height
        )
    }
}

private extension NotchStatusDotColor {
    var boardRevealNSColor: NSColor {
        switch self {
        case .white:
            return .white
        case .orange:
            return NSColor(calibratedRed: 0.949, green: 0.439, blue: 0.047, alpha: 1)
        case .blue:
            return NSColor(calibratedRed: 0.169, green: 0.067, blue: 0.910, alpha: 1)
        }
    }
}
