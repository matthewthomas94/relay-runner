import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-556: the Agents page's panel. Since 2026-12-15 (user) the browser is
/// always on the right and a setting puts the terminal in the chat's place;
/// the Terminal | Browser switch and Command-J are gone. Also the banner that
/// sends the user to the terminal.
final class WorkspaceTerminalModeTests: XCTestCase {
    // MARK: Setting

    func testTheTerminalInsteadOfChatSettingIsOffByDefaultAndSettable() {
        XCTAssertFalse(AwarenessConfig().terminal_instead_of_chat)
        XCTAssertTrue(RelayAppSettings.fields["awareness"]?.contains("terminal_instead_of_chat") == true)
    }

    // MARK: Browser

    func testWebPagesAndHTMLFilesOpenInTheBrowserPane() {
        XCTAssertTrue(AgentBrowser.opensHere(URL(string: "https://claude.ai/artifact/abc")!))
        XCTAssertTrue(AgentBrowser.opensHere(URL(string: "http://localhost:3000")!))
        XCTAssertTrue(AgentBrowser.opensHere(URL(fileURLWithPath: "/tmp/report.html")))
        XCTAssertFalse(AgentBrowser.opensHere(URL(fileURLWithPath: "/tmp/notes.md")), "Other files show in Finder")
        XCTAssertFalse(AgentBrowser.opensHere(URL(string: "mailto:someone@example.com")!))
        XCTAssertEqual(AgentBrowser.url(typed: "example.com/page"), URL(string: "https://example.com/page"))
        XCTAssertEqual(AgentBrowser.url(typed: "http://localhost:8080"), URL(string: "http://localhost:8080"))
        XCTAssertEqual(AgentBrowser.url(typed: "/tmp/a.html"), URL(fileURLWithPath: "/tmp/a.html"))
        XCTAssertNil(AgentBrowser.url(typed: "two words"))
        XCTAssertNil(AgentBrowser.url(typed: ""))
    }

    /// RR-650: the controls' tab runs from the divider to the panel's end
    /// (user, 2026-12-19); the address fills it and goes before any button.
    func testTheBrowserTabDropsTheAddressBeforeAnyButton() {
        typealias Tab = AgentBrowserTabLayout
        // The narrowest browser pane, from the divider to the panel's end.
        XCTAssertTrue(Tab.showsAddress(tabWidth: AgentPanelLayout.minPaneWidth + 1))
        XCTAssertFalse(Tab.showsAddress(tabWidth: Tab.buttonsWidth() + Tab.minAddressWidth))
        XCTAssertTrue(Tab.showsAddress(tabWidth: Tab.buttonsWidth() + Tab.spacing + Tab.minAddressWidth))
        // The Browser | Terminal toggle ends the bar and takes its room first.
        let toggle = Tab.toggleWidth
        XCTAssertFalse(Tab.showsAddress(tabWidth: AgentPanelLayout.minPaneWidth + 1, toggleWidth: toggle),
                       "At the narrowest pane the toggle keeps its place and the address goes")
        XCTAssertTrue(Tab.showsAddress(tabWidth: 500, toggleWidth: toggle))
        XCTAssertFalse(Tab.showsAddress(tabWidth: Tab.buttonsWidth() + Tab.minAddressWidth + 10, toggleWidth: toggle))
        XCTAssertEqual(Tab.compactWidth(toggleWidth: toggle), toggle + 2 * Tab.padding)
    }

    /// The toggle puts the terminal on the right (user, 2026-12-20); an agent
    /// waiting on its terminal keeps it there whatever the toggle says.
    func testTheToggleChoosesTheRightPane() {
        let wide: CGFloat = 1400
        XCTAssertEqual(AgentPanelLayout.arrangement(live: true, terminalInsteadOfChat: false, terminalNeeded: false,
                                                    terminalChosen: true, width: wide), .split(.terminal))
        XCTAssertEqual(AgentPanelLayout.arrangement(live: true, terminalInsteadOfChat: false, terminalNeeded: false,
                                                    terminalChosen: false, width: wide), .split(.browser))
        XCTAssertEqual(AgentPanelLayout.arrangement(live: true, terminalInsteadOfChat: false, terminalNeeded: true,
                                                    terminalChosen: false, width: wide), .split(.terminal))
        let pane = AgentRightPane(.split(.terminal), dividerX: 900, terminalNeeded: true)
        XCTAssertEqual(pane?.showsTerminal, true)
        XCTAssertEqual(pane?.toggles, true)
        XCTAssertEqual(AgentRightPane(.terminalBeside, dividerX: 900, terminalNeeded: false)?.toggles, false,
                       "With the terminal in the chat's place the browser is the only right pane")
        XCTAssertNil(AgentRightPane(.chatOnly, dividerX: 900, terminalNeeded: false))
    }

    /// Each agent keeps its own Browser | Terminal choice (user, 2026-12-20).
    @MainActor
    func testEachAgentKeepsItsOwnRightPane() throws {
        let suite = "AgentPaneChoices-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let choices = AgentPaneChoices(defaults: defaults)
        choices.choose(.puck, terminal: true)
        XCTAssertTrue(choices.showsTerminal(.puck))
        XCTAssertFalse(choices.showsTerminal(.sky), "Sky still shows its browser")
        XCTAssertTrue(AgentPaneChoices(defaults: defaults).showsTerminal(.puck), "Kept across launches")
        XCTAssertFalse(AgentPaneChoices(defaults: defaults).showsTerminal(.george))
        XCTAssertEqual(AgentRightPane(.split(.browser), dividerX: 900, terminalNeeded: false, agent: .isabella)?.agent,
                       .isabella, "The bar drives the shown agent's browser")
    }

    // MARK: Shortcut

    func testCommandJIsNoLongerOurs() {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "j", charactersIgnoringModifiers: "j",
                                     isARepeat: false, keyCode: 38)!
        XCTAssertNil(PMTabShortcut(event: event), "The switch it toggled is gone")
    }

    /// RR-632: Command-L puts keyboard focus in the chat box, on the terminal
    /// tab of a running session; it is none of the terminal's own commands.
    func testCommandLFocusesTheChatBox() throws {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: 0, context: nil, characters: "l", charactersIgnoringModifiers: "l",
                                     isARepeat: false, keyCode: 37)!
        XCTAssertEqual(PMTabShortcut(event: event), .focusChat)
        XCTAssertEqual(PMTabShortcut.route(.focusChat, terminalTabShowing: true, sessionRunning: true, liveTabCount: 1),
                       .focusChat)
        XCTAssertEqual(PMTabShortcut.route(.focusChat, terminalTabShowing: false, sessionRunning: true, liveTabCount: 1),
                       .passThrough)
        XCTAssertNil(RelayTerminalView.keyCommand(keyCode: 37, charactersIgnoringModifiers: "l", modifierFlags: .command))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shortcut = try String(contentsOf: root.appendingPathComponent("Sources/relay-runner/Board/PMTabShortcut.swift"), encoding: .utf8)
        XCTAssertTrue(shortcut.contains("case .focusChat:\n            return focusChatBox()"))
    }

    // MARK: Outline

    func testTheOutlineRisesOnlyIntoTheAgentTabAndThereIsNoModeSwitch() {
        // The panel rises into the selected agent's tab and nowhere else.
        let contentTop = WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
        let agentTab = CGRect(x: 36, y: 0, width: 120, height: 40)
        let path = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: contentTop)
            .path(in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        XCTAssertTrue(path.contains(CGPoint(x: agentTab.midX, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 1100, y: 20)), "Nothing rises at the strip's far right")
        XCTAssertTrue(path.contains(CGPoint(x: 600, y: 300)))

        let source = try? String(contentsOf: Self.surfaceSource, encoding: .utf8)
        XCTAssertEqual(source?.contains("SettingsSegmentedPicker("), false, "The Terminal | Browser switch is gone")
    }

    /// The browser's tab sits at the strip's end, beside the agents' tabs,
    /// and the panel rises into it as into the selected agent's (user, 2026-12-19).
    func testTheOutlineAlsoRisesIntoTheBrowserTabAtTheStripsEnd() {
        let contentTop = WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
        let agentTab = CGRect(x: 36, y: 0, width: 120, height: 40)
        let browserTab = CGRect(x: 800, y: 0, width: 364, height: 40)
        let path = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: contentTop, trailingTabFrame: browserTab)
            .path(in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        XCTAssertTrue(path.contains(CGPoint(x: agentTab.midX, y: 20)))
        XCTAssertTrue(path.contains(CGPoint(x: browserTab.midX, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 500, y: 20)), "Nothing rises between the two tabs")
        XCTAssertTrue(path.contains(CGPoint(x: 600, y: 300)))

        // Run to the panel's end, the tab takes the panel's top right corner.
        let toEnd = CGRect(x: 800, y: 0, width: 400, height: 40)
        let flush = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: contentTop, trailingTabFrame: toEnd)
            .path(in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        XCTAssertTrue(flush.contains(CGPoint(x: 1196, y: 20)), "The tab reaches the panel's end")
        XCTAssertTrue(flush.contains(CGPoint(x: 1196, y: 60)), "No corner between the tab and the panel's side")
        XCTAssertFalse(flush.contains(CGPoint(x: 500, y: 20)))
    }

    /// With the first session the panel's top slides down and the tab rises
    /// out of it where it sits; it does not slide in from the strip's start.
    func testTheFirstTabRisesInPlace() {
        let full = WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
        let agentTab = CGRect(x: 36, y: 0, width: 120, height: 40)
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 600)
        var rising = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: full, slides: false)
        // SwiftUI interpolates from the outline without tabs.
        var halfway = WorkspaceTerminalOutline(tabFrame: .zero, contentTop: 0).animatableData
        halfway.first = full / 2
        rising.animatableData = halfway
        XCTAssertEqual(rising.contentTop, full / 2)
        XCTAssertEqual(rising.tabFrame, agentTab)
        let path = rising.path(in: bounds)
        XCTAssertTrue(path.contains(CGPoint(x: agentTab.midX, y: 4)), "The tab is up")
        XCTAssertFalse(path.contains(CGPoint(x: 600, y: full / 2 - 4)), "The panel's top is on its way down")
        XCTAssertTrue(path.contains(CGPoint(x: 600, y: full / 2 + 4)))
        for step in stride(from: 0, through: full, by: 1) {
            rising.contentTop = step
            XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(rising.path(in: bounds).boundingRect), "\(step)")
        }

        var sliding = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: full)
        sliding.animatableData = halfway
        XCTAssertEqual(sliding.tabFrame.width, 0, "Between tabs the outline slides")
    }

    func testAStartingAgentsTextBoxSaysSoFromTheClick() {
        XCTAssertEqual(WorkspaceTerminalPanel.unavailableReason(.ended, starting: true, agent: .sky), "Starting Sky…")
        XCTAssertEqual(WorkspaceTerminalPanel.unavailableReason(.starting, agent: .sky), "Starting Sky…")
        XCTAssertEqual(WorkspaceTerminalPanel.unavailableReason(.ended, agent: .sky), "Sky is not running")
        XCTAssertNil(WorkspaceTerminalPanel.unavailableReason(.running, agent: .sky))
    }

    private static var surfaceSource: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/relay-runner/Terminal/WorkspaceTerminalSurface.swift")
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
}
