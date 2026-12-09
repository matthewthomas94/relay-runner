import AppKit

/// The transparent window hosting the Workspace overlay.
///
/// Unlike the main `OverlayPanel` (pill / particle field), this window
/// **accepts mouse events** so the user can click outside the columns to
/// dismiss, and click a card to focus it. Docked, it renders above all
/// windows including full-screen apps. RR-564: the Workspace detaches it
/// into a standard window once its reveal finishes, and docks it back
/// under the notch to close.
final class BoardOverlayPanel: NSWindow {
    enum Presentation: Equatable {
        /// Borderless, at screen-saver level, on every Space.
        case docked
        /// A standard titled window at normal level.
        case detached
    }

    private weak var hoveredWorkCard: ProgramWorkCardDragEventView?
    private weak var capturedWorkCard: ProgramWorkCardDragEventView?
    private var workspaceModalBackdropCount = 0
    private(set) var presentation: Presentation = .docked
    private struct FrameAnimation {
        let link: CADisplayLink
        let start: NSRect
        let target: NSRect
        /// Set on the first displayed step, so a busy main thread never
        /// skips the start of the motion.
        var startTime: CFTimeInterval?
        let duration: TimeInterval
        let progress: (CGFloat) -> CGFloat
    }

    private var frameAnimation: FrameAnimation?
    private var frameAnimationCompletion: (() -> Void)?
    private var transitionGeneration = 0
    private var preparationObserver: NSObjectProtocol?
    /// The red window button and Close menu item hide the Workspace without
    /// its notch animation; only a detached window has them.
    var closeRequestHandler: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )

        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        title = "Workspace"
        applyDockedChrome()
        // Full screen moves the window buttons into its own title bar; the
        // Workspace takes them back into its tab row, where they stay.
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(fullScreenDidChange(_:)),
                name: name,
                object: self
            )
        }

        if let screen = NSScreen.main {
            setFrame(screen.frame, display: false)
        }
    }

    /// Toggled by `ProgramBoardOverlayController` while the editor modal is open —
    /// the panel needs key focus for TextField input but going key while the
    /// pill is playing back causes the pill to snap to compact mode. So we
    /// only opt in for the brief window the modal is on screen. A detached
    /// window becomes key like any other.
    var keyEligible: Bool = false

    // Esc dismissal is handled by the global+local NSEvent monitors in
    // ProgramBoardOverlayController; the panel doesn't need to be key unless the
    // editor modal is up.
    override var canBecomeKey: Bool { keyEligible || presentation == .detached }
    override var canBecomeMain: Bool { presentation == .detached }

    /// Docked, and while it flies to or from the notch, the window may cover
    /// the menu bar; AppKit would otherwise push a titled window below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard presentation == .detached, frameAnimation == nil else { return frameRect }
        return super.constrainFrameRect(frameRect, to: screen)
    }

    override func performClose(_ sender: Any?) {
        guard presentation == .detached, let closeRequestHandler else {
            super.performClose(sender)
            return
        }
        closeRequestHandler()
    }

    var isFullScreen: Bool { styleMask.contains(.fullScreen) }
    var isAnimatingFrame: Bool { frameAnimation != nil }

    /// Takes the window back to docked chrome where it stands, cancelling
    /// any flight, for a reveal that starts again.
    func returnToDocked() {
        cancelTransition()
        alphaValue = 1
        guard presentation != .docked else { return }
        presentation = .docked
        applyDockedChrome()
    }

    /// RR-622: a reopen while a detached window is closing. A flight back to
    /// the notch turns round and returns to the frame it left; a close that
    /// has not flown yet is simply called off. `completion` runs once the
    /// window is back in place.
    func cancelDocking(completion: @escaping () -> Void = {}) {
        guard presentation == .detached else {
            completion()
            return
        }
        let origin = frameAnimation?.start
        cancelTransition()
        alphaValue = 1
        guard let origin else {
            completion()
            return
        }
        applyDetachedChrome()
        animateFrame(
            to: origin,
            duration: WorkspaceMotion.openFlight.duration,
            progress: WorkspaceMotion.openFlight.progress,
            completion: completion
        )
    }

    /// Detaches from the notch into a standard window and travels to `target`.
    /// Under Reduce Motion it fades across instead of travelling.
    func detach(
        to target: NSRect,
        reduceMotion: Bool,
        completion: @escaping () -> Void = {}
    ) {
        guard presentation == .docked else {
            completion()
            return
        }
        cancelTransition()
        let generation = transitionGeneration
        let start = frame
        presentation = .detached
        if reduceMotion {
            fade(to: 0, duration: Self.reducedMotionFadeDuration) { [weak self] in
                guard let self, self.transitionGeneration == generation else { return }
                self.applyDetachedChrome()
                self.setFrame(target, display: true)
                self.fade(to: 1, duration: Self.reducedMotionFadeDuration, completion: completion)
            }
            return
        }
        // The frame animation is running before the chrome changes, so the
        // titled window keeps its place under the menu bar until it drops.
        animateFrame(
            to: target,
            duration: WorkspaceMotion.openFlight.duration,
            progress: WorkspaceMotion.openFlight.progress,
            completion: completion
        )
        applyDetachedChrome()
        setFrame(start, display: true)
    }

    /// Restores a minimised or full-screen window, then flies it back to
    /// `target` under the notch and returns it to its docked chrome.
    func dock(
        to target: @escaping () -> NSRect,
        reduceMotion: Bool,
        willFly: @escaping (NSRect) -> Void = { _ in },
        completion: @escaping () -> Void
    ) {
        cancelTransition()
        guard presentation == .detached else {
            setFrame(target(), display: true)
            completion()
            return
        }
        let generation = transitionGeneration
        prepareForDocking { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            let destination = target()
            willFly(destination)
            let finish = { [weak self] in
                guard let self, self.transitionGeneration == generation else { return }
                self.presentation = .docked
                self.applyDockedChrome()
                self.setFrame(destination, display: true)
                completion()
            }
            if reduceMotion {
                // The close into the notch is skipped too, so the window
                // stays faded until it is ordered out.
                self.fade(to: 0, duration: Self.reducedMotionFadeDuration, completion: finish)
                return
            }
            // Above everything, on this Space, while it returns to the notch.
            self.level = .screenSaver
            self.collectionBehavior = Self.dockedCollectionBehavior
            self.orderFrontRegardless()
            self.animateFrame(
                to: destination,
                duration: WorkspaceMotion.closeFlight.duration,
                progress: WorkspaceMotion.closeFlight.progress,
                completion: finish
            )
        }
    }

    /// Hides the window straight away, as any Mac window closes, and returns
    /// it to its docked chrome for the next reveal. A full-screen window
    /// leaves full screen first so its Space closes cleanly.
    func closeImmediately(completion: @escaping () -> Void = {}) {
        cancelTransition()
        let generation = transitionGeneration
        let finish = { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            // A minimised window stays in the Dock until the next open orders
            // it back in, which also restores it.
            self.orderOut(nil)
            self.presentation = .docked
            self.applyDockedChrome()
            self.alphaValue = 1
            completion()
        }
        guard isFullScreen else {
            finish()
            return
        }
        alphaValue = 0
        prepareForDocking(finish)
    }

    // MARK: RR-583 shared reveal-to-window sequence

    /// The docked surface on `screen`: its full width, as tall as the reveal
    /// opens, hanging from the top edge.
    static func dockedFrame(on screen: NSScreen) -> NSRect {
        dockedFrame(for: NotchStatusDisplayGeometry(screen: screen))
    }

    /// `dockedFrame(on:)` for a display's geometry; a display without a
    /// notch docks at its top centre through the same plan.
    static func dockedFrame(for geometry: NotchStatusDisplayGeometry) -> NSRect {
        let plan = BoardRevealTransitionPlanner.plan(for: geometry)
        return WorkspaceWindowPlacement.dockedFrame(
            screenFrame: geometry.frame,
            surfaceHeight: plan.expandedFrame.height
        )
    }

    /// Where a docked window goes when it detaches: always the default,
    /// just below the notch at the docked size, however it was last sized.
    func detachTarget(fallbackScreen: NSScreen?) -> NSRect {
        let docked = frame
        let visibleFrame = (screen ?? fallbackScreen)?.visibleFrame ?? docked
        return WorkspaceWindowPlacement.firstPlacement(docked: docked, visibleFrame: visibleFrame)
    }

    /// Drops a revealed surface out of the notch into its window. The
    /// Workspace and onboarding both detach through here.
    func detachRevealedSurface(_ container: BoardRevealContainerView, to target: NSRect) {
        container.setDetached(true, animated: true)
        container.holdContentSize(target.size)
        detach(
            to: target,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ) { [weak container] in
            container?.releaseContentSize()
        }
    }

    /// Flies a detached window back under the notch of the display the
    /// pointer is on when the close starts (else the window's display, else
    /// the built-in or main one) and gives `container` its docked look there,
    /// then runs `completion`. The display is chosen once, so a
    /// deminiaturize or full-screen exit before the flight cannot move the
    /// target. `isCurrent` lets the owner drop a container it has replaced
    /// meanwhile. A docked window completes at once.
    func dockRevealedSurface(
        _ container: BoardRevealContainerView,
        isCurrent: @escaping () -> Bool = { true },
        completion: @escaping () -> Void
    ) {
        guard presentation == .detached else {
            completion()
            return
        }
        let dockScreen = WorkspaceWindowPlacement.closeScreen(
            pointer: NSEvent.mouseLocation,
            windowScreen: screen
        )
        dock(
            to: { [weak self] in
                dockScreen.map(Self.dockedFrame(on:)) ?? self?.frame ?? .zero
            },
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            willFly: { [weak container, weak self] _ in
                // The content keeps its layout through the flight and the
                // close that hides it; the next open lays it out again.
                if let self { container?.holdContentSize(self.frame.size) }
            }
        ) { [weak container] in
            guard let container, isCurrent() else { return }
            if let dockScreen {
                container.updatePlan(for: NotchStatusDisplayGeometry(screen: dockScreen))
            }
            container.setDetached(false, animated: true)
            completion()
        }
    }

    private func prepareForDocking(_ completion: @escaping () -> Void) {
        let notification: Notification.Name
        switch WorkspaceDockPreparation.resolve(isMiniaturized: isMiniaturized, isFullScreen: isFullScreen) {
        case .none:
            completion()
            return
        case .deminiaturize:
            notification = NSWindow.didDeminiaturizeNotification
        case .exitFullScreen:
            notification = NSWindow.didExitFullScreenNotification
        }
        var finished = false
        let finish: () -> Void = { [weak self] in
            guard !finished else { return }
            finished = true
            if let observer = self?.preparationObserver {
                NotificationCenter.default.removeObserver(observer)
                self?.preparationObserver = nil
            }
            completion()
        }
        preparationObserver = NotificationCenter.default.addObserver(
            forName: notification,
            object: self,
            queue: .main
        ) { _ in finish() }
        if notification == NSWindow.didDeminiaturizeNotification {
            deminiaturize(nil)
        } else {
            toggleFullScreen(nil)
        }
        // Never wait on a notification that does not come.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.preparationTimeout, execute: finish)
    }

    private func applyDockedChrome() {
        styleMask = [.borderless]
        level = .screenSaver
        collectionBehavior = Self.dockedCollectionBehavior
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        isExcludedFromWindowsMenu = true
    }

    private func applyDetachedChrome() {
        styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        // The Workspace draws its own traffic lights in the tab row and its
        // own drag area along it. AppKit re-shows its title-bar buttons, so
        // the transparent title bar is hidden whole; it then cannot take
        // clicks meant for the tabs beneath it either.
        hideTitlebar()
        level = .normal
        collectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]
        hasShadow = true
        isMovable = true
        isMovableByWindowBackground = false
        isExcludedFromWindowsMenu = false
        minSize = WorkspaceWindowPlacement.minimumSize
    }

    private func hideTitlebar() {
        titlebarContainer?.isHidden = true
    }

    /// The title bar AppKit lays the window buttons out in. Found through a
    /// button still inside it, or remembered from the last time one was.
    private weak var rememberedTitlebarContainer: NSView?
    private var titlebarContainer: NSView? {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let container = standardWindowButton(type)?.superview?.superview,
               container.className.contains("Titlebar") {
                rememberedTitlebarContainer = container
                return container
            }
        }
        return rememberedTitlebarContainer
    }

    @objc private func fullScreenDidChange(_ notification: Notification) {
        if presentation == .detached { hideTitlebar() }
    }

    override func becomeKey() {
        super.becomeKey()
        if presentation == .detached { hideTitlebar() }
    }

    override func resignKey() {
        super.resignKey()
        if presentation == .detached { hideTitlebar() }
    }

    override func layoutIfNeeded() {
        super.layoutIfNeeded()
        if presentation == .detached, titlebarContainer?.isHidden == false { hideTitlebar() }
    }

    private func cancelTransition() {
        transitionGeneration += 1
        frameAnimation?.link.invalidate()
        frameAnimation = nil
        frameAnimationCompletion = nil
        if let preparationObserver {
            NotificationCenter.default.removeObserver(preparationObserver)
            self.preparationObserver = nil
        }
    }

    private func animateFrame(
        to target: NSRect,
        duration: TimeInterval,
        progress: @escaping (CGFloat) -> CGFloat,
        completion: @escaping () -> Void
    ) {
        frameAnimation?.link.invalidate()
        frameAnimationCompletion = completion
        // Driven by the display, so each step lands on a refresh rather than
        // on a timer the system may coalesce.
        let link = displayLink(target: self, selector: #selector(stepFrameAnimation(_:)))
        frameAnimation = FrameAnimation(
            link: link,
            start: frame,
            target: target,
            startTime: nil,
            duration: duration,
            progress: progress
        )
        link.add(to: .main, forMode: .common)
    }

    @objc private func stepFrameAnimation(_ link: CADisplayLink) {
        guard var animation = frameAnimation, animation.link === link else {
            link.invalidate()
            return
        }
        let now = CACurrentMediaTime()
        if animation.startTime == nil {
            animation.startTime = now
            frameAnimation = animation
        }
        let elapsed = now - (animation.startTime ?? now)
        let raw = animation.duration > 0 ? min(1, elapsed / animation.duration) : 1
        let progress = animation.progress(CGFloat(raw))
        let start = animation.start
        let target = animation.target
        let next = raw >= 1 ? target : NSRect(
            x: start.minX + (target.minX - start.minX) * progress,
            y: start.minY + (target.minY - start.minY) * progress,
            width: start.width + (target.width - start.width) * progress,
            height: start.height + (target.height - start.height) * progress
        )
        setFrame(next, display: true)
        guard raw >= 1 else { return }
        link.invalidate()
        frameAnimation = nil
        let completion = frameAnimationCompletion
        frameAnimationCompletion = nil
        completion?()
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval, completion: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = alpha
        } completionHandler: {
            completion()
        }
    }

    private static let dockedCollectionBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .stationary,
    ]
    static let reducedMotionFadeDuration: TimeInterval = 0.12
    private static let preparationTimeout: TimeInterval = 2

    override func sendEvent(_ event: NSEvent) {
        if workspaceModalBackdropCount > 0 {
            cancelCapturedWorkCard()
            updateHoveredWorkCard(nil, atWindowLocation: event.locationInWindow)
            super.sendEvent(event)
            return
        }

        switch event.type {
        case .mouseMoved:
            let workCard = programWorkCard(atWindowLocation: event.locationInWindow)
            updateHoveredWorkCard(
                workCard,
                atWindowLocation: event.locationInWindow
            )
            if let workCard {
                workCard.mouseMoved(with: event)
                return
            }
        case .leftMouseDown:
            cancelCapturedWorkCard()
            if let workCard = programWorkCard(atWindowLocation: event.locationInWindow) {
                updateHoveredWorkCard(
                    workCard,
                    atWindowLocation: event.locationInWindow
                )
                capturedWorkCard = workCard
                workCard.mouseDown(with: event)
                return
            }
            updateHoveredWorkCard(nil, atWindowLocation: event.locationInWindow)
        case .leftMouseDragged:
            if let capturedWorkCard {
                capturedWorkCard.mouseDragged(with: event)
                return
            }
        case .leftMouseUp:
            if let capturedWorkCard {
                self.capturedWorkCard = nil
                capturedWorkCard.mouseUp(with: event)
                updateHoveredWorkCard(
                    programWorkCard(atWindowLocation: event.locationInWindow),
                    atWindowLocation: event.locationInWindow
                )
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        let capturedWorkCard = capturedWorkCard
        let hoveredWorkCard = hoveredWorkCard
        self.capturedWorkCard = nil
        self.hoveredWorkCard = nil
        capturedWorkCard?.cancelOperation(nil)
        if hoveredWorkCard !== capturedWorkCard {
            hoveredWorkCard?.cancelOperation(nil)
        }
        contentView?.cancelProgramWorkCardInteractions()
        super.orderOut(sender)
    }

    func reframe(to screen: NSScreen) {
        setFrame(screen.frame, display: true)
    }

    /// Sizes the docked window to the Workspace surface hanging from the top
    /// of `screen`, rather than the whole screen.
    func reframeDocked(to frame: NSRect) {
        setFrame(frame, display: true)
    }

    func registerWorkspaceModalBackdrop() {
        workspaceModalBackdropCount += 1
    }

    func unregisterWorkspaceModalBackdrop() {
        workspaceModalBackdropCount = max(0, workspaceModalBackdropCount - 1)
    }

    private func cancelCapturedWorkCard() {
        let capturedWorkCard = capturedWorkCard
        self.capturedWorkCard = nil
        capturedWorkCard?.cancelOperation(nil)
    }

    private func updateHoveredWorkCard(
        _ card: ProgramWorkCardDragEventView?,
        atWindowLocation location: CGPoint
    ) {
        guard hoveredWorkCard !== card else {
            card?.setMountedPointerInside(true)
            return
        }
        hoveredWorkCard?.boardOverlayScrollContainerAncestor?.clearMountedPointer(
            atWindowLocation: location
        )
        hoveredWorkCard?.setMountedPointerInside(false)
        hoveredWorkCard = card
        card?.setMountedPointerInside(true)
    }

    private func programWorkCard(
        atWindowLocation location: CGPoint
    ) -> ProgramWorkCardDragEventView? {
        guard let contentView else { return nil }
        for container in contentView.boardOverlayScrollContainers {
            if let card = container.mountedWorkCard(atWindowLocation: location) {
                return card
            }
        }
        return nil
    }
}
