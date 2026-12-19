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

    /// RR-650: the controls' tab is laid out from the pane's width, which the
    /// divider sets, so it never overflows the pane; the address narrows first
    /// and goes before any button does.
    func testTheBrowserTabFollowsThePaneWidthAndDropsTheAddressFirst() {
        typealias Tab = AgentBrowserTabLayout
        // The browser's width in the right pane, inside the split's padding.
        let narrowest = AgentPanelLayout.minPaneWidth - 4 - 2 * (AgentPanelLayout.inset - 4)
        XCTAssertNil(Tab.addressWidth(paneWidth: narrowest), "The narrowest pane keeps the buttons only")
        XCTAssertEqual(Tab.tabWidth(paneWidth: narrowest), Tab.buttonsWidth)
        var last: CGFloat = 0
        for width in stride(from: narrowest, through: 2400, by: 7) {
            let tab = Tab.tabWidth(paneWidth: width)
            XCTAssertLessThanOrEqual(tab + 2 * Tab.sideInset, width, "Overflows at \(width)")
            XCTAssertGreaterThanOrEqual(tab, last, "Shrinks as the pane widens at \(width)")
            last = tab
            if let address = Tab.addressWidth(paneWidth: width) {
                XCTAssertGreaterThanOrEqual(address, Tab.minAddressWidth)
                XCTAssertLessThanOrEqual(address, Tab.maxAddressWidth)
            }
        }
        XCTAssertEqual(Tab.addressWidth(paneWidth: 2400), Tab.maxAddressWidth)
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
