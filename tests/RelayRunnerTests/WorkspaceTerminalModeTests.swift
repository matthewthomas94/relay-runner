import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-556: the GUI | TUI mode of each agent's Workspace terminal panel, its
/// shortcut, the raised mode tab in the panel outline, and the banner that
/// sends the user to the terminal.
final class WorkspaceTerminalModeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "workspace-terminal-mode-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Mode preference

    func testEveryAgentDefaultsToTheChat() {
        let store = WorkspaceTerminalModeStore(defaults: defaults)
        for agent in SessionAgent.allCases {
            XCTAssertEqual(store.mode(for: agent), .gui, agent.name)
        }
        XCTAssertEqual(WorkspaceTerminalMode.allCases.map(\.title), ["GUI", "TUI"])
        XCTAssertEqual(WorkspaceTerminalMode.gui.toggled, .tui)
        XCTAssertEqual(WorkspaceTerminalMode.tui.toggled, .gui)
    }

    func testTheModeIsRememberedPerAgentAcrossRelaunch() {
        let store = WorkspaceTerminalModeStore(defaults: defaults)
        store.set(.tui, for: .george)
        XCTAssertEqual(store.mode(for: .george), .tui)
        XCTAssertEqual(store.mode(for: .puck), .gui, "Only George's panel changed")

        // A relaunch reads the same defaults.
        let relaunched = WorkspaceTerminalModeStore(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(relaunched.mode(for: .george), .tui)
        XCTAssertEqual(relaunched.all(), [.puck: .gui, .isabella: .gui, .george: .tui, .sky: .gui])

        defaults.set("neither", forKey: WorkspaceTerminalModeStore.keyPrefix + "sky")
        XCTAssertEqual(store.mode(for: .sky), .gui, "A value that is not a mode is the default")
    }

    func testTheModelSwitchesOnlyTheGivenAgentAndPersistsIt() {
        func model() -> AgentChatModel {
            AgentChatModel(store: AgentChatStore(directory: nil),
                           modeStore: WorkspaceTerminalModeStore(defaults: defaults), link: SilentLink())
        }
        let first = model()
        XCTAssertEqual(first.mode(for: .isabella), .gui)
        first.toggleMode(for: .isabella)
        XCTAssertEqual(first.mode(for: .isabella), .tui)
        XCTAssertEqual(first.mode(for: .puck), .gui)
        XCTAssertEqual(model().mode(for: .isabella), .tui, "The choice survives a relaunch")
        first.setMode(.gui, for: .isabella)
        XCTAssertEqual(model().mode(for: .isabella), .gui)
    }

    // MARK: Shortcut

    func testCommandJTogglesTheModeOnTheTerminalTabOfARunningSession() throws {
        func event(_ characters: String, flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: 38)!
        }
        XCTAssertEqual(PMTabShortcut(event: event("j", flags: .command)), .toggleMode)
        XCTAssertNil(PMTabShortcut(event: event("j", flags: [.command, .shift])), "Plain Command-J only")
        XCTAssertNil(PMTabShortcut(event: event("j", flags: [])))
        XCTAssertEqual(PMTabShortcut(event: event("t", flags: .command)), .open, "Command-T still opens the agent menu")

        XCTAssertEqual(PMTabShortcut.route(.toggleMode, terminalTabShowing: true, sessionRunning: true, liveTabCount: 2),
                       .toggleMode)
        XCTAssertEqual(PMTabShortcut.route(.toggleMode, terminalTabShowing: false, sessionRunning: true, liveTabCount: 2),
                       .passThrough)
        XCTAssertEqual(PMTabShortcut.route(.toggleMode, terminalTabShowing: true, sessionRunning: false, liveTabCount: 0),
                       .passThrough)
        // It is not one of the terminal's own Command keys, so nothing is lost there.
        XCTAssertNil(RelayTerminalView.keyCommand(keyCode: 38, charactersIgnoringModifiers: "j", modifierFlags: .command))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shortcut = try String(contentsOf: root.appendingPathComponent("Sources/relay-runner/Board/PMTabShortcut.swift"), encoding: .utf8)
        XCTAssertTrue(shortcut.contains("case .toggleMode:\n            toggleTerminalMode()"))
    }

    // MARK: Outline

    private let bounds = CGRect(x: 0.5, y: 0.5, width: 1199, height: 599)
    private let contentTop = WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
    private let agentTab = CGRect(x: 36, y: 0, width: 120, height: 40)
    private let modeTab = CGRect(x: 1040, y: 0, width: 124, height: 40)

    func testTheOutlineRisesIntoTheAgentTabAndTheModeTab() {
        let raised = WorkspaceTerminalOutline.raisedTabs([agentTab, modeTab], in: bounds, contentTop: contentTop)
        XCTAssertEqual(raised, [.init(left: 36.5, right: 155.5), .init(left: 1040.5, right: 1163.5)])

        let rect = CGRect(x: 0, y: 0, width: 1200, height: 600)
        let both = WorkspaceTerminalOutline(tabFrame: agentTab, modeTabFrame: modeTab, contentTop: contentTop).path(in: rect)
        // Inside each tab, above the panel's top edge, is part of the surface;
        // the strip between them is not.
        XCTAssertTrue(both.contains(CGPoint(x: agentTab.midX, y: 20)))
        XCTAssertTrue(both.contains(CGPoint(x: modeTab.midX, y: 20)))
        XCTAssertFalse(both.contains(CGPoint(x: 600, y: 20)))
        XCTAssertTrue(both.contains(CGPoint(x: 600, y: 300)))
        // The far-right tab keeps the panel's rounded corner clear of it.
        XCTAssertFalse(both.contains(CGPoint(x: 1195, y: 20)))

        let agentOnly = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: contentTop).path(in: rect)
        XCTAssertTrue(agentOnly.contains(CGPoint(x: agentTab.midX, y: 20)))
        XCTAssertFalse(agentOnly.contains(CGPoint(x: modeTab.midX, y: 20)))
    }

    func testSelectingAnAgentMorphsOnlyTheAgentTab() {
        var outline = WorkspaceTerminalOutline(tabFrame: agentTab, modeTabFrame: modeTab, contentTop: contentTop)
        XCTAssertEqual(outline.animatableData.first, agentTab.minX)
        XCTAssertEqual(outline.animatableData.second, agentTab.width)
        // A frame of the morph moves the agent tab and leaves the mode tab alone.
        outline.animatableData = AnimatablePair(200, 140)
        XCTAssertEqual(outline.tabFrame, CGRect(x: 200, y: 0, width: 140, height: 40))
        XCTAssertEqual(outline.modeTabFrame, modeTab)
    }

    func testOutlineWithoutASessionOrWithCrowdedTabs() {
        // No session: no strip, so nothing is raised.
        XCTAssertEqual(WorkspaceTerminalOutline.raisedTabs([agentTab, modeTab], in: bounds, contentTop: 0), [])
        // Before the tabs are measured there is nothing to raise.
        XCTAssertEqual(WorkspaceTerminalOutline.raisedTabs([.zero, .zero], in: bounds, contentTop: contentTop), [])
        // A tab that would run into the one before it gives way.
        let overlapping = CGRect(x: 150, y: 0, width: 100, height: 40)
        XCTAssertEqual(
            WorkspaceTerminalOutline.raisedTabs([agentTab, overlapping], in: bounds, contentTop: contentTop).count, 1)
        // Two tabs closer than two shoulders still draw one continuous outline.
        let near = CGRect(x: 170, y: 0, width: 100, height: 40)
        let path = WorkspaceTerminalOutline(tabFrame: agentTab, modeTabFrame: near, contentTop: contentTop)
            .path(in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        XCTAssertTrue(path.contains(CGPoint(x: near.midX, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 163, y: 10)), "The gap between the tabs stays open at the top")
    }

    // MARK: Banner state machine

    private let start = Date(timeIntervalSince1970: 10_000)

    func testAnApprovalOrPickerShowsTheBannerOnceItHasSettledAndClearsWhenThePromptIsBack() {
        var need = AgentTerminalNeed()
        let waiting = AgentTerminalNeed.Signals(phase: .running, promptOnScreen: false,
                                                lastOutputAt: start.addingTimeInterval(-10))
        XCTAssertNil(need.update(.init(phase: .running, promptOnScreen: true), now: start))
        XCTAssertNil(need.update(waiting, now: start), "Not on the first sample")
        XCTAssertNil(need.update(waiting, now: start.addingTimeInterval(1)))
        XCTAssertEqual(need.update(waiting, now: start.addingTimeInterval(AgentTerminalNeed.promptHold)), .prompt)
        XCTAssertEqual(need.reason, .prompt)
        XCTAssertNil(need.update(.init(phase: .running, promptOnScreen: true), now: start.addingTimeInterval(3)),
                     "It clears as soon as the prompt box is back")
        XCTAssertNil(need.update(waiting, now: start.addingTimeInterval(3.5)), "And holds again from scratch")
    }

    func testAScreenStillBeingDrawnOrAnUnknownPromptNeverShowsTheBanner() {
        var need = AgentTerminalNeed()
        for second in 0..<10 {
            let now = start.addingTimeInterval(TimeInterval(second))
            // The provider is writing: a turn in progress, not a question.
            let drawing = AgentTerminalNeed.Signals(phase: .running, promptOnScreen: false,
                                                    lastOutputAt: now.addingTimeInterval(-0.2))
            XCTAssertNil(need.update(drawing, now: now))
            // A provider whose prompt the terminal cannot read is left alone.
            XCTAssertNil(need.update(.init(phase: .running, promptOnScreen: nil), now: now))
        }
    }

    func testStoppedSetupAndBlockedDelivery() {
        var need = AgentTerminalNeed()
        XCTAssertEqual(need.update(.init(phase: .stopped), now: start), .stopped)
        XCTAssertNil(need.update(.init(phase: .inactive), now: start), "An ended session needs nothing")

        // The provider's own screens before it is ready: sign-in or first run.
        let setup = AgentTerminalNeed.Signals(phase: .starting, interfaceShown: true)
        XCTAssertNil(need.update(.init(phase: .starting), now: start), "The loader is still up")
        XCTAssertNil(need.update(setup, now: start))
        XCTAssertEqual(need.update(setup, now: start.addingTimeInterval(AgentTerminalNeed.setupHold)), .setup)
        XCTAssertNil(need.update(.init(phase: .running, promptOnScreen: true),
                                 now: start.addingTimeInterval(AgentTerminalNeed.setupHold + 1)))

        XCTAssertEqual(need.update(.init(phase: .running, deliveryBlocked: true, promptOnScreen: true), now: start),
                       .deliveryBlocked)
        XCTAssertNil(need.update(.init(phase: .running, promptOnScreen: true), now: start))
    }

    func testBannerCopyNamesTheAgent() {
        XCTAssertEqual(AgentTerminalNeed.title(.prompt, agent: "Puck"), "Puck needs you in the terminal")
        XCTAssertEqual(AgentTerminalNeed.title(.setup, agent: "Sky"), "Sky needs you in the terminal")
        XCTAssertEqual(AgentTerminalNeed.title(.deliveryBlocked, agent: "George"), "George needs you in the terminal")
        XCTAssertEqual(AgentTerminalNeed.title(.stopped, agent: "Isabella"), "Isabella has stopped")
        for reason in [AgentTerminalNeed.Reason.prompt, .setup, .deliveryBlocked, .stopped] {
            XCTAssertFalse(AgentTerminalNeed.detail(reason).isEmpty)
        }
    }

    func testSignalsComeFromTheSessionsOwnState() {
        let session = EmbeddedTerminalSession(processFactory: { fatalError("no process is started") })
        XCTAssertEqual(AgentTerminalNeed.Signals(session: session), .init(phase: .inactive))
        session.markFailed(EmbeddedTerminalProcessError.couldNotStart)
        XCTAssertEqual(AgentTerminalNeed.Signals(session: session).phase, .stopped)
    }

    /// The panel never switches mode by itself: only the tab, the shortcut
    /// and the banner's button call `setTerminalPanelMode`.
    func testNothingSwitchesTheModeAutomatically() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var callers: [String] = []
        for path in ["Sources/relay-runner/Terminal", "Sources/relay-runner/App", "Sources/relay-runner/Board"] {
            let folder = root.appendingPathComponent(path)
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") {
                let source = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
                for line in source.components(separatedBy: "\n")
                where line.contains("setTerminalPanelMode(") && !line.contains("func setTerminalPanelMode(") {
                    callers.append(line.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        XCTAssertEqual(callers.sorted(), [
            "setMode: { appState.setTerminalPanelMode($0) }",
            "setTerminalPanelMode(terminalPanelMode.toggled)",
            "switchToTerminal: { appState.setTerminalPanelMode(.tui) }",
        ])
    }
}

private final class SilentLink: AgentChatLinking {
    var onFrame: ((Frame) -> Void)?
    func send(_ frame: Frame) -> Bool { false }
    func connectIfNeeded() {}
    func close() {}
}
