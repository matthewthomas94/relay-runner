import AppKit
import CoreImage
import XCTest
@testable import relay_runner

@MainActor
final class TranscriptionPillScrollTests: XCTestCase {
    private let longBody = Array(
        repeating: "A long response line that must remain available for manual scrolling.",
        count: 20
    ).joined(separator: "\n")

    func testCommandPillsRemainTextOnly() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let controllerSource = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Overlay/OverlayController.swift"),
            encoding: .utf8
        )
        let pillSource = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Overlay/TranscriptionPill.swift"),
            encoding: .utf8
        )

        XCTAssertFalse(controllerSource.contains("keycap:"))
        XCTAssertFalse(pillSource.contains("TranscriptionPillKeycap"))
        XCTAssertFalse(pillSource.contains("NSHostingView"))
    }

    func testMountedOverlayHitTestingRoutesTitleBodyAndTrailingEdgeScrollToPill() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }

        mounted.panel.ignoresMouseEvents = false
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let bodyContainer = try XCTUnwrap(bodyLabel.superview)
        let initialY = bottomY(bodyLabel)

        let hitPoints = [
            NSPoint(x: mounted.pill.bounds.midX, y: mounted.pill.bounds.maxY - 24),
            mounted.pill.convert(
                NSPoint(x: bodyContainer.bounds.midX, y: bodyContainer.bounds.midY),
                from: bodyContainer
            ),
            NSPoint(x: mounted.pill.bounds.maxX - 30, y: mounted.pill.bounds.midY),
        ]

        for point in hitPoints {
            let windowPoint = mounted.pill.convert(point, to: mounted.root)
            XCTAssertTrue(mounted.root.hitTest(windowPoint) === mounted.pill)
        }

        let event = try makeScrollEvent(deltaY: 1, units: .line)
        let bodyPoint = mounted.pill.convert(hitPoints[1], to: mounted.root)
        mounted.root.hitTest(bodyPoint)?.scrollWheel(with: event)

        XCTAssertGreaterThan(bottomY(bodyLabel), initialY + 1)
    }

    func testPreciseAndLineDeltasTraverseAndClampFullRange() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let container = try XCTUnwrap(bodyLabel.superview)
        let minY = container.frame.height - bodyLabel.frame.height

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 8, units: .pixel))
        XCTAssertEqual(bottomY(bodyLabel), minY + 8, accuracy: 0.01)

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 1, units: .line))
        XCTAssertGreaterThan(bottomY(bodyLabel), minY + 9)

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 10_000, units: .pixel))
        XCTAssertEqual(bottomY(bodyLabel), 0, accuracy: 0.01)

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: -10_000, units: .pixel))
        XCTAssertEqual(bottomY(bodyLabel), minY, accuracy: 0.01)
    }

    func testLongPlaybackProgressRemainsCompleteAndScrollableAtPillWidth() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let completeProgress = Array(
            repeating: "I am separating the real-world evidence requirements from local checks.",
            count: 8
        ).joined(separator: " ") + " COMPLETE-END"

        mounted.pill.showFull(
            title: "Double tap Control to cancel",
            body: completeProgress,
            theme: .tts,
            animated: false
        )

        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let container = try XCTUnwrap(bodyLabel.superview)
        XCTAssertEqual(bodyLabel.stringValue, completeProgress)
        XCTAssertTrue(bodyLabel.stringValue.hasSuffix("COMPLETE-END"))
        XCTAssertFalse(bodyLabel.cell?.truncatesLastVisibleLine ?? true)
        XCTAssertGreaterThan(bodyLabel.frame.height, container.frame.height)
        XCTAssertNotNil(mounted.pill.manualScrollFrameOnScreen())
    }

    func testActivePlaybackReplacementRemovesStaleShortBodyAtPillWidth() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let completeResponse = Array(
            repeating: "The current utterance keeps its complete validated display text.",
            count: 10
        ).joined(separator: " ")

        mounted.pill.showFull(
            title: "Double tap Control to cancel",
            body: "bounded final",
            theme: .tts,
            animated: false
        )
        mounted.pill.showFull(
            title: "Double tap Control to cancel",
            body: completeResponse,
            theme: .tts,
            animated: false
        )

        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        XCTAssertEqual(bodyLabel.stringValue, completeResponse)
        XCTAssertFalse(bodyLabel.stringValue.contains("bounded final"))
        XCTAssertFalse(bodyLabel.cell?.truncatesLastVisibleLine ?? true)
    }

    func testNewWaitingResponseSurvivesAnOlderHideCompletion() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let bodyContainer = try XCTUnwrap(bodyLabel.superview)

        mounted.pill.hide(animated: true)
        mounted.pill.showFull(
            title: "Double tap Option to play",
            body: "Fresh response.",
            theme: .tts,
            animated: false
        )
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        XCTAssertEqual(bodyLabel.stringValue, "Fresh response.")
        XCTAssertGreaterThan(mounted.pill.alphaValue, 0.99)
        XCTAssertFalse(bodyContainer.isHidden)
        XCTAssertGreaterThan(bodyContainer.alphaValue, 0.99)
    }

    func testMouseAndNaturalTrackpadDeltasNormalizeInExpectedDirection() {
        XCTAssertEqual(
            TranscriptionPill.manualScrollDelta(
                scrollingDeltaY: 2,
                directionInvertedFromDevice: false,
                hasPreciseScrollingDeltas: false,
                lineHeight: 18
            ),
            36
        )
        XCTAssertEqual(
            TranscriptionPill.manualScrollDelta(
                scrollingDeltaY: -7,
                directionInvertedFromDevice: true,
                hasPreciseScrollingDeltas: true,
                lineHeight: 18
            ),
            7
        )
    }

    func testSelectivePanelInterceptionOnlyClaimsScrollablePillFrame() {
        let frame = NSRect(x: 100, y: 100, width: 460, height: 160)

        XCTAssertFalse(OverlayController.shouldIgnoreMouseEvents(
            at: NSPoint(x: frame.midX, y: frame.midY),
            manualScrollFrame: frame
        ))
        XCTAssertTrue(OverlayController.shouldIgnoreMouseEvents(
            at: NSPoint(x: frame.maxX + 1, y: frame.midY),
            manualScrollFrame: frame
        ))
        XCTAssertTrue(OverlayController.shouldIgnoreMouseEvents(
            at: NSPoint(x: frame.midX, y: frame.midY),
            manualScrollFrame: nil
        ))
    }

    func testManualScrollCancelsPendingTeleprompterAndSurvivesSameMessageTransitions() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 24, units: .pixel))
        let selectedY = bottomY(bodyLabel)

        mounted.pill.showFull(
            title: "Preparing speech…",
            body: longBody,
            theme: .tts,
            animated: false
        )
        mounted.pill.showFull(
            title: "Playing…",
            body: longBody,
            theme: .tts,
            animated: false
        )
        XCTAssertEqual(bottomY(bodyLabel), selectedY, accuracy: 0.01)

        RunLoop.main.run(until: Date().addingTimeInterval(1.1))
        XCTAssertEqual(bottomY(bodyLabel), selectedY, accuracy: 0.01)
    }

    /// The reply's scroll runs in Core Animation, so a busy main thread
    /// cannot make it shake (user, 2026-12-20), and a re-layout of the same
    /// reply carries on from where it shows.
    func testTeleprompterRunsInCoreAnimationAndContinuesFromWhereItShows() throws {
        // The overlay's content view is layer-backed, as in the app.
        let mounted = mountLongPill(layerBacked: true)
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let start = bottomY(bodyLabel)
        XCTAssertLessThan(start, -10, "The long reply starts at its top")

        RunLoop.main.run(until: Date().addingTimeInterval(1.3))
        let layer = try XCTUnwrap(bodyLabel.layer)
        XCTAssertNotNil(layer.animation(forKey: "teleprompter"), "The scroll is a Core Animation animation")
        XCTAssertEqual(bottomY(bodyLabel), 0, accuracy: 0.01, "The model sits at the end it scrolls to")

        mounted.pill.showFull(title: "Playing…", body: longBody, theme: .tts, animated: false)
        let held = bottomY(bodyLabel)
        XCTAssertGreaterThan(held, start, "The re-layout keeps the scrolled place")
        XCTAssertLessThan(held, 0, "and does not jump to the end")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNotNil(layer.animation(forKey: "teleprompter"), "The scroll carries on without a new pause")
    }

    func testManualScrollSurvivesStreamingPreviewGrowth() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 40, units: .pixel))
        let readingTop = topY(bodyLabel)

        mounted.pill.showFull(
            title: "Playing…",
            body: longBody + "\nMore streamed text arriving.",
            theme: .tts,
            animated: false
        )
        XCTAssertEqual(topY(bodyLabel), readingTop, accuracy: 0.01)
        XCTAssertNotNil(mounted.pill.manualScrollFrameOnScreen())
    }

    func testOverflowingBodyFadesInsteadOfHardCropping() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let mask = try XCTUnwrap(bodyLabel.superview?.layer?.mask as? CAGradientLayer)

        // At the start only the bottom edge hides text.
        XCTAssertEqual(edgeAlphas(mask).top, 1, accuracy: 0.01)
        XCTAssertEqual(edgeAlphas(mask).bottom, 0, accuracy: 0.01)

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 40, units: .pixel))
        XCTAssertEqual(edgeAlphas(mask).top, 0, accuracy: 0.01)
        XCTAssertEqual(edgeAlphas(mask).bottom, 0, accuracy: 0.01)

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: -10_000, units: .pixel))
        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 10_000, units: .pixel))
        XCTAssertEqual(edgeAlphas(mask).top, 0, accuracy: 0.01)
        XCTAssertEqual(edgeAlphas(mask).bottom, 1, accuracy: 0.01)
    }

    func testGrowingBodyHangsFromTheTopSoTheTopLineIsNeverClipped() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        mounted.pill.showFull(title: "Listening", body: "One line", theme: .stt, animated: false)
        mounted.pill.showFull(
            title: "Listening",
            body: "One line that keeps going until the dictation wraps onto a second line of the pill",
            theme: .stt,
            animated: true
        )
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let container = try XCTUnwrap(bodyLabel.superview)
        // While the container animates taller, a top-anchored label keeps its
        // first line in place and the new line appears at the bottom.
        XCTAssertTrue(container.isFlipped)
        XCTAssertEqual(bodyLabel.frame.minY, 0, accuracy: 0.01)
        XCTAssertEqual(bodyLabel.frame.height, container.frame.height, accuracy: 0.01)
    }

    func testAnimatedShortBodyMaskCoversItsTargetSize() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        mounted.pill.showCompact(title: "Thinking…", theme: .tts, animated: false)
        mounted.pill.showFull(title: "Response ready…", body: "Short body", theme: .tts, animated: true)
        // Land mid-way through the blur-in, while the container is still resizing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))
        let mask = try XCTUnwrap(bodyLabel.superview?.layer?.mask as? CAGradientLayer)
        // The mask must cover the text even before the container finishes animating.
        XCTAssertGreaterThanOrEqual(mask.frame.height + 0.5, bodyLabel.frame.height)
        XCTAssertEqual(edgeAlphas(mask).top, 1, accuracy: 0.01)
        XCTAssertEqual(edgeAlphas(mask).bottom, 1, accuracy: 0.01)
    }

    func testReplyStackPeeksAboveFullPillOnly() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let height = mounted.pill.frame.height

        mounted.pill.setStackDepth(5)
        XCTAssertEqual(mounted.pill.stackDepth, 3)
        XCTAssertEqual(mounted.pill.queuedReplyCount, 5)
        XCTAssertEqual(mounted.pill.frame.height, height + 3 * TranscriptionPill.stackPeek, accuracy: 0.01)

        mounted.pill.setStackDepth(1)
        XCTAssertEqual(mounted.pill.frame.height, height + TranscriptionPill.stackPeek, accuracy: 0.01)

        mounted.pill.showCompact(title: "Thinking…", theme: .tts, animated: false)
        let compactHeight = mounted.pill.frame.height
        mounted.pill.setStackDepth(2)
        XCTAssertEqual(mounted.pill.frame.height, compactHeight, accuracy: 0.01)
    }

    /// RR-464: the stack shows `min(queued, 3)` cards and keeps the true count.
    func testReplyStackClampsToThreeCardsAndKeepsTheQueuedCount() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        for (queued, shown) in [(0, 0), (1, 1), (2, 2), (3, 3), (5, 3), (50, 3), (-1, 0)] {
            mounted.pill.setStackDepth(queued)
            XCTAssertEqual(mounted.pill.stackDepth, shown, "queued \(queued)")
            XCTAssertEqual(mounted.pill.queuedReplyCount, max(0, queued), "queued \(queued)")
        }
    }

    func testThreeStackedCardsFanOutAtTheirPeekPositions() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let width = mounted.pill.frame.width
        mounted.pill.setStackDepth(3)

        let cards = mounted.pill.subviews
            .filter { view in
                (view.layer?.filters ?? []).contains { ($0 as? CIFilter)?.name == "stackBlur" }
            }
            .sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(cards.count, TranscriptionPill.maxStackCards)
        for (index, card) in cards.enumerated() {
            let inset = TranscriptionPill.stackInsets[index]
            XCTAssertFalse(card.isHidden, "card \(index)")
            XCTAssertEqual(card.frame.minY, CGFloat(index + 1) * TranscriptionPill.stackPeek, accuracy: 0.001)
            XCTAssertEqual(card.frame.minX, inset, accuracy: 0.001)
            XCTAssertEqual(card.frame.width, width - inset * 2, accuracy: 0.001)
            let entrance = try XCTUnwrap(card.layer?.animation(forKey: "stackScale") as? CABasicAnimation)
            let contracted = try XCTUnwrap((entrance.fromValue as? NSValue)?.caTransform3DValue)
            XCTAssertEqual(contracted.m11, RelayMotion.Style.surface.hiddenScale, accuracy: 0.001)
        }
        XCTAssertEqual(
            TranscriptionPill.stackAlphas,
            TranscriptionPill.stackAlphas.sorted(by: >),
            "Farther cards are fainter"
        )
    }

    func testReplyStackScalesAtItsPeekPositionInBothDirections() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        mounted.pill.setStackDepth(1)
        let card = try XCTUnwrap(mounted.pill.subviews.first {
            $0.layer?.animation(forKey: "stackScale") != nil
        })
        let entrance = try XCTUnwrap(card.layer?.animation(forKey: "stackScale") as? CABasicAnimation)
        let contracted = try XCTUnwrap((entrance.fromValue as? NSValue)?.caTransform3DValue)
        XCTAssertEqual(contracted.m11, RelayMotion.Style.surface.hiddenScale, accuracy: 0.001)
        XCTAssertEqual(card.frame.minY, TranscriptionPill.stackPeek, accuracy: 0.001)

        mounted.pill.setStackDepth(0)
        let exit = try XCTUnwrap(card.layer?.animation(forKey: "stackScale") as? CABasicAnimation)
        let hidden = try XCTUnwrap((exit.toValue as? NSValue)?.caTransform3DValue)
        XCTAssertEqual(hidden.m11, RelayMotion.Style.surface.hiddenScale, accuracy: 0.001)
        XCTAssertEqual(card.frame.minY, TranscriptionPill.stackPeek, accuracy: 0.001)
    }

    func testNewMessageResetsToTopAndNonScrollableStatesPassThrough() throws {
        let mounted = mountLongPill()
        defer { mounted.close() }
        let bodyLabel = try XCTUnwrap(bodyLabel(in: mounted.pill))

        mounted.pill.scrollWheel(with: try makeScrollEvent(deltaY: 40, units: .pixel))
        mounted.pill.showFull(
            title: "Response ready…",
            body: "New response\n" + longBody,
            theme: .tts,
            animated: false
        )
        let container = try XCTUnwrap(bodyLabel.superview)
        XCTAssertEqual(
            bottomY(bodyLabel),
            container.frame.height - bodyLabel.frame.height,
            accuracy: 0.01
        )

        mounted.pill.showCompact(title: "Thinking…", theme: .tts, animated: false)
        XCTAssertNil(mounted.pill.manualScrollFrameOnScreen())

        mounted.pill.showFull(title: "Response ready…", body: "Short body", theme: .tts, animated: false)
        XCTAssertNil(mounted.pill.manualScrollFrameOnScreen())

        mounted.pill.showFull(title: "Recording", body: longBody, theme: .stt, animated: false)
        XCTAssertNil(mounted.pill.manualScrollFrameOnScreen())
    }

    func testHiddenDetachedAndResizedPillsDoNotLeaveInteractiveFrame() {
        let mounted = mountLongPill()
        XCTAssertNotNil(mounted.pill.manualScrollFrameOnScreen())

        mounted.panel.orderOut(nil)
        XCTAssertNil(mounted.pill.manualScrollFrameOnScreen())

        mounted.panel.orderFrontRegardless()
        mounted.panel.setFrame(
            NSRect(x: 500, y: 300, width: 900, height: 600),
            display: false
        )
        mounted.root.frame = NSRect(origin: .zero, size: mounted.panel.frame.size)
        mounted.pill.showFull(title: "Playing…", body: longBody, theme: .tts, animated: false)
        XCTAssertNotNil(mounted.pill.manualScrollFrameOnScreen())

        mounted.pill.removeFromSuperview()
        XCTAssertNil(mounted.pill.manualScrollFrameOnScreen())
        mounted.close()
    }

    private func mountLongPill(layerBacked: Bool = false) -> (panel: OverlayPanel, root: NSView, pill: TranscriptionPill, close: () -> Void) {
        _ = NSApplication.shared
        let panel = OverlayPanel()
        panel.setFrame(NSRect(x: 100, y: 100, width: 800, height: 500), display: false)
        let root = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        root.wantsLayer = layerBacked
        panel.contentView = root
        let pill = TranscriptionPill(frame: .zero)
        root.addSubview(pill)
        pill.showFull(
            title: "Response ready…",
            body: longBody,
            theme: .tts,
            animated: false
        )
        panel.orderFrontRegardless()
        return (panel, root, pill, {
            pill.hide(animated: false)
            panel.orderOut(nil)
        })
    }

    private func edgeAlphas(_ mask: CAGradientLayer) -> (top: CGFloat, bottom: CGFloat) {
        let colors = (mask.colors as? [CGColor]) ?? []
        return (colors.first?.alpha ?? -1, colors.last?.alpha ?? -1)
    }

    /// The label's bottom, measured up from the bottom of its (flipped) container.
    private func bottomY(_ label: NSView) -> CGFloat {
        (label.superview?.bounds.height ?? 0) - label.frame.maxY
    }

    /// The label's top, measured up from the bottom of its container.
    private func topY(_ label: NSView) -> CGFloat {
        bottomY(label) + label.frame.height
    }

    private func bodyLabel(in pill: TranscriptionPill) -> NSTextField? {
        descendants(of: pill)
            .compactMap { $0 as? NSTextField }
            .first { $0.maximumNumberOfLines == 0 }
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func makeScrollEvent(
        deltaY: Int32,
        units: CGScrollEventUnit
    ) throws -> NSEvent {
        let cgEvent = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: units,
            wheelCount: 1,
            wheel1: deltaY,
            wheel2: 0,
            wheel3: 0
        ))
        return try XCTUnwrap(NSEvent(cgEvent: cgEvent))
    }
}
