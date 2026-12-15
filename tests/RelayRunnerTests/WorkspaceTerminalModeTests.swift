import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-556: what shows beside each agent's chat, Terminal | Browser (GUI | TUI
/// until 2026-12-15), its shortcuts, the toggle beside the panel outline, and
/// the banner that sends the user to the terminal.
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

    func testEveryAgentDefaultsToItsTerminalBesideTheChat() {
        let store = WorkspaceTerminalModeStore(defaults: defaults)
        for agent in SessionAgent.allCases {
            XCTAssertEqual(store.mode(for: agent), .terminal, agent.name)
        }
        XCTAssertEqual(WorkspaceTerminalMode.allCases.map(\.title), ["Terminal", "Browser"])
        XCTAssertEqual(WorkspaceTerminalMode.terminal.toggled, .browser)
        XCTAssertEqual(WorkspaceTerminalMode.browser.toggled, .terminal)
    }

    func testTheModeIsRememberedPerAgentAcrossRelaunch() {
        let store = WorkspaceTerminalModeStore(defaults: defaults)
        store.set(.browser, for: .george)
        XCTAssertEqual(store.mode(for: .george), .browser)
        XCTAssertEqual(store.mode(for: .puck), .terminal, "Only George's panel changed")

        // A relaunch reads the same defaults.
        let relaunched = WorkspaceTerminalModeStore(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertEqual(relaunched.mode(for: .george), .browser)
        XCTAssertEqual(relaunched.all(), [.puck: .terminal, .isabella: .terminal, .george: .browser, .sky: .terminal])

        defaults.set("neither", forKey: WorkspaceTerminalModeStore.keyPrefix + "sky")
        XCTAssertEqual(store.mode(for: .sky), .terminal, "A value that is not a mode is the default")
    }

    /// GUI | TUI is gone (user, 2026-12-15): either old choice reads as the
    /// terminal beside the chat.
    func testAChoiceSavedAsGUIOrTUIReadsAsTheTerminal() {
        defaults.set("tui", forKey: WorkspaceTerminalModeStore.keyPrefix + "george")
        defaults.set("gui", forKey: WorkspaceTerminalModeStore.keyPrefix + "puck")
        let store = WorkspaceTerminalModeStore(defaults: defaults)
        XCTAssertEqual(store.mode(for: .george), .terminal)
        XCTAssertEqual(store.mode(for: .puck), .terminal)
    }

    func testTheModelSwitchesOnlyTheGivenAgentAndPersistsIt() {
        func model() -> AgentChatModel {
            AgentChatModel(store: AgentChatStore(directory: nil),
                           modeStore: WorkspaceTerminalModeStore(defaults: defaults), link: SilentLink())
        }
        let first = model()
        XCTAssertEqual(first.mode(for: .isabella), .terminal)
        first.toggleMode(for: .isabella)
        XCTAssertEqual(first.mode(for: .isabella), .browser)
        XCTAssertEqual(first.mode(for: .puck), .terminal)
        XCTAssertEqual(model().mode(for: .isabella), .browser, "The choice survives a relaunch")
        first.setMode(.terminal, for: .isabella)
        XCTAssertEqual(model().mode(for: .isabella), .terminal)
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

    func testTheOutlineRisesOnlyIntoTheAgentTabAndTheModeSwitchIsDetached() {
        // The Terminal | Browser switch is a free-standing toggle (user, 2026-11-29):
        // the panel rises into the selected agent's tab and nowhere else.
        let contentTop = WorkspaceTerminalLayout.tabHeight + WorkspaceTerminalLayout.tabGap
        let agentTab = CGRect(x: 36, y: 0, width: 120, height: 40)
        let path = WorkspaceTerminalOutline(tabFrame: agentTab, contentTop: contentTop)
            .path(in: CGRect(x: 0, y: 0, width: 1200, height: 600))
        XCTAssertTrue(path.contains(CGPoint(x: agentTab.midX, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 1100, y: 20)), "Nothing rises under the far-right switch")
        XCTAssertTrue(path.contains(CGPoint(x: 600, y: 300)))

        let source = try? String(contentsOf: Self.surfaceSource, encoding: .utf8)
        XCTAssertEqual(source?.contains("SettingsSegmentedPicker("), true, "The switch is the standard segmented toggle")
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
        // The switch, Command-J, a link the person clicks in the chat, and
        // the banner's Open terminal; nothing else.
        XCTAssertEqual(callers.sorted(), [
            "setMode: { appState.setTerminalPanelMode($0) }",
            "setTerminalPanelMode(.browser)",
            "setTerminalPanelMode(.terminal)",
            "setTerminalPanelMode(terminalPanelMode.toggled)",
        ])
    }
}

private final class SilentLink: AgentChatLinking {
    var onFrame: ((Frame) -> Void)?
    func send(_ frame: Frame) -> Bool { false }
    func connectIfNeeded() {}
    func close() {}
}
