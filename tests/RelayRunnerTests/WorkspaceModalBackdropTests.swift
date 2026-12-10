import AppKit
import XCTest
@testable import relay_runner

final class WorkspaceModalBackdropTests: XCTestCase {
    func testAGraphicalDialogShowsTheWorkspaceModalBackdropUnlessATicketModalAlreadyDoes() {
        let dialog = ProgramWorkspaceModalPresentation.resolve(
            showsTicketDetail: false, showsCreateTicket: false, showsEditTicket: false,
            showsSpikeFollowup: false, showsDialog: true, viewportHeight: 2000
        )
        XCTAssertEqual(dialog.modalKind, .dialog)
        XCTAssertTrue(dialog.isVisible)
        XCTAssertEqual(dialog.surfaceHeight, ProgramBoardBackdropStyle.backdropHeight)

        let overDetail = ProgramWorkspaceModalPresentation.resolve(
            showsTicketDetail: true, showsCreateTicket: false, showsEditTicket: false,
            showsSpikeFollowup: false, showsDialog: true, viewportHeight: 2000
        )
        XCTAssertEqual(overDetail.modalKind, .ticketDetail)
    }

    func testSpeechThemesAreUnchanged() {
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.baseHue, 0.04, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.baseSaturation, 0.95, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.fieldFraction, 0.32, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.baseHighlight.r, 1.000, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.baseHighlight.g, 0.965, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.stt.baseHighlight.b, 0.900, accuracy: 0.001)

        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.baseHue, 0.68, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.baseSaturation, 0.80, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.fieldFraction, 0.44, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.baseHighlight.r, 0.992, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.baseHighlight.g, 0.918, accuracy: 0.001)
        XCTAssertEqual(ParticleFieldRenderer.Theme.tts.baseHighlight.b, 0.859, accuracy: 0.001)

    }

    func testPresentationCoversEveryWorkspaceModalBelowModalContent() {
        let none = presentation()
        let modalPresentations = [
            presentation(showsTicketDetail: true),
            presentation(showsCreateTicket: true),
            presentation(showsEditTicket: true),
            presentation(showsSpikeFollowup: true),
            presentation(showsHistory: true),
            presentation(showsCreateDigest: true),
        ]

        XCTAssertFalse(none.isVisible)
        XCTAssertTrue(modalPresentations.allSatisfy(\.isVisible))
        XCTAssertEqual(ProgramWorkspaceModalBackdropStyle.backgroundBlurRadius, 6)
        XCTAssertEqual(ProgramWorkspaceModalBackdropStyle.backdropOpacity, 0.55)
        XCTAssertEqual(modalPresentations[0].backdropOpacity, 0.55)
        XCTAssertFalse(modalPresentations[0].allowsHitTesting)
        XCTAssertLessThan(modalPresentations[0].layerZIndex, modalPresentations[0].modalContentZIndex)
        XCTAssertEqual(modalPresentations[0].surfaceHeight, ProgramBoardBackdropStyle.backdropHeight)
        XCTAssertEqual(modalPresentations.map(\.modalKind), [
            .ticketDetail,
            .createTicket,
            .editTicket,
            .spikeFollowup,
            .history,
            .createDigest,
        ])

        let shortScreen = presentation(showsCreateTicket: true, viewportHeight: 320)
        XCTAssertEqual(shortScreen.surfaceHeight, 320)
        XCTAssertEqual(
            ProgramBoardBackdropStyle.bottomCornerRadius,
            BoardRevealTransitionPlanner.expandedSurfaceCornerRadius
        )
    }

    func testModalBackdropIsAPlainDimOverTheBlurredBoardAndModalLayerOwnsBackgroundDismissal() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = root.appendingPathComponent("Sources/relay-runner/Board/ProgramBoardOverlayView.swift")
        let contents = try String(contentsOf: source, encoding: .utf8)
        let backdropStart = try XCTUnwrap(contents.range(of: "private struct ProgramWorkspaceModalDimLayer: View"))
        let backdropEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramBoardModalLayer", range: backdropStart.upperBound..<contents.endIndex)
        )
        let backdrop = String(contents[backdropStart.lowerBound..<backdropEnd.lowerBound])

        // RR-599: a dim and nothing else; no dot matrix, no tinted material.
        XCTAssertFalse(backdrop.contains("Material"))
        XCTAssertFalse(backdrop.contains("Representable"))
        XCTAssertFalse(contents.contains("DotMatrix"))
        XCTAssertTrue(backdrop.contains(".fill(Color.black.opacity(presentation.backdropOpacity))"))
        XCTAssertTrue(contents.contains(".blur(radius: backgroundBlurRadius)"))
        XCTAssertTrue(backdrop.contains(".allowsHitTesting(presentation.allowsHitTesting)"))

        let modalStart = try XCTUnwrap(contents.range(of: "private struct ProgramBoardModalLayer<Content: View>"))
        let modalEnd = try XCTUnwrap(
            contents.range(of: "private struct ProgramColumnFramesKey", range: modalStart.upperBound..<contents.endIndex)
        )
        let modalLayer = String(contents[modalStart.lowerBound..<modalEnd.lowerBound])
        XCTAssertTrue(modalLayer.contains("ProgramWorkspaceModalClickCatcher(onDismiss: onDismiss)"))
        XCTAssertTrue(contents.contains(".allowsHitTesting(!modalPresentation.isVisible)"))
    }

    func testModalMotionUsesRelaySurfaceAndEasedChange() {
        XCTAssertEqual(ProgramWorkspaceModalMotion.panelStyle, .surface)
        XCTAssertEqual(ProgramWorkspaceModalMotion.animation(reduceMotion: false), RelayMotion.change)
        XCTAssertEqual(
            ProgramWorkspaceModalMotion.animation(reduceMotion: true),
            RelayMotion.change(reduceMotion: true)
        )
    }

    func testModalBackdropHitViewConsumesFullClickBeforeDismissingOnce() throws {
        var dismissCount = 0
        let hitView = WorkspaceModalBackdropHitView {
            dismissCount += 1
        }
        hitView.frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: CGPoint(x: 80, y: 60),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))

        XCTAssertTrue(hitView.hitTest(CGPoint(x: 80, y: 60)) === hitView)
        XCTAssertNil(hitView.hitTest(CGPoint(x: 220, y: 60)))
        XCTAssertTrue(hitView.acceptsFirstMouse(for: event))
        hitView.mouseDown(with: event)
        XCTAssertEqual(dismissCount, 0)
        hitView.mouseUp(with: event)
        XCTAssertEqual(dismissCount, 1)
    }

    private func presentation(
        showsTicketDetail: Bool = false,
        showsCreateTicket: Bool = false,
        showsEditTicket: Bool = false,
        showsSpikeFollowup: Bool = false,
        showsHistory: Bool = false,
        showsCreateDigest: Bool = false,
        viewportHeight: CGFloat = ProgramBoardBackdropStyle.backdropHeight + 100
    ) -> ProgramWorkspaceModalPresentation {
        ProgramWorkspaceModalPresentation.resolve(
            showsTicketDetail: showsTicketDetail,
            showsCreateTicket: showsCreateTicket,
            showsEditTicket: showsEditTicket,
            showsSpikeFollowup: showsSpikeFollowup,
            showsHistory: showsHistory,
            showsCreateDigest: showsCreateDigest,
            viewportHeight: viewportHeight
        )
    }
}
