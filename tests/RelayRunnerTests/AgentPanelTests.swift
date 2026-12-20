import AppKit
import RelayRemoteProtocol
import SwiftUI
import XCTest
@testable import relay_runner

/// RR-641: Claude Code's slash-command panels, read from recorded 2.1.353
/// screens into the live card's model, and driven from the card with the
/// keys a person would press. Set RELAY_CHAT_RENDER_DIR to export the cards
/// as PNGs for visual QA.
final class AgentPanelTests: XCTestCase {
    private typealias F = AgentPanelFixtures

    private func panel(_ screen: AgentPromptScreen, file: StaticString = #filePath, line: UInt = #line) throws
        -> AgentPanel {
        let prompt = try XCTUnwrap(AgentPrompt.parse(screen, style: .claude), file: file, line: line)
        XCTAssertEqual(prompt.fingerprint, AgentPanel.fingerprint, file: file, line: line)
        return try XCTUnwrap(prompt.panel, file: file, line: line)
    }

    private func titles(_ actions: [AgentPanel.Action]) -> [String] { actions.map(\.title) }

    private func headings(_ panel: AgentPanel) -> [String] {
        panel.blocks.compactMap { if case .heading(let text) = $0 { return text } else { return nil } }
    }

    private func texts(_ panel: AgentPanel) -> [String] {
        panel.blocks.compactMap { if case .text(let text, _) = $0 { return text } else { return nil } }
    }

    // MARK: Reading each command's panel

    func testMCPServersUnderTheirSections() throws {
        let mcp = try panel(F.mcp)
        XCTAssertEqual(mcp.title, "MCP servers")
        XCTAssertEqual(mcp.subtitle, "23 servers")
        XCTAssertEqual(mcp.tabs, [])
        XCTAssertEqual(mcp.rows.first, .init(label: "figma-remote", detail: "60 tools", note: nil, mark: "✔",
                                             checked: nil, current: false, disabled: false))
        XCTAssertEqual(mcp.highlighted, 0)
        XCTAssertTrue(mcp.listFocused)
        XCTAssertEqual(headings(mcp), ["User MCPs (/Users/me/.claude.json)", "claude.ai", "Plugin MCPs (/plugin to manage)"])
        let granola = try XCTUnwrap(mcp.rows.first { $0.label == "claude.ai Granola" })
        XCTAssertEqual(granola.mark, "⚠")
        XCTAssertEqual(granola.detail, "needs sign-in")
        let hidden = try XCTUnwrap(mcp.rows.first { $0.label.hasPrefix("claude.ai Figma") })
        XCTAssertEqual(hidden.note, "To use this connector instead, run claude mcp remove figma-remote")
        XCTAssertTrue(mcp.blocks.contains(.more("↓ 2 more")))
        XCTAssertEqual(mcp.rows.count, 22)
        XCTAssertNil(mcp.field)
        XCTAssertEqual(mcp.actions, [.init(title: "View", keys: [13], role: .confirm),
                                     .init(title: "Close", keys: Array("n".utf8), role: .dismiss)])
        XCTAssertEqual(try panel(F.mcpSecond).highlighted, 1)

        let server = try panel(F.mcpServer)
        XCTAssertEqual(server.title, "relay-actions")
        XCTAssertEqual(server.subtitle, "MCP server")
        XCTAssertEqual(server.rows.map(\.label), ["View tools", "Reconnect", "Disable in this project", "Back"])
        XCTAssertEqual(server.highlighted, 0)
        XCTAssertTrue(texts(server).contains("Status:           ✔ connected"))
        XCTAssertEqual(titles(server.actions), ["Select", "Back"])
        XCTAssertEqual(server.actions.last?.keys, Array("n".utf8))
        XCTAssertEqual(try panel(F.mcpBack).highlighted, 1, "back on the server it left")
        XCTAssertNil(AgentPrompt.parse(F.mcpClosed, style: .claude), "the prompt is back")
    }

    func testPermissionsTabsSearchAndTheAddRuleField() throws {
        let allow = try panel(F.permissions)
        XCTAssertEqual(allow.title, "Permissions")
        XCTAssertEqual(allow.tabs, ["Recently blocked", "Allow", "Ask", "Deny", "Auto mode", "Workspace"])
        XCTAssertEqual(allow.activeTab, 1)
        XCTAssertTrue(allow.tabsFocused, "it opens with the tab bar focused")
        XCTAssertFalse(allow.listFocused)
        XCTAssertEqual(allow.subtitle, "Claude Code won't ask before using allowed tools.")
        XCTAssertEqual(allow.field, .init(kind: .search, label: nil, text: "", placeholder: "type to search", focused: false))
        XCTAssertEqual(allow.rows.first?.label, "Add a new rule…")
        XCTAssertEqual(allow.highlighted, 0)
        XCTAssertTrue(allow.blocks.contains(.more("↓ 32 more")))
        XCTAssertEqual(titles(allow.actions), ["Search", "Close"])

        let ask = try panel(F.permissionsAsk)
        XCTAssertEqual(ask.activeTab, 2)
        XCTAssertEqual(ask.subtitle, "Claude Code will always ask for confirmation before using these tools.")

        let list = try panel(F.permissionsList)
        XCTAssertEqual(list.activeTab, 1)
        XCTAssertFalse(list.tabsFocused, "the tab is in inverse video once the list has the keyboard")
        XCTAssertTrue(list.listFocused)
        XCTAssertEqual(titles(list.actions), ["Search", "Select", "Close"])

        let add = try panel(F.permissionsAddRule)
        XCTAssertEqual(add.title, "Add allow permission rule")
        XCTAssertEqual(add.subtitle, "Permission rules are a tool name, optionally followed by a specifier in parentheses.")
        XCTAssertEqual(add.field, .init(kind: .input, label: "Rule", text: "", placeholder: "e.g., WebFetch or Bash(ls *)",
                                        focused: true))
        XCTAssertEqual(add.actions, [.init(title: "Continue", keys: [13], role: .confirm),
                                     .init(title: "Esc", keys: [27], role: .dismiss)])
        XCTAssertEqual(try panel(F.permissionsAddRuleTyped).field?.text, "Bash(npm test)")
        XCTAssertEqual(try panel(F.permissionsAddRuleCancelled).title, "Permissions")
    }

    func testHooksEventsAndOneHook() throws {
        let hooks = try panel(F.hooks)
        XCTAssertEqual(hooks.title, "Hooks")
        XCTAssertEqual(hooks.subtitle, "6 hooks on 6 events")
        XCTAssertEqual(headings(hooks).first, "PostToolUse · after tool execution")
        XCTAssertEqual(headings(hooks).count, 6)
        XCTAssertEqual(hooks.rows.count, 7)
        XCTAssertEqual(hooks.rows.first?.label, "[Plugin] ${CLAUDE_PLUGIN_ROOT}/scripts/on-post-tool-use…")
        XCTAssertEqual(hooks.rows.first?.detail, "warp@claude-code-warp · command")
        XCTAssertEqual(hooks.rows.last?.label, "All events")
        XCTAssertEqual(hooks.highlighted, 0)
        XCTAssertEqual(titles(hooks.actions), ["View", "Close"])
        XCTAssertEqual(try panel(F.hooksSecond).highlighted, 1)

        let detail = try panel(F.hooksDetail)
        XCTAssertEqual(detail.title, "Command hook")
        XCTAssertEqual(detail.subtitle, "Notification · idle_prompt")
        XCTAssertTrue(detail.isReadOnly)
        XCTAssertTrue(texts(detail).contains("${CLAUDE_PLUGIN_ROOT}/scripts/on-notification.sh"))
        XCTAssertEqual(detail.actions, [.init(title: "Back", keys: Array("n".utf8), role: .dismiss)])
        XCTAssertEqual(try panel(F.hooksBack).highlighted, 1)
    }

    func testEffortIsASliderWithAToggle() throws {
        let effort = try panel(F.effort)
        XCTAssertEqual(effort.title, "Effort")
        XCTAssertEqual(effort.chooser, .init(options: ["low", "medium", "high", "xhigh", "max"], selected: 1,
                                             captions: ["Faster", "Smarter"]))
        XCTAssertEqual(effort.controls, [.init(label: "Ultracode off", actions: [.init(title: "Toggle", keys: [9], role: .other)])])
        XCTAssertEqual(titles(effort.actions), ["Use this session only", "Save", "Cancel"])
        XCTAssertEqual(try panel(F.effortHigh).chooser?.selected, 2)
        XCTAssertNil(AgentPrompt.parse(F.effortCancelled, style: .claude))
    }

    func testResumeSessionsWithTheirAgeAndItsSearch() throws {
        let resume = try panel(F.resume)
        XCTAssertEqual(resume.title, "Resume session")
        XCTAssertEqual(resume.field?.kind, .search)
        XCTAssertEqual(resume.field?.text, "")
        XCTAssertEqual(headings(resume), ["project"])
        XCTAssertEqual(resume.rows.map(\.label),
                       ["Ok reply", "Status line setup", "/plugin", "/theme", "/output-style", "/agents", "/effort"])
        XCTAssertEqual(resume.rows.first?.note, "7 minutes ago · master · 468.3KB")
        XCTAssertEqual(resume.highlighted, 0)
        XCTAssertEqual(titles(resume.actions), ["Preview", "Resume", "Show all projects", "Only show current branch",
                                                "Rename", "Archive", "Close"])
        XCTAssertEqual(resume.actions[2].keys, [1], "ctrl+a")

        let search = try panel(F.resumeSearch)
        XCTAssertEqual(search.field, .init(kind: .search, label: nil, text: "eff", placeholder: nil, focused: true))
        XCTAssertEqual(search.rows.map(\.label), ["/effort"])
        XCTAssertFalse(search.listFocused, "the search has the keyboard; the highlight is muted")
        XCTAssertEqual(search.actions, [.init(title: "Clear", keys: [27], role: .other)])
        XCTAssertEqual(try panel(F.resumeCleared).field?.text, "")
    }

    func testPluginsCheckboxRowsTabsAndADetailStep() throws {
        let plugins = try panel(F.pluginSecond)
        XCTAssertEqual(plugins.title, "Plugins")
        XCTAssertEqual(plugins.tabs, ["Discover", "Installed", "Built-in", "Marketplaces", "Errors", "Stats"])
        XCTAssertEqual(plugins.activeTab, 0)
        XCTAssertEqual(plugins.highlighted, 1)
        let superpowers = plugins.rows[1]
        XCTAssertEqual(superpowers.label, "Superpowers")
        XCTAssertEqual(superpowers.checked, false)
        XCTAssertEqual(superpowers.detail, "Anthropic Directory · 1.2M installs")
        XCTAssertTrue(superpowers.note?.hasPrefix("Core skills library for Claude Code") == true)
        XCTAssertEqual(plugins.activateKeys(for: superpowers), [32], "the footer says space toggles")
        XCTAssertEqual(titles(plugins.actions), ["Toggle", "Search", "Select", "Close"])
        XCTAssertEqual(try panel(F.plugin).tabs.first, "Discover")

        let detail = try panel(F.pluginDetail)
        XCTAssertEqual(detail.title, "Plugins")
        XCTAssertTrue(headings(detail).contains("Superpowers"))
        XCTAssertEqual(detail.rows.first?.label, "Install for you (user scope)")
        XCTAssertEqual(detail.rows.last?.label, "Not now")
        XCTAssertEqual(titles(detail.actions), ["Select", "Back"])
    }

    func testMemoryThemePrivacyRewindTasksAndSkills() throws {
        let memory = try panel(F.memory)
        XCTAssertEqual(memory.title, "Memory")
        XCTAssertEqual(memory.rows.map(\.label), ["Auto-memory", "User instructions", "Project instructions",
                                                  "Open auto-memory folder", "Turn on cloud memory for local sessions"])
        XCTAssertEqual(memory.rows[0].detail, "on")
        XCTAssertEqual(memory.rows[0].note, "for every project on this computer that has no setting of its own")
        XCTAssertEqual(memory.rows[1].detail, "Saved in ~/.claude/CLAUDE.md")
        XCTAssertEqual(memory.highlighted, 1, "the muted marker on auto-memory is not the highlight")
        XCTAssertEqual(try panel(F.memorySecond).highlighted, 2)

        let theme = try panel(F.theme)
        XCTAssertEqual(theme.subtitle, "Choose the text style that looks best with your terminal")
        XCTAssertEqual(theme.rows.count, 8)
        XCTAssertEqual(theme.rows[1].label, "Dark mode")
        XCTAssertEqual(theme.rows[1].mark, "✔")
        XCTAssertEqual(theme.highlighted, 1)
        XCTAssertTrue(theme.blocks.contains(.rule), "the preview's frame")
        XCTAssertEqual(titles(theme.actions), ["Select", "Cancel"])
        XCTAssertEqual(try panel(F.themeSecond).highlighted, 2)

        let privacy = try panel(F.privacy)
        XCTAssertEqual(privacy.title, "Data privacy")
        XCTAssertEqual(privacy.rows.map(\.label), ["Help improve our AI models: ON", "Help improve our AI models: OFF"])
        XCTAssertEqual(privacy.rows.map(\.current), [true, false])
        XCTAssertEqual(titles(privacy.actions), ["Confirm", "Cancel"])
        XCTAssertEqual(try panel(F.privacySecond).highlighted, 1)

        let rewind = try panel(F.rewind)
        XCTAssertEqual(rewind.title, "Rewind")
        XCTAssertEqual(rewind.rows.map(\.label), ["Reply with only the word OK.", "(current)"])
        XCTAssertEqual(rewind.rows[0].note, "No code changes")
        XCTAssertEqual(rewind.highlighted, 1)
        XCTAssertEqual(try panel(F.rewindUp).highlighted, 0)

        let tasks = try panel(F.tasks)
        XCTAssertEqual(tasks.title, "Background")
        XCTAssertEqual(tasks.subtitle, "No tasks currently running")
        XCTAssertEqual(tasks.rows.map(\.label), ["Earlier in this session (0)"])
        XCTAssertEqual(titles(tasks.actions), ["Close"])

        let skills = try panel(F.skills)
        XCTAssertEqual(skills.title, "Skills")
        XCTAssertEqual(skills.subtitle, "87 skills")
        XCTAssertEqual(skills.field?.placeholder, "Search skills…")
        XCTAssertEqual(skills.rows.first?.label, "android-widget-builder")
        XCTAssertEqual(skills.rows.first?.mark, "✔")
        XCTAssertEqual(skills.rows.first?.detail, "claude.ai sync · ~260 tokens")
        XCTAssertEqual(try panel(F.skillsSecond).highlighted, 1)
        let searched = try panel(F.skillsSearch)
        XCTAssertEqual(searched.field?.text, "doc")
        XCTAssertEqual(searched.subtitle, "7 of 87 skills")
    }

    func testReadOnlySettingsAndHelpTabs() throws {
        let status = try panel(F.status)
        XCTAssertEqual(status.title, "Settings")
        XCTAssertEqual(status.tabs, ["Status", "Config", "Usage", "Stats"])
        XCTAssertEqual(status.activeTab, 0)
        XCTAssertTrue(status.isReadOnly)
        XCTAssertNil(status.subtitle, "a column of values is no subtitle")
        XCTAssertTrue(texts(status).contains("Version:           2.1.353"))
        XCTAssertTrue(headings(status).contains("System diagnostics"))
        XCTAssertEqual(status.actions, [.init(title: "Close", keys: [27], role: .dismiss)])

        let config = try panel(F.statusConfig)
        XCTAssertEqual(config.activeTab, 1)
        XCTAssertFalse(config.isReadOnly)
        XCTAssertEqual(config.rows.first?.label, "Auto-compact")
        XCTAssertEqual(try panel(F.statusUsage).activeTab, 2)
        XCTAssertTrue(headings(try panel(F.statusUsage)).contains("Current session"))
        XCTAssertEqual(try panel(F.statusStats).activeTab, 3)
        XCTAssertEqual(try panel(F.usage).activeTab, 2)

        let help = try panel(F.help)
        XCTAssertEqual(help.tabs, ["General", "Commands", "Custom commands"])
        XCTAssertEqual(help.activeTab, 0)
        XCTAssertEqual(help.subtitle, "Claude understands your codebase, makes edits with your permission, and runs commands"
                       + " — right from your terminal.")
        XCTAssertTrue(help.controls.isEmpty, "the shortcut table's keys are no controls")
        XCTAssertEqual(titles(help.actions), ["Close"])
        let commands = try panel(F.helpCommands)
        XCTAssertEqual(commands.activeTab, 1)
        XCTAssertEqual(commands.rows.first?.label, "/access")
        XCTAssertEqual(commands.rows.first?.detail, "View the verification programs your account is in")
    }

    func testModelAndConfigStillReadAsPickers() throws {
        let model = try panel(F.model)
        XCTAssertEqual(model.title, "Select model")
        XCTAssertEqual(model.controls.first?.label, "◐ Medium effort (default)")
        XCTAssertEqual(model.controls.first?.actions.map(\.keys), [AgentPromptPlan.left, AgentPromptPlan.right])
        XCTAssertEqual(titles(model.actions), ["Use this session only", "Save", "Cancel"])
        let picker = try XCTUnwrap(AgentPrompt.parse(F.model, style: .claude)?.picker)
        XCTAssertEqual(picker.options.map(\.label),
                       ["Default (recommended)", "Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5", "More models"])
        XCTAssertEqual(picker.highlighted, 3)

        let classic = try panel(F.modelClassic)
        XCTAssertEqual(classic.title, "Select model", "the classic renderer's rule stands for the edge")
        XCTAssertEqual(classic.rows.count, 6)

        let config = try panel(F.config)
        XCTAssertEqual(config.title, "Settings")
        XCTAssertEqual(config.activeTab, 1)
        XCTAssertEqual(config.field, .init(kind: .search, label: nil, text: "", placeholder: "Search settings…", focused: true))
        let window = try XCTUnwrap(config.rows.first { $0.label == "Auto-compact window" })
        XCTAssertTrue(window.disabled, "an environment variable sets it, so it is drawn muted")
        XCTAssertEqual(window.detail, "500k tokens")
        XCTAssertEqual(titles(config.actions), ["Back"])

        let trust = try XCTUnwrap(AgentPrompt.parse(F.trust, style: .claude)?.picker)
        XCTAssertEqual(trust.title, "Trust this folder?")
        XCTAssertEqual(trust.options.map(\.label), ["No, exit", "Yes, I trust this folder"])
    }

    /// Commands that print, start a turn or are unknown open no panel, so
    /// the chat shows what they print instead (RR-642).
    func testCommandsWithoutAPanelOpenNoCard() {
        for screen in [F.agents, F.outputStyle, F.todos, F.keybindings, F.statusline] {
            XCTAssertNil(AgentPrompt.parse(screen, style: .claude))
        }
    }

    /// A panel the reader cannot model keeps today's path: its text goes to
    /// the chat and Escape closes it.
    func testAnUnmodelledPanelFallsBackToItsText() {
        var odd = F.hooksDetail
        let footer = odd.rows.lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }!
        odd.rows[footer] = "  Press n when you are done"
        XCTAssertNil(AgentPrompt.parse(odd, style: .claude))
        XCTAssertNotNil(AgentChatCommandOutput.claudePanel(odd.rows))
        // A Claude Code panel is not a Codex one (RR-643 reads Codex's own).
        XCTAssertNil(AgentPrompt.parse(F.mcp, style: .codex))
    }

    // MARK: Driving a panel from the card

    private final class FakeTerminal: AgentPromptTerminal {
        var promptStyle: RelayPromptLayout.Style? = .claude
        var screen: AgentPromptScreen?
        var sent: [[UInt8]] = []
        /// The screen after each key press, in order.
        var after: [AgentPromptScreen] = []

        init(_ screen: AgentPromptScreen) { self.screen = screen }

        func readPromptScreen() -> AgentPromptScreen? { screen }

        func sendPromptKeys(_ keys: [UInt8]) -> Bool {
            sent.append(keys)
            if !after.isEmpty { screen = after.removeFirst() }
            return true
        }
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 0)
        var queue: [() -> Void] = []

        func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
            queue.append { [self] in
                now = now.addingTimeInterval(delay)
                work()
            }
        }

        func drain() {
            while !queue.isEmpty { queue.removeFirst()() }
        }
    }

    private final class Link: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    private func snapshot(_ screen: AgentPromptScreen?, inputBox: Bool = false) -> AgentChatSessionSnapshot {
        AgentChatSessionSnapshot(agent: .puck, turnActive: false,
                                 signals: .init(phase: .running, promptOnScreen: inputBox),
                                 promptStyle: .claude, screen: screen)
    }

    /// A chat whose Puck shows `screen` as a panel card, answering through `terminal`.
    private func chat(showing screen: AgentPromptScreen, through terminal: FakeTerminal) -> (AgentChatModel, Clock) {
        let clock = Clock()
        let chat = AgentChatModel(store: AgentChatStore(directory: nil), link: Link())
        chat.promptTerminal = { _ in terminal }
        chat.makePanelDriver = { AgentPanelDriver(terminal: $0, action: $1, now: { clock.now }, schedule: clock.schedule) }
        chat.schedule = clock.schedule
        chat.refresh([snapshot(screen)])
        chat.refresh([snapshot(screen)])
        return (chat, clock)
    }

    private let down = AgentPromptPlan.down, up = AgentPromptPlan.up, enter = AgentPromptPlan.enter

    func testMCPServerDetailAndBackThenTheCardCollapses() throws {
        let terminal = FakeTerminal(F.mcp)
        let (chat, clock) = chat(showing: F.mcp, through: terminal)
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "MCP servers")

        // Clicking relay-actions moves the highlight there, then Enter.
        terminal.after = [F.mcpSecond, F.mcpServer]
        chat.actOnPanel(.row(1), for: .puck)
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, true)
        clock.drain()
        XCTAssertEqual(terminal.sent, [down, enter])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "relay-actions", "the card redrew from the screen")
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, false)

        // The server's Back button sends its footer key.
        let back = try XCTUnwrap(chat.promptCards[.puck]?.prompt.panel?.actions.first { $0.title == "Back" })
        terminal.after = [F.mcpBack]
        chat.actOnPanel(.keys(back.keys), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent.last, Array("n".utf8))
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "MCP servers")
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.highlighted, 1)

        // Close: the prompt is back, and the card leaves one row.
        terminal.after = [F.mcpClosed]
        chat.actOnPanel(.keys(Array("n".utf8)), for: .puck)
        clock.drain()
        chat.refresh([snapshot(F.mcpClosed, inputBox: true)])
        XCTAssertNil(chat.promptCards[.puck])
        XCTAssertEqual(chat.messages(.puck).last?.text, "MCP servers · relay-actions")
        XCTAssertEqual(chat.messages(.puck).last?.status, .answered)
    }

    func testHooksEventThenBack() throws {
        let terminal = FakeTerminal(F.hooks)
        let (chat, clock) = chat(showing: F.hooks, through: terminal)
        terminal.after = [F.hooksSecond, F.hooksDetail]
        chat.actOnPanel(.row(1), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [down, enter])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "Command hook")

        terminal.after = [F.hooksBack]
        chat.actOnPanel(.keys(Array("n".utf8)), for: .puck)
        clock.drain()
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "Hooks")
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.highlighted, 1)
    }

    func testPermissionsAddARuleByTypingThenCancel() throws {
        let terminal = FakeTerminal(F.permissions)
        let (chat, clock) = chat(showing: F.permissions, through: terminal)

        // From the tab bar, Down reaches the list, then Enter opens the rule.
        terminal.after = [F.permissionsList, F.permissionsAddRule]
        chat.actOnPanel(.row(0), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [down, enter])
        let field = try XCTUnwrap(chat.promptCards[.puck]?.prompt.panel?.field)
        XCTAssertEqual(field.label, "Rule")
        XCTAssertEqual(AgentPromptText.placeholder(try XCTUnwrap(chat.promptCards[.puck]?.prompt), agent: "Puck"),
                       "Rule: e.g., WebFetch or Bash(ls *)")

        // The chat box types into the field as it changes.
        terminal.after = [F.permissionsAddRuleTyped]
        chat.editDraft("Bash(npm test", for: .puck)
        chat.editDraft("Bash(npm tes", for: .puck)
        chat.editDraft("Bash(npm test)", for: .puck)
        clock.drain()
        XCTAssertEqual(Array(terminal.sent.dropFirst(2)), [Array("Bash(npm test".utf8), [127], Array("t)".utf8)])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.field?.text, "Bash(npm test)", "the card shows the field")

        // Esc cancels the rule and empties the box with it.
        terminal.after = [F.permissionsAddRuleCancelled]
        chat.pressPanelKeys([27], for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent.last, [27])
        XCTAssertEqual(chat.drafts[.puck], "")
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "Permissions")
    }

    func testReturnInTheBoxPressesEnterInTheField() throws {
        let terminal = FakeTerminal(F.permissionsAddRule)
        let (chat, clock) = chat(showing: F.permissionsAddRule, through: terminal)
        terminal.after = [F.permissionsAddRuleTyped, F.permissionsList]
        chat.editDraft("Bash(npm test)", for: .puck)
        XCTAssertTrue(chat.send(to: .puck))
        clock.drain()
        XCTAssertEqual(terminal.sent, [Array("Bash(npm test)".utf8), enter])
        XCTAssertEqual(chat.drafts[.puck], "")

        // A panel with no field takes no message.
        let list = FakeTerminal(F.mcp)
        let (other, _) = self.chat(showing: F.mcp, through: list)
        other.editDraft("hello", for: .puck)
        XCTAssertFalse(other.send(to: .puck))
        XCTAssertEqual(list.sent, [])
        XCTAssertNotNil(other.promptCards[.puck]?.notice)
    }

    func testTabsAndTheEffortSliderSendArrows() throws {
        let terminal = FakeTerminal(F.permissionsList)
        let (chat, clock) = chat(showing: F.permissionsList, through: terminal)
        terminal.after = [F.permissionsAsk]
        chat.actOnPanel(.tab(2), for: .puck)
        clock.drain()
        XCTAssertEqual(terminal.sent, [AgentPromptPlan.right])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.activeTab, 2)

        let status = FakeTerminal(F.status)
        let (settings, settingsClock) = self.chat(showing: F.status, through: status)
        status.after = [F.statusConfig, F.statusUsage]
        settings.actOnPanel(.tab(2), for: .puck)
        settingsClock.drain()
        XCTAssertEqual(status.sent, [AgentPromptPlan.right, AgentPromptPlan.right])
        XCTAssertEqual(settings.promptCards[.puck]?.prompt.panel?.activeTab, 2)

        let effort = FakeTerminal(F.effort)
        let (slider, sliderClock) = self.chat(showing: F.effort, through: effort)
        effort.after = [F.effortHigh]
        slider.actOnPanel(.choose(2), for: .puck)
        sliderClock.drain()
        XCTAssertEqual(effort.sent, [AgentPromptPlan.right])
        XCTAssertNil(slider.promptCards[.puck]?.panelChoice, "sliding is not choosing until Save")
        effort.after = [F.effortCancelled]
        slider.actOnPanel(.keys(Array("n".utf8)), for: .puck)
        sliderClock.drain()
        slider.refresh([snapshot(F.effortCancelled, inputBox: true)])
        XCTAssertNil(slider.promptCards[.puck])
        XCTAssertEqual(slider.messages(.puck).last?.text, "Effort · closed")
    }

    func testAHighlightThatCannotReachItsRowStopsAndSaysSo() throws {
        // The screen never moves: the key took no effect.
        let stuck = FakeTerminal(F.mcp)
        let (chat, clock) = chat(showing: F.mcp, through: stuck)
        chat.actOnPanel(.row(3), for: .puck)
        clock.drain()
        XCTAssertEqual(stuck.sent, [down], "one key, never repeated")
        XCTAssertNotNil(chat.promptCards[.puck]?.notice)
        XCTAssertEqual(chat.promptCards[.puck]?.isSending, false)

        // Each step is planned from the screen the card shows.
        let plan = AgentPanelPlan.next(.row(label: "Reconnect", detail: nil, occurrence: 0), on: try panel(F.mcpServer))
        XCTAssertEqual(plan, .press(down, .move))
        XCTAssertEqual(AgentPanelPlan.next(.tab("Nowhere"), on: try panel(F.status)), .unreachable)
        XCTAssertNil(AgentPanelPlan.goal(.row(99), on: try panel(F.mcp)))
        let config = try panel(F.config)
        let disabled = try XCTUnwrap(config.rows.firstIndex { $0.disabled })
        XCTAssertNil(AgentPanelPlan.goal(.row(disabled), on: config), "a muted setting is not picked")
        // From the search, Up reaches the tab bar first.
        XCTAssertEqual(AgentPanelPlan.next(.tab("Usage"), on: config), .press(up, .focus))
    }

    func testCardsOtherThanPanelsKeepTheirBehaviour() throws {
        // The panel card's fingerprint stays while its screens change, so
        // nested screens never close and reopen it.
        let chat = AgentChatModel(store: AgentChatStore(directory: nil), link: Link())
        chat.refresh([snapshot(F.mcp)])
        chat.refresh([snapshot(F.mcp)])
        chat.refresh([snapshot(F.mcpServer)])
        XCTAssertEqual(chat.promptCards[.puck]?.prompt.panel?.title, "relay-actions")
        XCTAssertEqual(chat.promptCards[.puck]?.panelTitle, "MCP servers")
        XCTAssertTrue(chat.messages(.puck).isEmpty, "no record until it closes")
    }

    // MARK: The live terminal

    /// The app's own read of its terminal finds the bold, filled and muted
    /// runs the fixtures mark, and reads the same panel from them.
    func testTheTerminalReadsTheRunsThePanelReaderUses() throws {
        let view = RelayTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.getTerminal().resize(cols: 110, rows: 40)
        let fixture = F.permissions
        var text = "\u{1B}[2J\u{1B}[H"
        for (index, row) in fixture.rows.enumerated() {
            var line = ""
            for (offset, character) in row.enumerated() {
                func starts(_ runs: [Int: [Range<Int>]]) -> Bool { runs[index]?.contains { $0.lowerBound == offset } == true }
                func ends(_ runs: [Int: [Range<Int>]]) -> Bool { runs[index]?.contains { $0.upperBound == offset } == true }
                if ends(fixture.inverse) { line += "\u{1B}[27m" }
                if ends(fixture.bold) { line += "\u{1B}[22m" }
                if ends(fixture.filled) { line += "\u{1B}[49m" }
                if ends(fixture.muted) { line += "\u{1B}[39m" }
                if starts(fixture.inverse) { line += "\u{1B}[7m" }
                if starts(fixture.bold) { line += "\u{1B}[1m" }
                if starts(fixture.filled) { line += "\u{1B}[48;2;177;185;249m" }
                if starts(fixture.muted) { line += "\u{1B}[38;2;168;168;168m" }
                line.append(character)
            }
            text += line + "\u{1B}[0m" + (index + 1 < fixture.rows.count ? "\r\n" : "")
        }
        text += "\u{1B}[\(fixture.cursor.row + 1);\(fixture.cursor.col + 1)H"
        view.feed(text: text)
        let screen = try XCTUnwrap(view.readPromptScreen())
        XCTAssertEqual(screen.rows, fixture.rows)
        XCTAssertEqual(screen.filled[22], fixture.filled[22])
        XCTAssertEqual(screen.bold[22], fixture.bold[22])
        XCTAssertEqual(screen.muted[28], fixture.muted[28])
        XCTAssertEqual(AgentPrompt.parse(screen, style: .claude), AgentPrompt.parse(fixture, style: .claude))
    }

    // MARK: Rendering

    /// The cards for the commands the ticket names, in the Agents chat.
    func testPanelCardsRenderInTheChat() throws {
        guard let directory = ProcessInfo.processInfo.environment["RELAY_CHAT_RENDER_DIR"] else {
            throw XCTSkip("Set RELAY_CHAT_RENDER_DIR to render the panel cards")
        }
        for (name, screen) in [("mcp", F.mcp), ("permissions", F.permissionsList), ("add-rule", F.permissionsAddRuleTyped),
                               ("effort", F.effort), ("resume", F.resume), ("theme", F.theme), ("status", F.status)] {
            let chat = AgentChatModel(store: AgentChatStore(directory: nil), link: Link())
            chat.refresh([snapshot(screen)])
            chat.refresh([snapshot(screen)])
            XCTAssertNotNil(chat.promptCards[.puck]?.prompt.panel, name)
            let tabs = SessionAgent.allCases.map {
                AppState.PMTab(id: "project:built-in#tab-\($0.slug)", agent: $0, name: $0.name, isLive: true,
                               isActive: $0 == .puck)
            }
            let view = WorkspaceTerminalSurface(tabs: tabs, selectedID: "project:built-in#tab-puck",
                                                tabStates: chat.screen(.puck).tabs) {
                AgentChatPanel(model: chat, agent: .puck, canMessage: true, unavailableReason: nil,
                               workingDirectory: "/tmp")
            }
            .frame(width: 900, height: 900)
            .padding(12)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 924, height: 924)),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.orderFront(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            defer { window.close() }
            let content = try XCTUnwrap(window.contentView)
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            let url = URL(fileURLWithPath: directory).appendingPathComponent("rr641-\(name).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}

/// User, 2026-12-20: every Claude Code command menu opens as a card in a
/// narrow pane as it does in a wide one (screens from `CommandMenuAuditTests`).
final class AgentPanelNarrowTests: XCTestCase {
    typealias N = AgentPanelNarrowFixtures

    private func panel(_ screen: AgentPromptScreen) -> AgentPanel? {
        AgentPrompt.parse(screen, style: .claude)?.panel
    }

    func testAFooterBrokenInsideAHintIsStillTheFooter() throws {
        let effort = try XCTUnwrap(panel(N.effortNarrow))
        XCTAssertEqual(effort.actions.map(\.title), ["Use this session only", "Save", "Cancel"])
        let resume = try XCTUnwrap(panel(N.resumeNarrow))
        XCTAssertEqual(resume.actions.map(\.title),
                       ["Preview", "Show all projects", "Only show current branch", "Show all worktrees", "Rename",
                        "Archive", "Close"])
        let scroll = try XCTUnwrap(panel(N.scrollSpeedNarrow))
        XCTAssertEqual(scroll.actions.map(\.title), ["Reset to auto", "Save", "Cancel"])
    }

    func testAKeyOnItsOwnRowJoinsTheLineAboveIt() throws {
        let effort = try XCTUnwrap(panel(N.effortNarrow))
        XCTAssertNotNil(effort.chooser)
        XCTAssertEqual(effort.controls.map(\.label), ["Ultracode off"])
    }

    func testAValueSteppedWithArrowsIsAControl() throws {
        let scroll = try XCTUnwrap(panel(N.scrollSpeedNarrow))
        XCTAssertEqual(scroll.controls.map(\.label), ["Speed: 1 line per notch (auto)"])
        XCTAssertEqual(scroll.controls.first?.actions.map(\.keys), [AgentPromptPlan.left, AgentPromptPlan.right])
    }

    func testAPanelTallerThanThePaneScrollsAndCloses() throws {
        let status = try XCTUnwrap(panel(N.statusNarrow))
        XCTAssertEqual(status.title, "Settings")
        XCTAssertEqual(status.actions.map(\.title), ["Scroll up", "Scroll down", "Close"])
        XCTAssertFalse(status.blocks.contains { if case .text(let text, _) = $0 { return text.hasSuffix("↓") } else { return false } },
                       "The scroll mark is not text")
        let changelog = try XCTUnwrap(panel(N.changelog))
        XCTAssertEqual(changelog.title, "Changelog")
        XCTAssertEqual(changelog.actions.last?.keys, [27])
    }

    func testAWrappedDetailCarriesOnItsRow() throws {
        let export = try XCTUnwrap(panel(N.exportNarrow))
        XCTAssertEqual(export.rows.map(\.label), ["Copy to clipboard", "Save to file"])
        XCTAssertEqual(export.rows.first?.detail, "Copy the conversation to your system clipboard")
    }
}
