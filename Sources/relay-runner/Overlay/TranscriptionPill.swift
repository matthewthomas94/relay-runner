import AppKit
import CoreImage

/// Bottom-center pill showing state info, live transcription, or message preview.
/// Dark solid surface matching the board overlay styling.
///
/// Animation contract:
///   - Entrance: expand in place + blur to sharp + opacity fade
///   - Exit: contract in place + blur + opacity fade
///   - State transitions (while visible): blur out → update content → blur in
///   - Content updates within same state: smooth in-place resize
final class TranscriptionPill: NSView {
    enum MotionStyle {
        static let exitBlurRadius = RelayMotion.Style.surface.blurRadius
        static let entranceBlurRadius = exitBlurRadius
        static let visibilityDuration = RelayMotion.changeDuration
    }

    enum DarkSurfaceStyle {
        static let pillFill = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        static let border = NSColor(
            srgbRed: 17 / 255,
            green: 22 / 255,
            blue: 29 / 255,
            alpha: 1
        )
        static let shadowOpacity: Float = 0.08
        static let shadowRadius: CGFloat = 4
    }

    enum Theme {
        case stt
        case tts
    }

    // Unused — kept for API compat; particles render behind the pill unmasked
    var onFrameChanged: ((CGRect) -> Void)?

    private let surfaceContainerView = NSView()
    private let fillLayer = CALayer()
    private let borderLayer = CAShapeLayer()

    private let titleLabel: NSTextField
    private let bodyLabel: NSTextField
    /// Clips bodyLabel to maxBodyHeight so long TTS responses don't grow the
    /// pill into a wall of text. When the label exceeds the container, the
    /// label is animated upward inside the container (teleprompter-style).
    /// Flipped, so the label hangs from the container's top: while the pill
    /// grows, the top line rides up with the title and the new line appears
    /// at the bottom, instead of the top line being clipped and revealed.
    private let bodyContainer = TopAnchoredView()
    /// Fades the clipped body edges so overflowing text dissolves instead
    /// of ending on a hard line.
    private let bodyFadeMask = CAGradientLayer()
    private var bodyEdgeFade: (top: Bool, bottom: Bool) = (false, false)
    /// Cards that peek above the reply, one per reply queued behind it in the
    /// speech queue, nearest first.
    /// Notification-style, but cascading from the top. RR-464: up to three.
    private let stackCards: [NSView] = (0..<TranscriptionPill.maxStackCards).map { _ in NSView() }
    /// Cards shown: the queued count clamped to `maxStackCards`.
    private(set) var stackDepth = 0
    /// Every reply queued behind the current one, for the count badge.
    private(set) var queuedReplyCount = 0
    private var cardSize: NSSize = .zero

    private let maxWidth: CGFloat = 460
    /// Cap for the visible body region. Around 4 lines at 14pt — matches the
    /// natural footprint of the legacy 200-char preview, so the pill stays
    /// unobtrusive even for long responses. Anything taller scrolls.
    private let maxBodyHeight: CGFloat = 96
    private let pillPadH: CGFloat = 24
    private let pillPadV: CGFloat = 18
    private let textGap: CGFloat = 12
    private let cr: CGFloat = 16
    private let bottomOffset: CGFloat = 56
    /// Height of the body edge fade band.
    static let bodyFadeHeight: CGFloat = 22
    /// How far each stacked card peeks above the one in front of it.
    static let stackPeek: CGFloat = 8
    static let maxStackCards = 3
    /// Horizontal inset of each stacked card, per side, nearest first.
    static let stackInsets: [CGFloat] = [14, 28, 42]
    static let stackAlphas: [CGFloat] = [0.85, 0.6, 0.4]

    private let textColor = NSColor(red: 226 / 255, green: 232 / 255, blue: 240 / 255, alpha: 1)

    private var isCompact = true
    private var isTransitioning = false
    /// RR-622: the running transition has passed its swap at peak blur and
    /// is resizing to its target.
    private var transitionLayoutApplied = false
    private var currentTheme: Theme?

    /// Latest pill size requested via `transitionContent`. The deferred
    /// callback reads these instead of its captured arguments so that a
    /// rapid follow-up `showCompact` (e.g. .sent → .processing within one
    /// 30fps tick) doesn't get clobbered by the original size animating
    /// back in at peak blur.
    private var pendingTransitionWidth: CGFloat?
    private var pendingTransitionHeight: CGFloat?
    /// Invalidates a hide completion when newer pill content is presented.
    private var visibilityGeneration: UInt = 0
    private var contentTransitionGeneration: UInt = 0
    private var sharedDeparture: CGFloat?
    private var sharedReduceMotion = false
    /// True while the finished reply's card has left and the stack waits
    /// for the next queued reply to come forward.
    private(set) var isFrontCardDismissed = false

    /// When the teleprompter's reading pause ends and the scroll begins.
    /// The scroll itself is a Core Animation animation on the label, so it
    /// runs at the display's rate however busy the main thread is (user,
    /// 2026-12-20: the text shook while it scrolled).
    private var bodyScrollStartsAt: CFTimeInterval?
    /// Body text the active scroll is animating through. When showFull is
    /// re-invoked with the same body (e.g. messageWaiting → speaking flips
    /// the title but keeps the preview), we keep the existing scroll going
    /// instead of snapping back to the top.
    private var scrolledBodyText: String?
    /// True once the user has manually scrolled the body. Auto-teleprompter
    /// is cancelled and not restarted while this body text is displayed.
    /// Reset to false when the body text changes (new message).
    private var manualScrollEngaged = false
    /// Invalidates a teleprompter start that is still inside its initial
    /// reading pause. A Timer alone cannot cancel that pending asyncAfter.
    private var bodyScrollGeneration: UInt = 0

    // Spring-damped timing for Apple-like feel
    private let springTiming = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
    private let entranceDuration = MotionStyle.visibilityDuration
    private let exitDuration = MotionStyle.visibilityDuration
    private let transitionBlurDuration: CFTimeInterval = 0.12 * RelayMotion.durationScale
    private let transitionUnblurDuration: CFTimeInterval = 0.4 * RelayMotion.durationScale

    override init(frame: NSRect) {
        titleLabel = NSTextField(labelWithString: "")
        bodyLabel = NSTextField(labelWithString: "")

        super.init(frame: frame)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        alphaValue = 0

        // Subtle Figma L1-style shadow on root layer.
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        layer?.shadowRadius = DarkSurfaceStyle.shadowRadius
        layer?.shadowOpacity = 0

        // Blur filter for entrance/exit transitions
        let motionBlur = CIFilter(name: "CIGaussianBlur")!
        motionBlur.name = "motionBlur"
        motionBlur.setValue(0, forKey: kCIInputRadiusKey)
        layer?.filters = [motionBlur]

        for card in stackCards.reversed() {
            card.wantsLayer = true
            card.layerUsesCoreImageFilters = true
            card.layer?.cornerRadius = cr
            card.layer?.masksToBounds = true
            card.layer?.backgroundColor = DarkSurfaceStyle.pillFill.cgColor
            card.layer?.borderColor = DarkSurfaceStyle.border.cgColor
            card.layer?.borderWidth = 1
            if let blur = CIFilter(name: "CIGaussianBlur") {
                blur.name = "stackBlur"
                blur.setValue(0, forKey: kCIInputRadiusKey)
                card.layer?.filters = [blur]
            }
            card.alphaValue = 0
            card.isHidden = true
            addSubview(card)
        }

        surfaceContainerView.wantsLayer = true
        surfaceContainerView.layer?.cornerRadius = cr
        surfaceContainerView.layer?.masksToBounds = true
        addSubview(surfaceContainerView)

        fillLayer.backgroundColor = DarkSurfaceStyle.pillFill.cgColor
        surfaceContainerView.layer?.addSublayer(fillLayer)

        borderLayer.fillColor = nil
        borderLayer.strokeColor = DarkSurfaceStyle.border.cgColor
        borderLayer.lineWidth = 1.0
        surfaceContainerView.layer?.addSublayer(borderLayer)

        // Title label
        titleLabel.font = AppTypography.appKitFont(.pillTitle)
        titleLabel.textColor = textColor
        titleLabel.maximumNumberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = .center
        addSubview(titleLabel)

        // Body container — clips bodyLabel to maxBodyHeight so overflowing
        // text scrolls inside the visible window instead of resizing the pill.
        bodyContainer.wantsLayer = true
        bodyContainer.layer?.masksToBounds = true
        bodyFadeMask.colors = Self.bodyFadeColors(top: false, bottom: false)
        bodyContainer.layer?.mask = bodyFadeMask
        bodyContainer.isHidden = true
        bodyContainer.alphaValue = 0
        addSubview(bodyContainer)

        // Body label — sized to full content height even when overflowing
        // bodyContainer; the container does the clipping.
        bodyLabel.font = AppTypography.appKitFont(.pillBody)
        bodyLabel.textColor = textColor
        bodyLabel.maximumNumberOfLines = 0
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.alignment = .left
        bodyLabel.cell?.truncatesLastVisibleLine = false
        bodyContainer.addSubview(bodyLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Public API

    func showCompact(title: String, theme: Theme, animated: Bool = true) {
        let animated = animated && !sharedReduceMotion && (sharedDeparture == nil || sharedDeparture == 0)
        visibilityGeneration &+= 1
        let wasVisible = alphaValue > 0.01
        let wasCompact = isCompact
        let themeChanged = currentTheme.map { type(of: $0) != type(of: theme) } ?? true
        let returning = isFrontCardDismissed

        applyTypography()
        applyTheme(theme)
        let swapsTitleInPlace = wasVisible && animated && wasCompact && !themeChanged && !returning
        setText(title, on: titleLabel, crossfade: swapsTitleInPlace)
        titleLabel.alignment = .center
        isCompact = true

        titleLabel.sizeToFit()
        let titleSize = titleLabel.frame.size
        let pillWidth = ceil(titleSize.width) + pillPadH * 2 + 8  // 8px buffer prevents truncation
        let pillHeight = ceil(titleSize.height) + pillPadV * 2

        if wasVisible && returning {
            applyLayout(width: pillWidth, height: pillHeight, animated: animated)
            showFrontCard(animated: animated)
        } else if wasVisible && animated && (!wasCompact || themeChanged) {
            // State-to-state transition: blur out → update → blur in
            transitionContent(width: pillWidth, height: pillHeight)
        } else if wasVisible {
            // Same-state update: smooth resize
            applyLayout(width: pillWidth, height: pillHeight, animated: animated)
        } else {
            showFrontCard(animated: false)
            // Fresh entrance
            applyLayout(width: pillWidth, height: pillHeight, animated: false)
            animateEntrance(animated: animated)
        }
    }

    func showFull(title: String,
                  body: String,
                  theme: Theme,
                  animated: Bool = true,
                  suppressShadow: Bool = false) {
        let animated = animated && !sharedReduceMotion && (sharedDeparture == nil || sharedDeparture == 0)
        visibilityGeneration &+= 1
        let wasVisible = alphaValue > 0.01
        let wasCompact = isCompact
        let returning = isFrontCardDismissed

        applyTypography()
        applyTheme(theme)
        if suppressShadow {
            layer?.shadowOpacity = 0
        }
        // Full → full updates keep the surface and swap the copy in place.
        // Streaming text (live transcription, a growing preview) updates
        // directly; only a different response crossfades.
        let swapsInPlace = wasVisible && animated && !wasCompact && !returning
        let bodyContinues = body.hasPrefix(bodyLabel.stringValue)
        setText(title, on: titleLabel, crossfade: swapsInPlace)
        titleLabel.alignment = .left
        // New body text means a fresh message — drop any manual-scroll override
        // so the next layout starts from the top with the auto-teleprompter
        // (or pin-to-bottom for STT). Same body across state transitions
        // (messageWaiting → speaking) keeps the user's manual position.
        // A streaming preview that only grows is the same message.
        if !bodyContinues {
            manualScrollEngaged = false
        }
        setText(body, on: bodyLabel, crossfade: swapsInPlace && !themeMatches(.stt) && !bodyContinues)
        isCompact = false

        let contentWidth = maxWidth - pillPadH * 2
        let titleSize = titleLabel.sizeThatFits(NSSize(width: contentWidth, height: .greatestFiniteMagnitude))
        let bodySize = bodyLabel.sizeThatFits(NSSize(width: contentWidth, height: .greatestFiniteMagnitude))
        // Cap body region — long responses scroll inside the container.
        let bodyVisibleHeight = min(bodySize.height, maxBodyHeight)
        let pillHeight = pillPadV + titleSize.height + textGap + bodyVisibleHeight + pillPadV

        if wasVisible && returning {
            // The next queued reply comes forward into the card that left.
            bodyContainer.isHidden = false
            applyLayout(width: maxWidth, height: pillHeight, animated: animated)
            showFrontCard(animated: animated)
        } else if wasVisible && animated && wasCompact {
            // Compact → Full transition: blur out → update → blur in
            transitionContent(width: maxWidth, height: pillHeight)
        } else if wasVisible {
            // Same-state content update: smooth resize
            applyLayout(width: maxWidth, height: pillHeight, animated: animated)
            if bodyContainer.isHidden {
                bodyContainer.isHidden = false
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25 * RelayMotion.durationScale
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bodyContainer.animator().alphaValue = 1
            }
        } else {
            // Fresh entrance
            showFrontCard(animated: false)
            bodyContainer.isHidden = false
            bodyContainer.alphaValue = 1
            applyLayout(width: maxWidth, height: pillHeight, animated: false)
            animateEntrance(animated: animated)
        }
    }

    func hide(animated: Bool = true) {
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        cancelBodyScroll()
        cancelContentTransition()
        // The shared clock keeps the current content alive until both
        // surfaces have left. Stopping the controller can still hide at once.
        if sharedDeparture != nil, animated { return }
        guard alphaValue > 0.01 else { return }

        if animated {
            RelayLayerMotion.animateOut(self, style: .surface, duration: exitDuration, hidesWhenDone: false) { [weak self] in
                guard let self, self.visibilityGeneration == generation else { return }
                self.resetBlurFilter()
                self.bodyContainer.isHidden = true
                self.bodyContainer.alphaValue = 0
            }
        } else {
            alphaValue = 0
            showFrontCard(animated: false)
            bodyContainer.isHidden = true
            bodyContainer.alphaValue = 0
        }
    }

    // MARK: - Reply queue

    private var frontCardViews: [NSView] { [surfaceContainerView, titleLabel, bodyContainer] }
    /// The finished reply contracts out while the queued cards stay visible.
    func dismissFrontCard() {
        guard alphaValue > 0.01, !isFrontCardDismissed else { return }
        isFrontCardDismissed = true
        visibilityGeneration &+= 1
        cancelBodyScroll()
        cancelContentTransition()
        for view in frontCardViews {
            RelayLayerMotion.animateOut(view, duration: sharedReduceMotion ? 0 : exitDuration, hidesWhenDone: false)
        }
    }

    private func showFrontCard(animated: Bool) {
        guard isFrontCardDismissed else { return }
        isFrontCardDismissed = false
        for view in frontCardViews {
            if view === bodyContainer, isCompact {
                RelayLayerMotion.animateIn(view, duration: 0)
                view.alphaValue = 0
                continue
            }
            RelayLayerMotion.animateIn(view, duration: animated ? entranceDuration : 0)
        }
    }

    /// Replaces a label's copy, scaling it through a blur
    /// when the pill is already on screen.
    private func setText(_ text: String, on label: NSTextField, crossfade: Bool) {
        guard label.stringValue != text else { return }
        guard crossfade, !label.stringValue.isEmpty else {
            label.stringValue = text
            return
        }
        RelayLayerMotion.crossfade(label, style: .text) {
            label.stringValue = text
        }
    }

    // MARK: - Animation: Entrance

    private func animateEntrance(animated: Bool) {
        guard sharedDeparture == nil else { return }
        guard animated else {
            RelayLayerMotion.animateIn(self, style: .surface, duration: 0)
            return
        }

        RelayLayerMotion.animateIn(self, style: .surface, duration: entranceDuration)
    }

    /// The screen pill and particles consume the same frame of the handoff.
    /// Content layout can change without starting another visibility animation.
    func setPresentation(departure: CGFloat, blurRadius: CGFloat, reduceMotion: Bool) {
        let previousDeparture = sharedDeparture
        let previousReduceMotion = sharedReduceMotion
        sharedDeparture = departure
        sharedReduceMotion = reduceMotion
        guard previousDeparture != departure || previousReduceMotion != reduceMotion else { return }
        if departure > 0 || reduceMotion {
            cancelContentTransition()
            layer?.removeAllAnimations()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrameOrigin(NSPoint(
            x: ((superview?.bounds.width ?? frame.width) - frame.width) / 2,
            y: bottomOffset
        ))
        alphaValue = 1 - departure
        applyPresentationScale()
        resetBlurFilter()
        layer?.setValue(reduceMotion ? 0 : blurRadius, forKeyPath: "filters.motionBlur.inputRadius")
        CATransaction.commit()
        if departure == 1 {
            cancelBodyScroll()
            showFrontCard(animated: false)
        }
    }

    private func applyPresentationScale() {
        guard let departure = sharedDeparture, let layer else { return }
        let scale = sharedReduceMotion ? 1 : 1 - (1 - RelayMotion.Style.surface.hiddenScale) * departure
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = RelayLayerMotion.centeredScale(scale, on: layer)
        CATransaction.commit()
    }

    private func cancelContentTransition() {
        contentTransitionGeneration &+= 1
        isTransitioning = false
        transitionLayoutApplied = false
        pendingTransitionWidth = nil
        pendingTransitionHeight = nil
    }

    // MARK: - Animation: State-to-state transition

    /// Blur out current content, apply layout changes, blur back in.
    /// Content changes are masked by the peak blur so the user never
    /// sees an abrupt visual switch.
    private func transitionContent(width: CGFloat, height: CGFloat) {
        // Always record the latest target so the deferred callback resizes
        // to the most recent showCompact/showFull, not the one that kicked
        // off the blur.
        pendingTransitionWidth = width
        pendingTransitionHeight = height

        guard !isTransitioning else {
            // RR-622: a second state change mid-transition (a short utterance
            // does this) used to set the new size at once. Before the swap at
            // peak blur the recorded target is enough, since the swap resizes
            // to it; after the swap the pill is already resizing, so it
            // carries on to the new size from the one it has reached.
            if transitionLayoutApplied {
                applyLayout(width: width, height: height, animated: true, duration: transitionUnblurDuration)
            }
            return
        }
        isTransitioning = true
        transitionLayoutApplied = false
        let generation = contentTransitionGeneration

        // Phase 1: Blur out (quick)
        animateBlur(from: 0, to: 40, duration: transitionBlurDuration)

        // Phase 2: At peak blur, update layout and blur back in
        DispatchQueue.main.asyncAfter(deadline: .now() + transitionBlurDuration * 0.8) { [weak self] in
            guard let self, self.contentTransitionGeneration == generation else { return }

            // Update layout at peak blur (content change is invisible).
            // Read the latest target rather than the captured args.
            let targetWidth = self.pendingTransitionWidth ?? width
            let targetHeight = self.pendingTransitionHeight ?? height
            self.transitionLayoutApplied = true
            self.applyLayout(width: targetWidth, height: targetHeight, animated: true, duration: self.transitionUnblurDuration)

            // Show body if full mode
            if !self.isCompact {
                if self.bodyContainer.isHidden {
                    self.bodyContainer.isHidden = false
                }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = self.transitionUnblurDuration
                    self.bodyContainer.animator().alphaValue = 1
                }
            }

            // Phase 3: Blur back in
            self.animateBlur(from: 40, to: 0, duration: self.transitionUnblurDuration)

            DispatchQueue.main.asyncAfter(deadline: .now() + self.transitionUnblurDuration) {
                guard self.contentTransitionGeneration == generation else { return }
                self.isTransitioning = false
            }
        }
    }

    // MARK: - Animation: Blur filter

    private func animateBlur(from fromValue: CGFloat, to toValue: CGFloat, duration: CFTimeInterval) {
        let anim = CABasicAnimation(keyPath: "filters.motionBlur.inputRadius")
        anim.fromValue = fromValue
        anim.toValue = toValue
        anim.duration = duration
        anim.timingFunction = springTiming
        anim.fillMode = .forwards
        anim.isRemovedOnCompletion = false
        layer?.add(anim, forKey: "motionBlurAnim")
    }

    private func resetBlurFilter() {
        layer?.removeAnimation(forKey: "motionBlurAnim")
        if let filter = layer?.filters?.first as? CIFilter {
            filter.setValue(0, forKey: kCIInputRadiusKey)
        }
    }

    // MARK: - Layout

    private func applyTheme(_ theme: Theme) {
        currentTheme = theme
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = DarkSurfaceStyle.shadowOpacity
        fillLayer.backgroundColor = DarkSurfaceStyle.pillFill.cgColor
        borderLayer.strokeColor = DarkSurfaceStyle.border.cgColor
    }

    private func applyTypography() {
        titleLabel.font = AppTypography.appKitFont(.pillTitle)
        titleLabel.textColor = textColor
        bodyLabel.font = AppTypography.appKitFont(.pillBody)
        bodyLabel.textColor = textColor
    }

    private func applyLayout(width: CGFloat, height: CGFloat, animated: Bool, duration: CFTimeInterval = 0.4 * RelayMotion.durationScale) {
        guard let superview = superview else { return }

        cardSize = NSSize(width: width, height: height)
        let peek = stackPeekHeight
        let x = (superview.bounds.width - width) / 2
        let y = bottomOffset
        // The front card sits at the bottom; stacked cards peek above it.
        let targetFrame = NSRect(x: x, y: y, width: width, height: height + peek)
        let targetBounds = NSRect(x: 0, y: 0, width: width, height: height)

        let inset = targetBounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = currentCornerRadius
        let crPath = CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
        surfaceContainerView.layer?.cornerRadius = radius

        if animated && alphaValue > 0.01 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = springTiming
                animator().frame = targetFrame
                surfaceContainerView.animator().frame = targetBounds
            }
            // Animate CALayer frames in sync
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(springTiming)
            applyInternalLayerFrames(targetBounds, borderPath: crPath)
            CATransaction.commit()
        } else {
            frame = targetFrame
            surfaceContainerView.frame = targetBounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyInternalLayerFrames(targetBounds, borderPath: crPath)
            CATransaction.commit()
        }

        layoutLabels(targetBounds: targetBounds, animated: animated, duration: duration)
        layoutStackCards(animated: animated && alphaValue > 0.01, duration: duration)
        // AppKit can reset the backing transform when the pill's frame changes.
        // Reapply the shared scale around the new bounds after laying out content.
        applyPresentationScale()
    }

    // MARK: - Reply stack

    /// Shows up to three cards peeking above the reply, one per reply queued
    /// behind it; `queuedReplyCount` keeps the full count. Only full replies
    /// carry the stack.
    func setStackDepth(_ queued: Int) {
        queuedReplyCount = max(0, queued)
        let depth = min(queuedReplyCount, stackCards.count)
        guard depth != stackDepth else { return }
        stackDepth = depth
        guard superview != nil, cardSize != .zero, !isTransitioning else { return }
        applyLayout(
            width: cardSize.width,
            height: cardSize.height,
            animated: alphaValue > 0.01 && !sharedReduceMotion
        )
    }

    private var visibleStackDepth: Int { isCompact ? 0 : stackDepth }

    private var stackPeekHeight: CGFloat { CGFloat(visibleStackDepth) * Self.stackPeek }

    /// Cards expand and sharpen at their peek position, then contract and
    /// blur there when leaving. Layout changes keep the stack anchored.
    private func layoutStackCards(animated: Bool, duration: CFTimeInterval) {
        let depth = visibleStackDepth
        for (index, card) in stackCards.enumerated() {
            let inset = Self.stackInsets[index]
            let shown = index < depth
            let target = NSRect(
                x: inset,
                y: CGFloat(index + 1) * Self.stackPeek,
                width: max(0, cardSize.width - inset * 2),
                height: cardSize.height
            )
            let wasShown = !card.isHidden && card.alphaValue > 0.01
            let alpha: CGFloat = shown ? Self.stackAlphas[index] : 0
            guard animated, shown != wasShown || card.frame != target else {
                card.frame = target
                card.alphaValue = alpha
                card.isHidden = !shown
                card.layer?.removeAnimation(forKey: "stackScale")
                card.layer?.removeAnimation(forKey: "stackBlur")
                card.layer?.transform = CATransform3DIdentity
                card.layer?.setValue(0, forKeyPath: "filters.stackBlur.inputRadius")
                continue
            }
            if shown && !wasShown {
                card.frame = target
                card.alphaValue = 0
                card.isHidden = false
            }
            if shown != wasShown, let layer = card.layer {
                let hidden = RelayLayerMotion.centeredScale(RelayMotion.Style.surface.hiddenScale, on: layer)
                let scale = CABasicAnimation(keyPath: "transform")
                scale.fromValue = layer.animation(forKey: "stackScale") != nil
                    ? layer.presentation()?.transform ?? layer.transform
                    : (shown ? hidden : CATransform3DIdentity)
                scale.toValue = shown ? CATransform3DIdentity : hidden
                scale.duration = duration
                scale.timingFunction = springTiming
                layer.transform = shown ? CATransform3DIdentity : hidden
                layer.add(scale, forKey: "stackScale")
                let blur = CABasicAnimation(keyPath: "filters.stackBlur.inputRadius")
                blur.fromValue = shown ? 12 : 0
                blur.toValue = shown ? 0 : 12
                blur.duration = duration
                blur.timingFunction = springTiming
                layer.add(blur, forKey: "stackBlur")
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = springTiming
                card.animator().frame = target
                card.animator().alphaValue = alpha
            }, completionHandler: { [weak self, weak card] in
                guard let self, let card, index >= self.visibleStackDepth else { return }
                card.isHidden = true
            })
        }
    }

    /// Set all internal CALayer frames — called inside a CATransaction.
    private func applyInternalLayerFrames(_ bounds: NSRect, borderPath: CGPath) {
        fillLayer.frame = bounds
        borderLayer.path = borderPath
        borderLayer.frame = bounds
    }

    private func layoutLabels(targetBounds: NSRect, animated: Bool, duration: CFTimeInterval = 0.4 * RelayMotion.durationScale) {
        let contentWidth = targetBounds.width - currentPadH * 2
        let titleHeight = titleLabel.sizeThatFits(NSSize(width: contentWidth, height: .greatestFiniteMagnitude)).height

        if isCompact {
            cancelBodyScroll()
            let titleFrame = NSRect(
                x: currentPadH,
                y: (targetBounds.height - titleHeight) / 2,
                width: contentWidth,
                height: titleHeight
            )
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = duration
                    ctx.timingFunction = springTiming
                    titleLabel.animator().frame = titleFrame
                    bodyContainer.animator().alphaValue = 0
                }
            } else {
                titleLabel.frame = titleFrame
                bodyContainer.alphaValue = 0
                bodyContainer.isHidden = true
            }
        } else {
            // Full content height (may exceed maxBodyHeight); container clips
            // it and we scroll the label inside if overflowing.
            let bodyContentHeight = bodyLabel.sizeThatFits(NSSize(width: contentWidth, height: .greatestFiniteMagnitude)).height
            let hasBody = !bodyLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let bodyVisibleHeight = hasBody ? min(bodyContentHeight, currentMaxBodyHeight) : 0
            let totalContent = titleHeight + (hasBody ? currentTextGap + bodyVisibleHeight : 0)
            let startY = (targetBounds.height - totalContent) / 2

            let containerFrame = NSRect(x: currentPadH, y: startY, width: contentWidth, height: bodyVisibleHeight)
            let titleFrameY = hasBody ? startY + bodyVisibleHeight + currentTextGap : startY
            let titleFrame = NSRect(x: currentPadH, y: titleFrameY, width: contentWidth, height: titleHeight)

            // Top-anchored: label's top edge lines up with container's top
            // edge. NSView origin is bottom-left, so the label's y is
            // (visible - content), which is ≤ 0 whenever we're overflowing.
            // We later animate this y upward toward 0 to reveal the rest.
            let initialLabelY = bodyVisibleHeight - bodyContentHeight

            // STT live transcription pins to the bottom (latest line always
            // visible) instead of running the teleprompter — partial text
            // grows as the user speaks, and auto-scrolling from the top each
            // time the body changes produces the "hitch and restart" loop.
            // Manual user scroll preserves whatever y the user landed on.
            // Otherwise (TTS, fresh entrance) start at the top and let the
            // teleprompter reveal the rest.
            let isSttPinToBottom = themeMatches(.stt) && bodyContentHeight > maxBodyHeight
            // Hold a running scroll where it shows now, so the layout below
            // continues from there.
            freezeBodyScroll()
            let scrollContinues = scrolledBodyText.map { bodyLabel.stringValue.hasPrefix($0) } ?? false
            // Growing text extends the label downward; keep its top where
            // the reader left it.
            let continuedY = min(0, max(
                initialLabelY,
                bodyLabelBottomY - (bodyContentHeight - bodyLabel.frame.height)
            ))
            let preservedY: CGFloat
            if isSttPinToBottom {
                preservedY = 0  // bottom of label aligned with bottom of container = latest text
            } else if manualScrollEngaged {
                preservedY = continuedY
            } else if scrollContinues {
                preservedY = continuedY
                scrolledBodyText = bodyLabel.stringValue
            } else {
                preservedY = initialLabelY
            }
            // `preservedY` counts up from the container's bottom; the container is flipped.
            let labelFrame = NSRect(x: 0, y: bodyVisibleHeight - preservedY - bodyContentHeight,
                                    width: contentWidth, height: bodyContentHeight)

            if bodyContainer.isHidden {
                bodyContainer.frame = containerFrame
                bodyLabel.frame = labelFrame
                bodyContainer.isHidden = !hasBody
            }

            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = duration
                    ctx.timingFunction = springTiming
                    bodyContainer.animator().frame = containerFrame
                    bodyContainer.animator().alphaValue = hasBody ? 1 : 0
                    titleLabel.animator().frame = titleFrame
                }
                // Snap the label to its starting position inside the container
                // — animating the inner label's frame alongside the container
                // resize fights with the scroll animation we're about to start.
                bodyLabel.frame = labelFrame
            } else {
                bodyContainer.frame = containerFrame
                bodyContainer.alphaValue = hasBody ? 1 : 0
                bodyContainer.isHidden = !hasBody
                bodyLabel.frame = labelFrame
                titleLabel.frame = titleFrame
            }

            // Trigger or cancel the teleprompter scroll based on overflow.
            // STT pins to the bottom (no scroll). Manual scroll has taken
            // control. Otherwise: TTS auto-teleprompter, preserved if the
            // existing timer is already animating this same text.
            if bodyContentHeight > currentMaxBodyHeight {
                if isSttPinToBottom || manualScrollEngaged {
                    cancelBodyScroll()
                } else if !scrollContinues {
                    startBodyScroll(targetY: 0)
                } else {
                    // The same reply, longer: carry on to its new end, after
                    // whatever is left of the reading pause.
                    let pause = max(0, (bodyScrollStartsAt ?? 0) - CACurrentMediaTime())
                    startBodyScroll(targetY: 0, pause: pause)
                }
            } else {
                cancelBodyScroll()
            }
            // The container may still be animating from an older size; fade
            // against the size it is heading to, or a stale mask hides text.
            updateBodyEdgeFade(containerSize: containerFrame.size)
        }

    }

    // MARK: - Body edge fade

    /// Fades whichever body edge hides more text: the top once
    /// the reader has scrolled past the start, the bottom while text remains.
    func updateBodyEdgeFade(containerSize: NSSize? = nil, edges given: (top: Bool, bottom: Bool)? = nil) {
        let bounds = containerSize.map { NSRect(origin: .zero, size: $0) } ?? bodyContainer.bounds
        let labelY = bounds.height - bodyLabel.frame.maxY
        let overflow = bodyLabel.frame.height - bounds.height
        let edges = given ?? (
            top: overflow > 0.5 && labelY > bounds.height - bodyLabel.frame.height + 0.5,
            bottom: overflow > 0.5 && labelY < -0.5
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bodyFadeMask.frame = bounds
        let fraction = bounds.height > 0 ? min(0.45, Self.bodyFadeHeight / bounds.height) : 0
        // Colours run top to bottom; the flipped container puts unit y 0 at the top.
        bodyFadeMask.startPoint = CGPoint(x: 0.5, y: 0)
        bodyFadeMask.endPoint = CGPoint(x: 0.5, y: 1)
        bodyFadeMask.locations = [0, NSNumber(value: Double(fraction)),
                                  NSNumber(value: Double(1 - fraction)), 1]
        if edges != bodyEdgeFade {
            bodyEdgeFade = edges
            bodyFadeMask.colors = Self.bodyFadeColors(top: edges.top, bottom: edges.bottom)
        }
        CATransaction.commit()
    }

    static func bodyFadeColors(top: Bool, bottom: Bool) -> [CGColor] {
        let solid = NSColor.black.cgColor
        let clear = NSColor.black.withAlphaComponent(0).cgColor
        return [top ? clear : solid, solid, solid, bottom ? clear : solid]
    }

    // MARK: - Body scroll (teleprompter)

    /// Linearly translate bodyLabel upward inside bodyContainer so the user
    /// can read text that overflows the visible window. Uses a 1-second
    /// pause at the start (so the user has time to read the first lines)
    /// and a fixed 25 px/sec scroll speed — slow enough to read comfortably
    /// alongside TTS narration. One-pass, no looping; if TTS keeps going
    /// past the end, the label just rests at the bottom-aligned position.
    private func startBodyScroll(targetY: CGFloat, pause pauseSeconds: TimeInterval = 1.0) {
        cancelBodyScroll()

        let scrollSpeed: CGFloat = 25  // pt/sec

        let initialY = bodyLabelBottomY
        guard initialY < targetY else { return }

        // Mark which body text the active scroll is animating, so a re-layout
        // for the same text can detect that the scroll is still valid and
        // preserve position instead of restarting from the top.
        scrolledBodyText = bodyLabel.stringValue
        bodyScrollStartsAt = CACurrentMediaTime() + pauseSeconds
        let generation = bodyScrollGeneration

        DispatchQueue.main.asyncAfter(deadline: .now() + pauseSeconds) { [weak self] in
            guard let self else { return }
            guard self.bodyScrollGeneration == generation else { return }
            // The state may have changed during the pause; bail if so.
            guard !self.bodyContainer.isHidden, self.bodyContainer.alphaValue > 0.01 else { return }
            let fromY = self.bodyLabelBottomY
            guard fromY < targetY else { return }
            guard let layer = self.bodyLabel.layer else {
                self.bodyLabelBottomY = targetY
                self.updateBodyEdgeFade()
                return
            }
            let from = layer.position
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.bodyScrollGeneration == generation else { return }
                self.bodyScrollStartsAt = nil
                self.scrolledBodyText = nil
                self.updateBodyEdgeFade()
            }
            self.bodyLabelBottomY = targetY
            let to = layer.position
            // Linear, in the render server: an even 25 pt/s at the display's
            // rate, untouched by a busy main thread.
            let scroll = CABasicAnimation(keyPath: "position")
            scroll.fromValue = NSValue(point: from)
            scroll.toValue = NSValue(point: to)
            scroll.duration = Double((targetY - fromY) / scrollSpeed)
            scroll.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.add(scroll, forKey: Self.bodyScrollKey)
            // Both ends fade while text hides past each; the end clears once
            // the scroll gets there.
            self.updateBodyEdgeFade(edges: (top: true, bottom: true))
            CATransaction.commit()
        }
    }

    private static let bodyScrollKey = "teleprompter"

    /// Stops the teleprompter where it shows now and keeps that position.
    private func freezeBodyScroll() {
        guard let layer = bodyLabel.layer, layer.animation(forKey: Self.bodyScrollKey) != nil else { return }
        // The removed animation's completion must not end the scroll's text.
        bodyScrollGeneration &+= 1
        let shown = layer.presentation()?.frame.minY
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.bodyScrollKey)
        // The container is flipped, so the layer's y is the view's y.
        if let shown { bodyLabel.frame.origin.y = shown }
        CATransaction.commit()
    }

    private func cancelBodyScroll() {
        bodyScrollGeneration &+= 1
        freezeBodyScroll()
        bodyScrollStartsAt = nil
        scrolledBodyText = nil
    }

    // MARK: - Manual scroll (trackpad / mouse wheel over the pill)

    /// Trackpad or mouse-wheel scroll on the pill takes manual control of
    /// the body scroll: the auto-teleprompter is cancelled and the user
    /// drives the y position directly, clamped to the visible/content range.
    /// Only active for TTS-themed full pills with overflowing body — STT
    /// pin-to-bottom and compact pills fall through to default handling.
    override func scrollWheel(with event: NSEvent) {
        guard acceptsManualScroll else {
            super.scrollWheel(with: event)
            return
        }

        manualScrollEngaged = true
        cancelBodyScroll()

        let bodyContentHeight = bodyLabel.frame.height
        let bodyVisibleHeight = bodyContainer.frame.height
        // origin.y range when overflowing: [bodyVisibleHeight - bodyContentHeight, 0]
        // (negative bound shows the top; 0 shows the bottom). scrollingDeltaY's
        // sign reflects raw device direction; macOS sets isDirectionInvertedFromDevice
        // when the user has natural scrolling enabled, so we undo the inversion to
        // get a consistent "positive delta = reveal later content" interpretation.
        let minY = bodyVisibleHeight - bodyContentHeight
        let maxY: CGFloat = 0
        let currentY = bodyLabelBottomY
        let lineHeight = bodyLabel.font.map {
            ceil($0.ascender - $0.descender + $0.leading)
        } ?? 16
        let delta = Self.manualScrollDelta(
            scrollingDeltaY: event.scrollingDeltaY,
            directionInvertedFromDevice: event.isDirectionInvertedFromDevice,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            lineHeight: lineHeight
        )
        let newY = max(minY, min(maxY, currentY + delta))
        if newY != currentY {
            bodyLabelBottomY = newY
            updateBodyEdgeFade()
        }
    }

    static func manualScrollDelta(
        scrollingDeltaY: CGFloat,
        directionInvertedFromDevice: Bool,
        hasPreciseScrollingDeltas: Bool,
        lineHeight: CGFloat
    ) -> CGFloat {
        let deviceDelta = directionInvertedFromDevice ? -scrollingDeltaY : scrollingDeltaY
        return deviceDelta * (hasPreciseScrollingDeltas ? 1 : lineHeight)
    }

    /// Scroll events can land on the title or clipped body label. Claim the
    /// hit at the pill boundary while manual scrolling is available so every
    /// visible region follows the same responder path.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // AppKit supplies this point in the superview's coordinate space.
        guard acceptsManualScroll, frame.contains(point) else {
            return super.hitTest(point)
        }
        return self
    }

    // MARK: - Pill frame in screen coordinates (for selective click-through)

    /// The scrollable pill's frame in screen coordinates. Compact,
    /// non-overflowing, STT, hidden, and detached pills return nil so the
    /// full-screen overlay remains click-through for those states.
    func manualScrollFrameOnScreen() -> NSRect? {
        guard acceptsManualScroll, let window, window.isVisible else { return nil }
        let frameInWindow = convert(bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }

    private var acceptsManualScroll: Bool {
        !isCompact
            && !themeMatches(.stt)
            && !isHidden
            && alphaValue > 0.01
            && !bodyContainer.isHidden
            && bodyContainer.alphaValue > 0.01
            && bodyLabel.frame.height > bodyContainer.frame.height
    }

    // MARK: - Show helper (for theme comparison)

    private func themeMatches(_ theme: Theme) -> Bool {
        guard let current = currentTheme else { return false }
        switch (current, theme) {
        case (.stt, .stt), (.tts, .tts): return true
        default: return false
        }
    }

    private var currentPadH: CGFloat {
        pillPadH
    }

    private var currentPadV: CGFloat {
        pillPadV
    }

    private var currentTextGap: CGFloat {
        textGap
    }

    private var currentCornerRadius: CGFloat {
        cr
    }

    private var currentMaxBodyHeight: CGFloat {
        maxBodyHeight
    }

    /// The body label's bottom measured up from the container's bottom: 0
    /// shows the end of the text, negative values show earlier lines.
    private var bodyLabelBottomY: CGFloat {
        get { bodyContainer.bounds.height - bodyLabel.frame.maxY }
        set { bodyLabel.frame.origin.y = bodyContainer.bounds.height - newValue - bodyLabel.frame.height }
    }
}

/// A clipping view whose subviews hang from its top edge.
private final class TopAnchoredView: NSView {
    override var isFlipped: Bool { true }
}
