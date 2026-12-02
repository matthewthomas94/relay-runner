import AppKit
import CoreImage
import SwiftUI
import XCTest
@testable import relay_runner

final class BoardRevealTransitionTests: XCTestCase {
    func testWorkspaceHostingViewAcceptsTheFirstMouseClick() {
        let hostingView = BoardOverlayHostingView(rootView: EmptyView())

        XCTAssertTrue(hostingView.acceptsFirstMouse(for: nil))
    }

    func testRevealPlanStartsAsCenteredCompactNotchOnExternalDisplay() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

        let plan = BoardRevealTransitionPlanner.plan(for: screen, notchPlacement: nil)

        XCTAssertEqual(plan.compactFrame.width, BoardRevealTransitionPlanner.minimumCompactWidth)
        XCTAssertEqual(plan.compactFrame.height, NotchStatusPlacementPlanner.glyphSize.height)
        XCTAssertEqual(plan.compactFrame.midX, screen.width / 2)
        XCTAssertEqual(plan.fullWidthFrame, CGRect(x: 0, y: 0, width: 1512, height: 34))
        XCTAssertEqual(
            plan.expandedFrame,
            CGRect(x: 0, y: 0, width: 1512, height: ProgramBoardBackdropStyle.backdropHeight)
        )
        XCTAssertEqual(
            BoardRevealTransitionPlanner.expandedSurfaceHeight,
            ProgramBoardBackdropStyle.backdropHeight
        )
        XCTAssertEqual(
            BoardRevealTransitionPlanner.expandedSurfaceCornerRadius,
            ProgramBoardBackdropStyle.bottomCornerRadius
        )
        XCTAssertEqual(plan.glyphFrame.maxX, plan.compactFrame.maxX)
        XCTAssertEqual(plan.compactLeadingSpacerWidth, 0)
        XCTAssertEqual(plan.compactNotchSpacerWidth, 0)
    }

    func testRevealPlanUsesNotchPlacementWhenAvailable() throws {
        let geometry = NotchStatusDisplayGeometry(
            frame: CGRect(x: 100, y: 50, width: 1512, height: 982),
            visibleFrame: CGRect(x: 100, y: 50, width: 1512, height: 944),
            auxiliaryTopLeftArea: CGRect(x: 100, y: 1000, width: 663, height: 32),
            auxiliaryTopRightArea: CGRect(x: 948, y: 1000, width: 664, height: 32)
        )
        let placement = try XCTUnwrap(NotchStatusPlacementPlanner.placement(for: geometry))

        let plan = BoardRevealTransitionPlanner.plan(for: geometry.frame, notchPlacement: placement)

        XCTAssertGreaterThanOrEqual(plan.compactFrame.width, placement.visibleFrame.width)
        XCTAssertEqual(plan.compactFrame.midX, placement.visibleFrame.midX - geometry.frame.minX)
        XCTAssertEqual(plan.glyphFrame.minX, placement.glyphScreenX - geometry.frame.minX)
        XCTAssertEqual(plan.fullWidthFrame.maxX, geometry.frame.width)
        XCTAssertEqual(plan.compactLeadingSpacerWidth, placement.leadingSpacerWidth)
        XCTAssertEqual(plan.compactNotchSpacerWidth, placement.notchSpacerWidth)
    }

    func testRevealPlanClampsExpandedHeightOnShortScreens() {
        let screen = CGRect(x: 0, y: 0, width: 960, height: 420)

        let plan = BoardRevealTransitionPlanner.plan(for: screen, notchPlacement: nil)

        XCTAssertEqual(
            plan.expandedFrame.height,
            screen.height - BoardRevealTransitionPlanner.bottomScreenMargin
        )
        XCTAssertGreaterThan(plan.expandedFrame.height, NotchStatusPlacementPlanner.glyphSize.height)
    }

    func testWorkspaceFirstMotionBudgetIsSeparateFromRevealDuration() {
        XCTAssertEqual(BoardRevealTransitionTiming.firstMotionBudget, 0.10)
        XCTAssertEqual(BoardRevealTransitionTiming.contentRevealDuration, 0.38 * RelayMotion.durationScale)
        XCTAssertEqual(
            BoardRevealTransitionTiming.revealAnimationDuration,
            WorkspaceMotion.openWiden.duration + WorkspaceMotion.openDrop.duration
                + BoardRevealTransitionTiming.contentRevealDuration,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(BoardRevealTransitionTiming.revealAnimationDuration, 0.30)
    }

    func testEasedValueSnapsWithoutAnimationAndEasesOutWhenAnimated() {
        var value = BoardRevealEasedValue(0, duration: 0.3, curve: RelayMotion.changeCurve)

        value.set(1, animated: false, now: 10)
        XCTAssertEqual(value.value, 1)
        XCTAssertFalse(value.isAnimating)

        value.set(0, animated: true, now: 20)
        XCTAssertTrue(value.isAnimating)
        XCTAssertEqual(value.value, 1)

        value.advance(to: 20.15)
        XCTAssertLessThan(value.value, 0.5, "An ease-out settles more than halfway by the midpoint")
        XCTAssertGreaterThan(value.value, 0)
        XCTAssertTrue(value.isAnimating)

        value.advance(to: 20.31)
        XCTAssertEqual(value.value, 0)
        XCTAssertFalse(value.isAnimating)
    }

    func testEasedValueRetargetsFromItsCurrentValue() {
        var value = BoardRevealEasedValue(0, duration: 0.2, curve: RelayMotion.changeCurve)
        value.set(1, animated: true, now: 0)
        value.advance(to: 0.1)
        let interrupted = value.value

        value.set(0, animated: true, now: 0.1)
        XCTAssertEqual(value.value, interrupted)
        value.advance(to: 0.1)
        XCTAssertEqual(value.value, interrupted, accuracy: 0.0001)
        value.advance(to: 0.31)
        XCTAssertEqual(value.value, 0)
        XCTAssertFalse(value.isAnimating)
    }

    func testWorkspaceContentScalesAndSharpensWithoutKeepingItsBlur() throws {
        let frame = CGRect(x: 0, y: 0, width: 1_200, height: 700)
        let panel = BoardOverlayPanel()
        panel.setFrame(frame, display: false)
        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let container = BoardRevealContainerView(
            frame: CGRect(origin: .zero, size: frame.size),
            contentView: content,
            displayGeometry: NotchStatusDisplayGeometry(screenFrame: frame),
            startsLoading: true
        )
        panel.contentView = container
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        container.layoutSubtreeIfNeeded()

        let contentContainer = try XCTUnwrap(content.superview)
        let contentLayer = try XCTUnwrap(contentContainer.layer)
        let rootLayer = try XCTUnwrap(container.superview?.layer ?? container.layer)
        // The centre is unaffected by the layer's own geometry flip, which
        // AppKit manages once the window displays.
        func contentCenter() -> CGPoint {
            contentLayer.convert(
                CGPoint(x: contentLayer.bounds.midX, y: contentLayer.bounds.midY),
                to: rootLayer
            )
        }
        func scaleAnimation() -> (from: CGFloat, to: CGFloat)? {
            guard let animation = contentLayer.animation(forKey: "boardRevealContentScale") as? CABasicAnimation,
                  let from = animation.fromValue as? NSValue,
                  let to = animation.toValue as? NSValue else { return nil }
            return (from.caTransform3DValue.m11, to.caTransform3DValue.m11)
        }
        let reduceMotion = RelayLayerMotion.reduceMotion

        let expanded = expectation(description: "Surface expanded while loading")
        container.animateReveal { expanded.fulfill() }
        wait(for: [expanded], timeout: 5)
        XCTAssertTrue(contentContainer.isHidden, "Content waits for loading to finish")

        container.setLoading(false)
        XCTAssertFalse(contentContainer.isHidden)
        XCTAssertEqual(hasRelayBlurFilter(contentLayer), !reduceMotion, "Content sharpens as it arrives")
        let rise = try XCTUnwrap(scaleAnimation())
        XCTAssertEqual(rise.to, 1)
        // The content waits for the loading label to finish leaving.
        waitForAnimations(RelayMotion.replacementDelay + BoardRevealTransitionTiming.contentRevealDuration + 0.25)

        let restingCenter = contentCenter()
        XCTAssertEqual(contentContainer.alphaValue, 1, accuracy: 0.01)
        XCTAssertFalse(hasRelayBlurFilter(contentLayer), "The settled Workspace renders without a blur pass")

        let dismissed = expectation(description: "Workspace dismissed")
        container.animateDismiss { dismissed.fulfill() }
        wait(for: [dismissed], timeout: 5)

        XCTAssertTrue(contentContainer.isHidden)
        XCTAssertFalse(hasRelayBlurFilter(contentLayer))
        let sink = try XCTUnwrap(scaleAnimation())
        XCTAssertEqual(sink.from, 1)
        XCTAssertEqual(sink.to, rise.from, "Content contracts to the scale it arrived from")
        let hiddenCenter = contentCenter()
        XCTAssertEqual(hiddenCenter.x, restingCenter.x, accuracy: 0.5)
        XCTAssertEqual(hiddenCenter.y, restingCenter.y, accuracy: 0.5)
        XCTAssertEqual(rise.from, reduceMotion ? 1 : RelayMotion.Style.surface.hiddenScale)
    }

    func testUpdateCheckLoaderFillsTheExpandedSurfaceAndLeavesOnceLoaded() throws {
        let frame = CGRect(x: 0, y: 0, width: 1_200, height: 700)
        let panel = BoardOverlayPanel()
        panel.setFrame(frame, display: false)
        let geometry = NotchStatusDisplayGeometry(screenFrame: frame)
        let container = BoardRevealContainerView(
            frame: CGRect(origin: .zero, size: frame.size),
            contentView: NSView(frame: CGRect(origin: .zero, size: frame.size)),
            displayGeometry: geometry,
            startsLoading: true
        )
        panel.contentView = container
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        container.layoutSubtreeIfNeeded()
        XCTAssertNil(skeletonLoader(in: container), "The compact surface has no room for it")

        let expanded = expectation(description: "Surface expanded while loading")
        container.animateReveal { expanded.fulfill() }
        wait(for: [expanded], timeout: 5)

        let loader = try XCTUnwrap(skeletonLoader(in: container))
        let plan = BoardRevealTransitionPlanner.plan(for: geometry)
        XCTAssertFalse(loader.isHidden)
        XCTAssertEqual(loader.frame.width, plan.expandedFrame.width)
        XCTAssertEqual(loader.frame.minY, plan.fullWidthFrame.height, "It sits below the notch strip")
        XCTAssertEqual(loader.frame.maxY, plan.expandedFrame.maxY)
        XCTAssertNil(loader.hitTest(CGPoint(x: loader.frame.midX, y: loader.frame.midY)))
        XCTAssertEqual(loader.skeleton, .board(columnTop: BoardSurfaceLayout.columnTopPadding - plan.fullWidthFrame.height))
        XCTAssertEqual(loader.accessibilityLabel(), BoardUpdateStatus.workingLabel)

        container.setLoading(false)
        waitForAnimations(DotPresence.exitDuration + 0.25)
        XCTAssertNil(skeletonLoader(in: container), "It leaves the hierarchy so its shimmer stops")
    }

    /// RR-566: the surface opens and stays open on its loader when the board
    /// never answers; it never waits on the load.
    func testRevealOpensFullyWhileTheBoardNeverLoads() throws {
        let (panel, container) = makeRevealPanel(startsLoading: true)
        defer { panel.orderOut(nil) }

        let expanded = expectation(description: "Surface expanded")
        let completed = expectation(description: "Reveal completed")
        container.animateReveal(
            firstMotion: {},
            surfaceExpanded: { expanded.fulfill() },
            completion: { completed.fulfill() }
        )
        wait(for: [expanded, completed], timeout: BoardRevealTransitionTiming.revealDeadline + 2)

        XCTAssertTrue(container.isRevealExpanded)
        XCTAssertNotNil(skeletonLoader(in: container), "The loading board shows its loader")
    }

    /// RR-566: should the surface animation not finish, the deadline sets the
    /// surface fully open, once, so the reveal can never stop halfway.
    func testRevealDeadlineOpensTheSurfaceWhenItsAnimationHasNotFinished() throws {
        let (panel, container) = makeRevealPanel(startsLoading: true)
        defer { panel.orderOut(nil) }
        var expansions = 0
        let started = CACurrentMediaTime()
        var expandedAfter: CFTimeInterval?

        container.animateReveal(
            firstMotion: {},
            surfaceExpanded: {
                expansions += 1
                expandedAfter = expandedAfter ?? CACurrentMediaTime() - started
            },
            deadline: 0.05,
            completion: {}
        )
        waitForAnimations(0.15)
        XCTAssertEqual(expansions, 1, "The deadline opened the surface")
        XCTAssertTrue(container.isRevealExpanded)
        if !RelayLayerMotion.reduceMotion {
            XCTAssertLessThan(try XCTUnwrap(expandedAfter), WorkspaceMotion.openWiden.duration)
        }

        // The animation that finishes later does not expand it again.
        waitForAnimations(BoardRevealTransitionTiming.revealDeadline + 0.25)
        XCTAssertEqual(expansions, 1)
    }

    /// RR-566: a close from any point of the reveal retires its deadline, so
    /// the surface never springs open again while it closes.
    func testDismissDuringTheRevealRetiresItsDeadline() {
        let (panel, container) = makeRevealPanel(startsLoading: true)
        defer { panel.orderOut(nil) }
        var expansions = 0

        container.animateReveal(
            firstMotion: {},
            surfaceExpanded: { expansions += 1 },
            deadline: 0.1,
            completion: {}
        )
        let dismissed = expectation(description: "Dismissed mid-reveal")
        container.animateDismiss { dismissed.fulfill() }
        wait(for: [dismissed], timeout: BoardRevealTransitionTiming.dismissAnimationDuration + 2)
        waitForAnimations(0.3)

        XCTAssertEqual(expansions, RelayLayerMotion.reduceMotion ? 1 : 0)
        XCTAssertTrue(container.isPreparedForOpening || RelayLayerMotion.reduceMotion,
                      "Closed back to the notch, ready to open again")
    }

    /// RR-596: on every frame of the close the content is clipped to the
    /// surface's shape, so content still fading out is cropped at its edge,
    /// and the content itself never moves or resizes with the clip.
    func testContentIsCroppedToTheSurfaceOnEveryFrameOfTheClose() throws {
        let frame = CGRect(x: 0, y: 0, width: 1_200, height: 700)
        let content = NSView(frame: CGRect(origin: .zero, size: frame.size))
        let panel = BoardOverlayPanel()
        panel.setFrame(frame, display: false)
        let container = BoardRevealContainerView(
            frame: CGRect(origin: .zero, size: frame.size),
            contentView: content,
            displayGeometry: NotchStatusDisplayGeometry(screenFrame: frame),
            startsLoading: false
        )
        panel.contentView = container
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        container.layoutSubtreeIfNeeded()

        let contentContainer = try XCTUnwrap(content.superview)
        let clip = try XCTUnwrap(contentContainer.superview)
        XCTAssertTrue(clip.superview === container)
        XCTAssertEqual(clip.layer?.masksToBounds, true)
        let plan = BoardRevealTransitionPlanner.plan(for: frame)
        XCTAssertEqual(clip.frame, plan.compactFrame, "Closed, the clip is the notch surface")

        let revealed = expectation(description: "Revealed")
        container.animateReveal { revealed.fulfill() }
        wait(for: [revealed], timeout: 5)
        waitForAnimations(BoardRevealTransitionTiming.contentRevealDuration + 0.1)
        XCTAssertEqual(clip.frame, plan.expandedFrame, "Open, the clip is the whole surface")
        XCTAssertEqual(clip.layer?.cornerRadius, 0, "At rest the clip is a plain rectangle")

        func contentFrameInContainer() -> CGRect {
            contentContainer.convert(contentContainer.bounds, to: container)
        }
        let restingContentFrame = contentFrameInContainer()
        XCTAssertEqual(restingContentFrame, CGRect(origin: .zero, size: frame.size))

        // The surface draws through its mask's path, so on every frame the
        // clip must be that shape's frame.
        let surfaceMask = try XCTUnwrap(container.subviews.first?.layer?.mask as? CAShapeLayer)
        var samples: [(clip: CGRect, surface: CGRect, content: CGRect)] = []
        let sampler = Timer(timeInterval: 1.0 / 120.0, repeats: true) { _ in
            samples.append((
                clip.frame,
                surfaceMask.path?.boundingBoxOfPath ?? .null,
                contentFrameInContainer()
            ))
        }
        RunLoop.main.add(sampler, forMode: .common)
        let dismissed = expectation(description: "Dismissed")
        container.animateDismiss { dismissed.fulfill() }
        wait(for: [dismissed], timeout: BoardRevealTransitionTiming.dismissAnimationDuration + 2)
        sampler.invalidate()

        XCTAssertFalse(samples.isEmpty)
        for sample in samples {
            XCTAssertEqual(sample.content, restingContentFrame, "The clip never moves the content")
        }
        // While it lifts, the surface is a rounded-bottom rectangle filling
        // the mask's path, which the clip must match exactly.
        let lifting = samples.filter {
            $0.surface.height > plan.fullWidthFrame.height + 1
                && $0.surface.height < plan.expandedFrame.height - 1
        }
        for sample in lifting {
            XCTAssertEqual(sample.clip.minX, sample.surface.minX, accuracy: 0.01)
            XCTAssertEqual(sample.clip.minY, sample.surface.minY, accuracy: 0.01)
            XCTAssertEqual(sample.clip.width, sample.surface.width, accuracy: 0.01)
            XCTAssertEqual(sample.clip.height, sample.surface.height, accuracy: 0.01,
                           "The content is cropped at the lifting surface's edge")
        }
        if !RelayLayerMotion.reduceMotion {
            XCTAssertFalse(lifting.isEmpty, "Sampled the surface as it lifts")
            XCTAssertEqual(clip.frame, plan.compactFrame, "The clip closes with the surface")
        }
    }

    private func makeRevealPanel(startsLoading: Bool) -> (BoardOverlayPanel, BoardRevealContainerView) {
        let frame = CGRect(x: 0, y: 0, width: 1_200, height: 700)
        let panel = BoardOverlayPanel()
        panel.setFrame(frame, display: false)
        let container = BoardRevealContainerView(
            frame: CGRect(origin: .zero, size: frame.size),
            contentView: NSView(frame: CGRect(origin: .zero, size: frame.size)),
            displayGeometry: NotchStatusDisplayGeometry(screenFrame: frame),
            startsLoading: startsLoading
        )
        panel.contentView = container
        panel.orderFrontRegardless()
        container.layoutSubtreeIfNeeded()
        return (panel, container)
    }

    private func skeletonLoader(in view: NSView) -> SkeletonLoaderView? {
        for subview in view.subviews {
            if let loader = subview as? SkeletonLoaderView { return loader }
            if let found = skeletonLoader(in: subview) { return found }
        }
        return nil
    }

    func testWorkspaceFirstMotionBudgetIsSeparateFromDismissDuration() {
        XCTAssertEqual(BoardRevealTransitionTiming.firstMotionBudget, 0.10)
        XCTAssertEqual(BoardRevealTransitionTiming.contentHideDuration, 0.22 * RelayMotion.durationScale)
        XCTAssertEqual(
            BoardRevealTransitionTiming.dismissAnimationDuration,
            max(BoardRevealTransitionTiming.contentHideDuration, WorkspaceMotion.closeLift.duration)
                + WorkspaceMotion.closeNarrow.duration,
            accuracy: 0.001
        )
        XCTAssertGreaterThan(BoardRevealTransitionTiming.dismissAnimationDuration, 0.25)
    }

    private func hasRelayBlurFilter(_ layer: CALayer) -> Bool {
        layer.filters?.contains { ($0 as? CIFilter)?.name == RelayLayerMotion.blurFilterName } ?? false
    }

    private func waitForAnimations(_ duration: TimeInterval) {
        let settled = expectation(description: "Animations settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { settled.fulfill() }
        wait(for: [settled], timeout: duration + 2)
    }
}
