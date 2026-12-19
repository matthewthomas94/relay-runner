import AppKit
import CoreImage
import SwiftUI
import XCTest
@testable import relay_runner

final class SettingsAgentCardTests: XCTestCase {
    /// RR-522: four cards in table order, named from the agent definition,
    /// whatever voice is selected.
    func testCardsNameEachAgentFromItsDefinitionInTableOrder() {
        var agents = AgentsConfig()
        agents.puck.work_style = .direct
        agents.george.work_style = .orchestrated
        let cards = SettingsAgentPresentation.cards(
            statuses: SessionAgent.statuses(liveContextIDs: [], activeContextID: nil),
            agents: agents,
            state: .idle,
            hasWorkingProgress: false
        )
        XCTAssertEqual(cards.map(\.name), ["Puck", "Isabella", "George", "Sky"])
        XCTAssertEqual(cards.map(\.workStyle), [.direct, .auto, .orchestrated, .auto])
        let source = try? String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/relay-runner/Settings/SettingsWindow.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(source?.contains("voiceName") ?? true)
    }

    func testStatusLinesForStoppedActiveAndBackgroundAgents() {
        let general = AssistantSessionContext.general
        let live = [SessionAgent.puck, .george].map { agent -> String in
            var context = general
            context.tab = agent.tab
            return context.id
        }
        let statuses = SessionAgent.statuses(liveContextIDs: live, activeContextID: live[1])
        func status(_ state: OverlayState, working: Bool = false) -> [String] {
            SettingsAgentPresentation.cards(
                statuses: statuses, agents: AgentsConfig(), state: state, hasWorkingProgress: working
            ).map(\.status)
        }
        // Puck runs in the background, George is active, Isabella and Sky are stopped.
        XCTAssertEqual(status(.idle), ["Standing by", "Not running", "Standing by", "Not running"])
        XCTAssertEqual(status(.idle, working: true), ["Standing by", "Not running", "Working", "Not running"])
        XCTAssertEqual(status(.speaking), ["Standing by", "Not running", "Responding", "Not running"])
        XCTAssertEqual(status(.processing)[2], "Thinking")
        XCTAssertEqual(
            SettingsAgentPresentation.cards(statuses: statuses, agents: AgentsConfig(), state: .idle, hasWorkingProgress: false)
                .map(\.isActive),
            [false, false, true, false]
        )
        // The orb moves by the same rules: only the active agent follows the overlay.
        func activity(_ state: OverlayState, working: Bool = false) -> [ParticleFieldRenderer.OrbActivity] {
            SettingsAgentPresentation.cards(
                statuses: statuses, agents: AgentsConfig(), state: state, hasWorkingProgress: working
            ).map(\.activity)
        }
        XCTAssertEqual(activity(.idle), [.standingBy, .stopped, .standingBy, .stopped])
        XCTAssertEqual(activity(.idle, working: true)[2], .thinking)
        XCTAssertEqual(activity(.recording)[2], .listening)
        XCTAssertEqual(activity(.processing)[2], .thinking)
        XCTAssertEqual(activity(.speaking)[2], .responding)
        // Nothing running: every card is stopped, even while the overlay listens.
        let stopped = SessionAgent.statuses(liveContextIDs: [], activeContextID: nil)
        XCTAssertEqual(
            SettingsAgentPresentation.cards(statuses: stopped, agents: AgentsConfig(), state: .listening, hasWorkingProgress: false)
                .map(\.status),
            Array(repeating: "Not running", count: 4)
        )
    }

    /// Each card shows what its agent last said it was working on, or its
    /// last project until it has said; an agent that has never had a
    /// session shows nothing.
    func testCardsShowEachAgentsWorkOrItsLastProject() throws {
        func binding(_ context: AssistantSessionContext, _ agent: SessionAgent, at seconds: TimeInterval)
            -> AssistantSessionStore.Binding {
            AssistantSessionStore.Binding(
                context: context.inTab(agent.tab), provider: "claude", model: "", transportSessionID: nil,
                nativeSessionID: nil, transcriptPath: nil, lifecycle: .saved,
                lastActivity: Date(timeIntervalSince1970: seconds), activeRunIDs: [], pendingIntentIDs: []
            )
        }
        let relay = AssistantSessionContext(kind: .project, projectID: "a", repositoryPath: "/tmp/dev/relay-runner")
        let cad = AssistantSessionContext(kind: .project, projectID: "b", repositoryPath: "/tmp/dev/cad-engine")
        let projects = SettingsAgentPresentation.lastProjects(bindings: [
            binding(relay, .puck, at: 10), binding(.general, .puck, at: 30), binding(cad, .puck, at: 20),
            binding(cad, .george, at: 5), binding(relay, .george, at: 6),
        ])
        XCTAssertEqual(projects, [.puck: "general", .george: "relay-runner"])
        let started = Date(timeIntervalSince1970: 100)
        let george = AssistantSessionContext.general.inTab(SessionAgent.george.tab).id
        let cards = SettingsAgentPresentation.cards(
            statuses: SessionAgent.statuses(liveContextIDs: [george], activeContextID: george),
            agents: AgentsConfig(), state: .idle, hasWorkingProgress: false, lastProjects: projects,
            workDescriptions: [
                .george: SettingsAgentWorkDescription(text: "Settings dividers", setAt: started.addingTimeInterval(5)),
                .sky: SettingsAgentWorkDescription(text: "Ring layout", setAt: started.addingTimeInterval(5)),
            ],
            sessionStarts: [.george: started]
        )
        XCTAssertEqual(cards.map(\.work), [
            SettingsAgentWorkBlock(state: "Last worked on", description: "general"),
            nil,
            SettingsAgentWorkBlock(state: "Currently working on", description: "Settings dividers"),
            SettingsAgentWorkBlock(state: "Last worked on", description: "Ring layout"),
        ])

        // The store keeps each agent's description and when it was set across
        // launches, one per agent.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AssistantSessionStore(directory: directory)
        try store.setWorkDescription("Dividers", agent: .george, at: Date(timeIntervalSince1970: 1))
        try store.setWorkDescription("Ring layout", agent: .sky, at: Date(timeIntervalSince1970: 2))
        try store.setWorkDescription("Settings dividers", agent: .george, at: Date(timeIntervalSince1970: 3))
        let reloaded = AssistantSessionStore(directory: directory).document
        XCTAssertEqual(reloaded.workDescriptions, ["george": "Settings dividers", "sky": "Ring layout"])
        XCTAssertEqual(reloaded.workDescriptionDates, [
            "george": Date(timeIntervalSince1970: 3), "sky": Date(timeIntervalSince1970: 2),
        ])
    }

    /// RR-528: the app, not the agent, chooses the state line.
    func testWorkBlockStateLine() {
        let started = Date(timeIntervalSince1970: 100)
        func block(running: Bool, setAt: Date?, description: String? = "Settings dividers", project: String? = "relay-runner")
            -> SettingsAgentWorkBlock? {
            SettingsAgentPresentation.workBlock(
                isRunning: running,
                sessionStartedAt: running ? started : nil,
                description: description.map { SettingsAgentWorkDescription(text: $0, setAt: setAt) },
                lastProject: project
            )
        }
        // Running, and it set the description this session.
        XCTAssertEqual(block(running: true, setAt: started.addingTimeInterval(1)),
                       SettingsAgentWorkBlock(state: "Currently working on", description: "Settings dividers"))
        // Running, but the description is from an earlier session or has no date.
        XCTAssertEqual(block(running: true, setAt: started.addingTimeInterval(-1)),
                       SettingsAgentWorkBlock(state: "Last worked on", description: "Settings dividers"))
        XCTAssertEqual(block(running: true, setAt: nil)?.state, "Last worked on")
        // Running with no known session start.
        XCTAssertEqual(SettingsAgentPresentation.workBlock(
            isRunning: true, sessionStartedAt: nil,
            description: SettingsAgentWorkDescription(text: "Settings dividers", setAt: started), lastProject: nil
        )?.state, "Last worked on")
        // Not running, with a description.
        XCTAssertEqual(block(running: false, setAt: started.addingTimeInterval(1)),
                       SettingsAgentWorkBlock(state: "Last worked on", description: "Settings dividers"))
        // No description, but a last project.
        XCTAssertEqual(block(running: true, setAt: nil, description: nil),
                       SettingsAgentWorkBlock(state: "Last worked on", description: "relay-runner"))
        // Neither: no block.
        XCTAssertNil(block(running: false, setAt: nil, description: nil, project: nil))
        // A longer description from an earlier version gives way to the last project.
        let old = "Fixing the Settings dropdown dividers and the ring layout too"
        XCTAssertEqual(block(running: false, setAt: nil, description: old)?.description, "relay-runner")
        XCTAssertNil(block(running: false, setAt: nil, description: old, project: nil))
    }

    /// RR-528: the agent is asked for three or four words under the card's
    /// own state line, and to resend a refused description at once.
    func testWorkDescriptionInstructionAndLimits() {
        let instruction = SessionAgent.workDescriptionInstruction
        for phrase in ["mcp__relay-app__set_working_on", "three or four words", "\"Settings dropdown dividers\"",
                       "\"Currently working on\"", "\"Working on\"", "call it again straight away"] {
            XCTAssertTrue(instruction.contains(phrase), phrase)
        }
        XCTAssertEqual(SessionAgent.workDescriptionLimit, 40)
        XCTAssertEqual(SessionAgent.workDescriptionWordLimit, 4)
        XCTAssertNil(SessionAgent.workDescriptionRefusal("Settings dropdown dividers"))
        XCTAssertNil(SessionAgent.workDescriptionRefusal("Release"))
        XCTAssertNotNil(SessionAgent.workDescriptionRefusal("Fixing the Settings dropdown dividers"))
        XCTAssertNotNil(SessionAgent.workDescriptionRefusal("Internationalisation reconfiguration work"))
        let refusal = SessionAgent.workDescriptionRefusal(String(repeating: "a", count: 41)) ?? ""
        XCTAssertTrue(refusal.contains("Call set_working_on again now with three or four words"), refusal)
    }

    /// RR-652: the grey line names the agent; with no work it is the name alone.
    func testWorkBlockLabelNamesTheAgent() {
        XCTAssertEqual(SettingsAgentWorkBlock(state: SettingsAgentWorkBlock.lastState, description: "Ring layout")
            .label(name: "George"), "George last worked on")
        XCTAssertEqual(SettingsAgentWorkBlock(state: SettingsAgentWorkBlock.currentState, description: "Ring layout")
            .label(name: "Sky"), "Sky currently working on")
        let work = SettingsAgentWorkBlock(state: SettingsAgentWorkBlock.currentState, description: "Settings dividers")
        XCTAssertEqual(SettingsAgentWorkBlockView(name: "Sky", block: work).label, "Sky currently working on")
        XCTAssertEqual(SettingsAgentWorkBlockView(name: "Puck", block: nil).label, "Puck")
        // Two lines with work, one without.
        let two = NSHostingView(rootView: SettingsAgentWorkBlockView(name: "Sky", block: work)).fittingSize.height
        let one = NSHostingView(rootView: SettingsAgentWorkBlockView(name: "Puck", block: nil)).fittingSize.height
        XCTAssertGreaterThan(two, one + GraphicalTheme.textXS)
    }

    /// In the Settings window's cards and the Workspace's, the work block
    /// spans the top, 24 points down and inset from each side, clear of the
    /// orb; the picker is centred 24 points above the bottom edge.
    func testCardContentInWindowAndWorkspaceCards() throws {
        let block = NSHostingView(rootView: SettingsAgentWorkBlockView(
            name: "Isabella",
            block: SettingsAgentWorkBlock(state: "Currently working on", description: "Settings dropdown dividers")
        ))
        let blockHeight = block.fittingSize.height
        XCTAssertGreaterThan(blockHeight, GraphicalTheme.textXS * 2 + SettingsAgentCardLayout.workBlockLineSpacing)
        let pickerSize = NSHostingView(rootView: SettingsAgentWorkStylePicker(
            agent: .isabella, style: .orchestrated, onSelect: { _ in }
        )).fittingSize
        XCTAssertEqual(pickerSize.height, SharedActionButtonMetrics.controlHeight)
        let inset = SettingsAgentCardLayout.contentInset

        let window = SettingsAgentCardLayout.gridFrames(
            in: CGSize(width: SettingsAgentCardLayout.windowWidth, height: 640), spacing: SettingsAgentCardLayout.spacing
        )[0].size
        let workspaces = [1000.0, 1672.0].map { available in
            SettingsAgentCardLayout.gridFrames(
                in: CGSize(width: SettingsAgentCardLayout.width(availableWidth: available),
                           height: BoardSurfaceLayout.columnHeight),
                spacing: BoardSurfaceLayout.columnSpacing
            )[0].size
        }
        for card in [window] + workspaces {
            let content = SettingsAgentCardLayout.contentFrames(
                cardSize: card, textHeight: blockHeight, pickerSize: pickerSize
            )
            let orbBottom = SettingsAgentCardLayout.orbBottom(cardSize: card)
            let orbTop = card.height - orbBottom
            XCTAssertEqual(content.text.minX, inset, "\(card)")
            XCTAssertEqual(content.text.minY, SettingsAgentCardLayout.edgeInset, "\(card)")
            XCTAssertEqual(card.width - content.text.maxX, inset, accuracy: 0.001, "\(card)")
            XCTAssertEqual(content.text.height, blockHeight)
            XCTAssertLessThanOrEqual(content.text.maxY, orbTop, "\(card)")
            // Kept to the card's inner width, as before, when the style's title is long.
            XCTAssertEqual(content.picker.width, min(pickerSize.width, card.width - inset * 2), "\(card)")
            XCTAssertEqual(content.picker.height, pickerSize.height)
            XCTAssertEqual(content.picker.midX, card.width / 2, accuracy: 0.001, "\(card)")
            XCTAssertEqual(card.height - content.picker.maxY, SettingsAgentCardLayout.edgeInset, accuracy: 0.001, "\(card)")
            XCTAssertGreaterThan(content.picker.minY, orbBottom - pickerSize.height, "\(card)")
        }
        // The same layout in both columns of a grid.
        let frames = SettingsAgentCardLayout.gridFrames(in: CGSize(width: 480, height: 900), spacing: 12)
        let layouts = frames.map {
            SettingsAgentCardLayout.contentFrames(cardSize: $0.size, textHeight: blockHeight, pickerSize: pickerSize)
        }
        XCTAssertTrue(layouts.allSatisfy { $0.text == layouts[0].text && $0.picker == layouts[0].picker })
        // Narrower than the picker, the picker stays inside the card.
        let narrow = SettingsAgentCardLayout.contentFrames(
            cardSize: CGSize(width: 100, height: 300), textHeight: blockHeight,
            pickerSize: CGSize(width: 120, height: pickerSize.height)
        )
        XCTAssertEqual(narrow.picker.minX, inset)
        XCTAssertEqual(narrow.picker.maxX, 100 - inset)

        // A long description truncates on one line inside the block's width.
        let long = NSHostingController(rootView: SettingsAgentWorkBlockView(
            name: "Isabella",
            block: SettingsAgentWorkBlock(state: "Currently working on", description: String(repeating: "Dividers ", count: 12))
        ))
        let width = window.width - inset * 2
        let fitted = long.sizeThatFits(in: CGSize(width: width, height: 1_000))
        XCTAssertLessThanOrEqual(fitted.width, width)
        XCTAssertEqual(fitted.height, blockHeight, accuracy: 0.5)

        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/relay-runner/Settings/SettingsAgentCard.swift"),
            encoding: .utf8
        )
        let cardSource = try XCTUnwrap(source.components(separatedBy: "struct SettingsAgentCard: View {").dropFirst().first)
            .components(separatedBy: "private struct SettingsAgentCardContentLayout").first ?? ""
        XCTAssertFalse(cardSource.contains("presentation.status, style"), "the status is not shown as text")
        XCTAssertFalse(cardSource.contains(".appTitle"), "no separate name title")
        XCTAssertTrue(cardSource.contains("SettingsAgentWorkBlockView(name: presentation.name, block: presentation.work)"))
        XCTAssertTrue(cardSource.contains(".accessibilityElement(children: .contain)"))
        XCTAssertTrue(cardSource.contains(".accessibilityLabel(presentation.name)"))
        XCTAssertTrue(cardSource.contains(".accessibilityValue(presentation.status)"))
    }

    func testSubtitleDescribesForegroundStateWithoutWorkerActivity() {
        let cases: [(OverlayState, String)] = [
            (.idle, "Standing by"), (.recording, "Listening"), (.listening, "Listening"),
            (.processing, "Thinking"), (.preparing, "Preparing response"), (.speaking, "Responding"),
            (.messageWaiting(preview: "Ready"), "Response ready"),
            (.replayWaiting(preview: "Previous"), "Ready to replay"),
            (.paused, "Paused"), (.speechFailed, "Speech unavailable"),
            (.cancelled(.tts), "Cancelled"), (.actionGlow(awaitingConfirmation: nil), "Taking action")
        ]
        for (state, expected) in cases {
            XCTAssertEqual(SettingsAgentPresentation.subtitle(
                state: state, hasActiveSession: true, hasWorkingProgress: false
            ), expected)
        }
        XCTAssertEqual(SettingsAgentPresentation.subtitle(
            state: .idle, hasActiveSession: true, hasWorkingProgress: true
        ), "Working")
        XCTAssertEqual(SettingsAgentPresentation.subtitle(
            state: .idle, hasActiveSession: false, hasWorkingProgress: true
        ), "No active session")
    }

    func testOverlayReducedMotionStaysAnchoredWhileFadingAndResizing() throws {
        for theme in [ParticleFieldRenderer.Theme.stt, .tts] {
            let host = NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
            host.wantsLayer = true
            let renderer = ParticleFieldRenderer()
            renderer.attach(to: host)
            renderer.setDeparture(1)
            renderer.transition(to: theme, reduceMotion: true)
            XCTAssertEqual(renderer.renderedParticleFrame.minY, 0, accuracy: 0.001)
            let gradient = try XCTUnwrap(host.layer?.sublayers?.first)
            let particles = try XCTUnwrap(host.layer?.sublayers?.last)
            XCTAssertEqual(gradient.opacity, 0)

            renderer.setDeparture(0.5)
            XCTAssertEqual(renderer.renderedParticleFrame.minY, 0, accuracy: 0.001)
            XCTAssertEqual(particles.opacity, 0.3, accuracy: 0.001)
            XCTAssertEqual(gradient.opacity, 0.3, accuracy: 0.001)
            renderer.setIntensity(0.8)
            XCTAssertEqual(particles.opacity, 0.4, accuracy: 0.001)
            XCTAssertEqual(gradient.opacity, 0.4, accuracy: 0.001)
            renderer.layoutInBounds(CGRect(x: 0, y: 0, width: 1200, height: 900), backingScale: 2)
            XCTAssertEqual(renderer.renderedParticleFrame.minY, 0, accuracy: 0.001)
            renderer.setDeparture(1)
            XCTAssertEqual(renderer.renderedParticleFrame.minY, 0, accuracy: 0.001)
            renderer.transition(to: nil)
            XCTAssertEqual(particles.opacity, 0)
            XCTAssertEqual(gradient.opacity, 0)
            XCTAssertFalse(renderer.isAnimationRunning)
        }
    }

    func testScreenFieldRisesAndSinksWithoutBlurOrScale() throws {
        for theme in [ParticleFieldRenderer.Theme.stt, .tts] {
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
            host.wantsLayer = true
            let renderer = ParticleFieldRenderer()
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: 1)
            renderer.beam.microphoneLevel = { 1 }
            renderer.beam.speechLevel = { 1 }
            renderer.transition(to: theme, now: 0)
            defer { renderer.transition(to: nil) }
            let particles = try XCTUnwrap(host.layer?.sublayers?.last)
            for time in stride(from: 0.0, to: 1, by: 1.0 / 30) { renderer.renderFrame(at: time) }

            func top() throws -> Int {
                renderer.renderFrame(at: 1)
                let image = try XCTUnwrap(renderer.renderedParticleImage)
                let data = try XCTUnwrap(image.dataProvider?.data) as Data
                for row in 0..<image.height {
                    for col in 0..<image.width where data[row * image.bytesPerRow + col * 4 + 3] > 0 {
                        return image.height - row
                    }
                }
                return 0
            }
            renderer.setDeparture(0)
            let full = try top()
            renderer.setDeparture(0.5)
            XCTAssertEqual(particles.opacity, 0.3, accuracy: 0.001, "fades as it sinks")
            XCTAssertTrue(particles.filters?.isEmpty ?? true, "no blur")
            XCTAssertEqual(particles.transform.m11, 1, "no scale")
            let half = try top()
            XCTAssertLessThan(half, full * 3 / 4, "sinks into the bottom edge")
            XCTAssertGreaterThan(half, 0)
            renderer.setDeparture(1)
            XCTAssertEqual(particles.opacity, 0)
        }
    }

    func testCardSizingMatchesDesignAndKeepsNarrowSettingsUsable() {
        XCTAssertEqual(SettingsAgentCardLayout.width(availableWidth: 1680), 580)
        XCTAssertEqual(SettingsAgentCardLayout.width(availableWidth: 2400), 580)
        // The design's 1456-point row gives the 502-point agent column.
        XCTAssertEqual(SettingsAgentCardLayout.width(availableWidth: 1456), 502, accuracy: 1)
        let cardWidth = SettingsAgentCardLayout.width(availableWidth: 1000)
        XCTAssertGreaterThanOrEqual(cardWidth, 266)
        // The settings panel is narrower than it was beside the wider cards, but still usable.
        XCTAssertGreaterThan(1000 - cardWidth - SettingsAgentCardLayout.spacing - 190, 440)
        XCTAssertEqual(SettingsAgentCardLayout.frameWidth(inWindow: true, availableWidth: 1000), 280)
        XCTAssertEqual(SettingsAgentCardLayout.frameWidth(inWindow: false, availableWidth: 1680), 580)
    }

    /// RR-522: the two-by-two grid fills exactly the frame the single card
    /// filled at the same available width, in the window and the Workspace.
    func testTheGridFillsTheSingleCardsFrame() {
        for (inWindow, available, height, spacing) in [
            (true, 1000.0, 640.0, SettingsAgentCardLayout.spacing),
            (false, 1680.0, 900.0, BoardSurfaceLayout.columnSpacing),
            (false, 1000.0, 700.0, BoardSurfaceLayout.columnSpacing),
        ] as [(Bool, CGFloat, CGFloat, CGFloat)] {
            let single = CGRect(
                x: 0, y: 0,
                width: SettingsAgentCardLayout.frameWidth(inWindow: inWindow, availableWidth: available),
                height: height
            )
            let frames = SettingsAgentCardLayout.gridFrames(in: single.size, spacing: spacing)
            XCTAssertEqual(frames.count, 4)
            XCTAssertEqual(frames.reduce(CGRect.null) { $0.union($1) }, single)
            // Two columns and two rows of equal cards, `spacing` apart.
            XCTAssertEqual(frames[0].minY, frames[1].minY)
            XCTAssertEqual(frames[2].minX, frames[0].minX)
            XCTAssertEqual(frames[1].minX - frames[0].maxX, spacing, accuracy: 0.001)
            XCTAssertEqual(frames[2].minY - frames[0].maxY, spacing, accuracy: 0.001)
            XCTAssertTrue(frames.allSatisfy { $0.size == frames[0].size })
        }
    }

    /// RR-522: the picker is built like the Workspace's Add project control
    /// and, unlike it, checks the current style.
    func testWorkStylePickerIsBuiltLikeAddProject() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/relay-runner/Settings/SettingsAgentCard.swift"),
            encoding: .utf8
        )
        let picker = try XCTUnwrap(source.components(separatedBy: "struct SettingsAgentWorkStylePicker: View {").dropFirst().first)
        for part in [
            "Button { isPresented.toggle() } label:",
            "Text(title)",
            ".font(AppTypography.font(.programAction))",
            "Rectangle()",
            "LucideImage(.chevronDown, size: 12)",
            "SharedActionButtonSurface(",
            "prominence: .secondary",
            "SettingsDropdownPresenter(isPresented: $isPresented, minWidth: Self.menuMinWidth, alignsTrailing: true)",
            "SettingsMenuOptions(",
            "options: ProjectWorkStyle.allCases.map",
        ] {
            XCTAssertTrue(picker.contains(part), part)
        }
        XCTAssertFalse(picker.contains("showsCheckmarks: false"), "the menu checks the current style")
        XCTAssertEqual(SettingsAgentWorkStylePicker.accessibilityLabel(.isabella), "Isabella's work style")
        XCTAssertEqual(ProjectWorkStyle.allCases.map(\.title), ["Auto", "Direct", "Orchestrated"])
    }

    func testOverlayMotionReversesContinuouslyAndRetainsItsDepartingTheme() {
        let motion = VoiceOverlayMotion()
        XCTAssertEqual(motion.update(theme: .tts, reduceMotion: false, now: 10), .tts)
        let half = 10 + VoiceOverlayMotion.fieldTravelDuration / 2
        _ = motion.update(theme: .tts, reduceMotion: false, now: half)
        XCTAssertEqual(motion.overlayDeparture, 0.5, accuracy: 0.001, "the dots rise more slowly")
        XCTAssertEqual(motion.pillDeparture, 0, "than the pill arrives")
        XCTAssertEqual(motion.update(theme: nil, reduceMotion: false, now: half), .tts)
        XCTAssertEqual(motion.overlayDeparture, 0.5, accuracy: 0.001)
        _ = motion.update(theme: nil, reduceMotion: false, now: half + 0.1)
        let departure = motion.overlayDeparture
        XCTAssertEqual(motion.update(theme: .stt, reduceMotion: false, now: half + 0.1), .stt)
        XCTAssertEqual(motion.overlayDeparture, departure)
        _ = motion.update(theme: .stt, reduceMotion: false, now: 11.5)
        XCTAssertEqual(motion.overlayDeparture, 0)
        XCTAssertEqual(motion.pillDeparture, 0)
        XCTAssertNil(motion.update(theme: nil, reduceMotion: true, now: 11))
        XCTAssertEqual(motion.overlayDeparture, 1)
        motion.reset()
        XCTAssertEqual(motion.pillDeparture, 1)
    }

    func testBlobFillsTheCardAndAnIdleOrbIsGreyscaleWithReducedMotion() throws {
        for size in [CGSize(width: 220, height: 480), CGSize(width: 480, height: 683)] {
            let host = NSView(frame: CGRect(origin: .zero, size: size))
            host.wantsLayer = true
            let renderer = ParticleFieldRenderer(coverage: .agentOrb)
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: 1)
            renderer.transition(to: .idle, reduceMotion: true)
            defer { renderer.transition(to: nil) }
            let image = try XCTUnwrap(renderer.renderedParticleImage)
            let pixels = try pixelSamples(image)
            XCTAssertGreaterThan(pixels.count, 500)
            let minX = try XCTUnwrap(pixels.map(\.x).min())
            let maxX = try XCTUnwrap(pixels.map(\.x).max())
            let minY = try XCTUnwrap(pixels.map(\.y).min())
            let maxY = try XCTUnwrap(pixels.map(\.y).max())
            // RR-648: the 3D body is lit from the upper left and its shadowed
            // edge frays away, so its silhouette sits a little off centre.
            XCTAssertEqual(Double(minX + maxX) / 2, size.width / 2, accuracy: size.width * 0.04)
            XCTAssertEqual(Double(minY + maxY) / 2, size.height / 2, accuracy: size.width * 0.04)
            XCTAssertGreaterThan(Double(maxX - minX), size.width * 0.6)
            XCTAssertLessThan(Double(maxX - minX), size.width * 0.95)
            XCTAssertLessThan(Double(maxY), size.height - 120)
            // A standing-by agent is greyscale, light at its core and dark at its edge.
            XCTAssertTrue(pixels.allSatisfy { max($0.r, $0.g, $0.b) - min($0.r, $0.g, $0.b) <= 3 })
            XCTAssertTrue(pixels.contains { $0.r > 190 })
            XCTAssertTrue(pixels.contains { $0.r < 50 })
            XCTAssertFalse(renderer.isAnimationRunning)
            let frame = try XCTUnwrap(image.dataProvider?.data) as Data
            renderer.renderFrame(at: 100)
            XCTAssertEqual(try XCTUnwrap(renderer.renderedParticleImage?.dataProvider?.data) as Data, frame)
        }
    }

    /// The chat's working row shows the same orb, small: full-size dots
    /// filling its frame, centred, greyscale while the agent thinks.
    func testThePreviewOrbIsTheCardOrbInMiniature() throws {
        let size = AgentChatWorkingRow.orbSize
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb, orbFit: .preview)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 2)
        renderer.setOrbActivity(.thinking)
        renderer.transition(to: .idle, reduceMotion: true)
        defer { renderer.transition(to: nil) }
        let image = try XCTUnwrap(renderer.renderedParticleImage)
        if let out = ProcessInfo.processInfo.environment["RELAY_ORB_PREVIEW_PNG"],
           let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
        let pixels = try pixelSamples(image)
        XCTAssertGreaterThan(pixels.count, 60)
        let width = Double(image.width), height = Double(image.height)
        let minX = try XCTUnwrap(pixels.map(\.x).min()), maxX = try XCTUnwrap(pixels.map(\.x).max())
        let minY = try XCTUnwrap(pixels.map(\.y).min()), maxY = try XCTUnwrap(pixels.map(\.y).max())
        // Within a dot of the centre: the lit body's silhouette is not symmetric (RR-648).
        XCTAssertEqual(Double(minX + maxX) / 2, width / 2, accuracy: 6)
        XCTAssertEqual(Double(minY + maxY) / 2, height / 2, accuracy: 6)
        XCTAssertGreaterThan(Double(maxY - minY), height * 0.6, "it fills the row's height")
        XCTAssertTrue(pixels.allSatisfy { max($0.r, $0.g, $0.b) - min($0.r, $0.g, $0.b) <= 3 })
        XCTAssertEqual(ParticleFieldRenderer.OrbFit.preview.dotRadius, DotMatrixStyle.dotRadius)
    }

    /// Only a listening or speaking agent is in colour: warm while listening,
    /// blue while speaking, each brightest at a small core near the middle.
    /// Dots are one size: brightness only picks the colour.
    func testListeningAndSpeakingOrbsAreInColourWithABrightCore() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 683))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        defer { renderer.transition(to: nil) }
        for activity in [ParticleFieldRenderer.OrbActivity.listening, .responding] {
            renderer.setOrbActivity(activity)
            renderer.transition(to: .idle, reduceMotion: true)
            renderer.renderFrame(at: 1)
            let pixels = try pixelSamples(XCTUnwrap(renderer.renderedParticleImage))
            let red = pixels.reduce(0) { $0 + $1.r }
            let blue = pixels.reduce(0) { $0 + $1.b }
            if activity == .listening { XCTAssertGreaterThan(red, blue * 2) }
            else { XCTAssertGreaterThan(blue, red * 2) }
            let bright = pixels.filter { min($0.r, $0.g, $0.b) > 190 }
            let deep = pixels.filter { max($0.r, $0.g, $0.b) - min($0.r, $0.g, $0.b) > 120 }
            XCTAssertGreaterThan(bright.count, 0)
            XCTAssertLessThan(bright.count, pixels.count / 6, "the hot core is small")
            XCTAssertGreaterThan(deep.count, bright.count)
            func meanDistanceFromCentre(_ samples: [Pixel]) -> Double {
                samples.reduce(0.0) { $0 + hypot(Double($1.x) - 240, Double($1.y) - 341.5) }
                    / Double(samples.count)
            }
            XCTAssertLessThan(meanDistanceFromCentre(bright), meanDistanceFromCentre(deep))
            renderer.transition(to: nil)
        }
    }

    func testBlobDeformsWhileRemainingCentredAndClearOfTheCardEdges() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 683))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, now: 10)
        defer { renderer.transition(to: nil) }
        var profiles: [[Double]] = []
        for second in stride(from: 0, through: 60, by: 2) {
            renderer.renderFrame(at: 10 + Double(second))
            let pixels = try pixelSamples(XCTUnwrap(renderer.renderedParticleImage))
            let minX = try XCTUnwrap(pixels.map(\.x).min())
            let maxX = try XCTUnwrap(pixels.map(\.x).max())
            let minY = try XCTUnwrap(pixels.map(\.y).min())
            let maxY = try XCTUnwrap(pixels.map(\.y).max())
            XCTAssertGreaterThan(minX, 8)
            XCTAssertLessThan(maxX, 472)
            // Half the vertical reserve stays free above and below the orb.
            XCTAssertGreaterThan(minY, 75)
            XCTAssertLessThan(maxY, 608)
            // RR-648: the body turns as it glances around, so its lit
            // silhouette wanders a little about the centre.
            XCTAssertEqual(Double(minX + maxX) / 2, 240, accuracy: 36)
            XCTAssertEqual(Double(minY + maxY) / 2, 341.5, accuracy: 36)
            var quadrants = [Double](repeating: 0, count: 4)
            for pixel in pixels {
                quadrants[(pixel.x < 240 ? 0 : 1) + (pixel.y < 342 ? 0 : 2)] += 1
            }
            profiles.append(quadrants.map { $0 / Double(pixels.count) })
        }
        // The tighter motion still redistributes the silhouette while the
        // larger lobes remain close together.
        let first = try XCTUnwrap(profiles.first)
        XCTAssertTrue(profiles.contains { profile in
            zip(first, profile).reduce(0.0) { $0 + abs($1.0 - $1.1) } > 0.1
        })
    }

    /// The orb is twice the size it was in a Workspace card: its faint edge
    /// spans most of the card's width where the old fit left it at half of
    /// that. RR-648: the 3D body fills about as much of its square as the
    /// approved draft's Settings tiles.
    func testOrbFillsAWorkspaceGridCard() throws {
        let size = CGSize(width: 207, height: 330)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, reduceMotion: true)
        defer { renderer.transition(to: nil) }
        let pixels = try pixelSamples(XCTUnwrap(renderer.renderedParticleImage))
        let width = try XCTUnwrap(pixels.map(\.x).max()) - XCTUnwrap(pixels.map(\.x).min())
        XCTAssertGreaterThan(Double(width), size.width * 0.6)
        XCTAssertLessThan(Double(width), size.width - 24)
        // Clear of the work block along the card's top edge.
        let top = SettingsAgentCardLayout.contentInset + SharedActionButtonMetrics.controlHeight
        XCTAssertLessThan(Double(try XCTUnwrap(pixels.map(\.y).max())), size.height - top)
    }

    /// Each activity moves the same orb a little differently, and a change
    /// of activity continues from the frame on screen.
    func testOrbActivityVariesItsMotionWithoutJumping() throws {
        func makeRenderer() -> ParticleFieldRenderer {
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 207, height: 330))
            host.wantsLayer = true
            let renderer = ParticleFieldRenderer(coverage: .agentOrb)
            renderer.attach(to: host)
            renderer.layoutInBounds(host.bounds, backingScale: 1)
            renderer.transition(to: .idle, now: 10)
            return renderer
        }
        func pixels(_ renderer: ParticleFieldRenderer, at time: CFTimeInterval) throws -> Data {
            renderer.renderFrame(at: time)
            return try XCTUnwrap(renderer.renderedParticleImage?.dataProvider?.data) as Data
        }
        let steady = makeRenderer()
        let changing = makeRenderer()
        defer { steady.transition(to: nil); changing.transition(to: nil) }
        let shown = try pixels(changing, at: 12)
        XCTAssertEqual(try pixels(steady, at: 12), shown)
        changing.setOrbActivity(.responding, now: 12)
        XCTAssertEqual(try pixels(changing, at: 12), shown)
        XCTAssertNotEqual(try pixels(changing, at: 14), try pixels(steady, at: 14))

        let motions = [ParticleFieldRenderer.OrbActivity.stopped, .standingBy, .listening, .thinking, .responding]
            .map(\.motion)
        XCTAssertEqual(Set(motions.map(\.speed)).count, motions.count)
        XCTAssertGreaterThan(motions[0].speed, 1, "a stopped agent's orb still moves")
        // Kept close: no state is more than about twice another.
        for values in [motions.map(\.speed), motions.map(\.stretch), motions.map(\.wander), motions.map(\.spread)] {
            XCTAssertLessThanOrEqual(values.max()! / values.min()!, 2.5)
        }
    }

    func testBlobColourChangesContinueFromTheDisplayedFrameWithoutRestartingItsShape() throws {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 640))
        host.wantsLayer = true
        let renderer = ParticleFieldRenderer(coverage: .agentOrb)
        renderer.attach(to: host)
        renderer.layoutInBounds(host.bounds, backingScale: 1)
        renderer.transition(to: .idle, now: 10)
        defer { renderer.transition(to: nil) }
        func pixels() throws -> Data {
            let image = try XCTUnwrap(renderer.renderedParticleImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let first = try pixels()
        renderer.renderFrame(at: 11)
        let deformed = try pixels()
        XCTAssertNotEqual(first, deformed)
        renderer.setOrbActivity(.responding, now: 11)
        renderer.renderFrame(at: 11)
        XCTAssertEqual(try pixels(), deformed)
        renderer.renderFrame(at: 11.15)
        let midway = try pixels()
        renderer.setOrbActivity(.listening, now: 11.15)
        renderer.renderFrame(at: 11.15)
        XCTAssertEqual(try pixels(), midway)
        renderer.renderFrame(at: 11.5)
        XCTAssertNotEqual(try pixels(), midway)
        XCTAssertEqual(renderer.renderedParticleFrame, host.bounds)
    }

    @MainActor
    func testHostedOrbStaysVisibleAcrossStatesAndStopsWhenHidden() throws {
        let host = SettingsAgentParticleHostView()
        host.update(theme: .idle, reduceMotion: false)
        XCTAssertFalse(host.isAnimationRunning)
        XCTAssertNil(host.hitTest(.zero))
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 280, height: 640),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { host.stop(); window.close() }
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        for theme in [ParticleFieldRenderer.Theme.idle, .stt, .tts, .idle] {
            host.update(theme: theme, reduceMotion: false)
            XCTAssertTrue(host.isAnimationRunning)
            let particles = try XCTUnwrap(host.layer?.sublayers?.last)
            XCTAssertEqual(particles.frame, host.bounds)
            XCTAssertEqual(particles.opacity, 1, accuracy: 0.001)
            XCTAssertTrue(particles.filters?.isEmpty ?? true)
        }
        host.update(theme: .stt, reduceMotion: true)
        XCTAssertFalse(host.isAnimationRunning)
        window.orderOut(nil)
        host.update(theme: .idle, reduceMotion: false)
        XCTAssertFalse(host.isAnimationRunning)
    }

    @MainActor
    func testHostedOrbRisesInOnlyWhenItBecomesVisible() throws {
        let host = SettingsAgentParticleHostView()
        host.update(theme: .idle, reduceMotion: false)
        XCTAssertFalse(host.showsField)
        XCTAssertNil(host.layer?.filters)
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 280, height: 640),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { host.stop(); window.close() }
        window.orderFront(nil)
        host.update(theme: .stt, reduceMotion: false)
        XCTAssertTrue(host.showsField)
        let entranceBlur = host.layer?.filters?
            .compactMap { $0 as? CIFilter }
            .first { $0.name == RelayLayerMotion.blurFilterName }
        XCTAssertNotNil(entranceBlur)
        let particles = try XCTUnwrap(host.layer?.sublayers?.last)
        XCTAssertEqual(particles.opacity, 1, accuracy: 0.001)
        XCTAssertTrue(particles.filters?.isEmpty ?? true)

        window.orderOut(nil)
        host.update(theme: .stt, reduceMotion: false)
        XCTAssertFalse(host.showsField)
        XCTAssertFalse(host.isAnimationRunning)
    }

    private struct Pixel {
        let x: Int, y: Int, r: Int, g: Int, b: Int
    }

    private func pixelSamples(_ image: CGImage) throws -> [Pixel] {
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        var result: [Pixel] = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = y * image.bytesPerRow + x * 4
                if data[offset + 3] > 16 {
                    // CGImage scanlines run top-down; compare in AppKit coordinates.
                    result.append(Pixel(x: x, y: image.height - 1 - y, r: Int(data[offset]),
                                        g: Int(data[offset + 1]), b: Int(data[offset + 2])))
                }
            }
        }
        return result
    }
}
