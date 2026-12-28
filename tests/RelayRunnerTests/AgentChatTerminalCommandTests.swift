import XCTest
import RelayRemoteProtocol
@testable import relay_runner

/// User, 2026-12-16: "/context reached me as text, so it didn't run". A
/// command for the CLI sent from the chat or the phone is typed as it is,
/// acknowledged once submitted, and what it printed comes back to the chat.
final class AgentChatTerminalCommandTests: XCTestCase {
    private final class FakeLink: AgentChatLinking {
        var onFrame: ((Frame) -> Void)?
        func send(_ frame: Frame) -> Bool { true }
        func connectIfNeeded() {}
        func close() {}
    }

    /// The phone's command gets its output back as a snippet; the Mac chat's
    /// shows it in the chat. Neither leaves the agent working.
    func testOutputGoesBackToWhereTheCommandWasSent() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl")
        let model = AgentChatModel(store: AgentChatStore(directory: nil), link: FakeLink())
        var clock = Date(timeIntervalSince1970: 7_000)
        model.now = { clock }
        var toPhone: [String] = []
        model.sendToPhone = { _, command, output in toPhone.append("\(command): \(output)") }
        let session = AgentChatSessionSnapshot(agent: .sky, journalPath: journal.path, turnActive: false,
                                               signals: .init(phase: .running, lastOutputAt: clock))
        model.refresh([session])

        func metadata(seq: Int, device: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["relay_command_seq": seq, "relay_command_id": "cmd-\(seq)",
                                                        "input_source": "remote", "device_id": device])
        }
        SwiftTermEmbeddedProcess.appendCommandTurn("/usage", metadata: try metadata(seq: 70, device: "phone-1"),
                                                   to: journal.path)
        SwiftTermEmbeddedProcess.appendCommandOutput("2% used", command: "/usage", to: journal.path)
        clock = clock.addingTimeInterval(1)
        model.refresh([session])
        XCTAssertEqual(toPhone, ["/usage: 2% used"])
        XCTAssertEqual(model.messages(.sky).map(\.text), ["/usage"], "the snippet comes back as the row")
        XCTAssertFalse(model.isWorking(.sky))

        SwiftTermEmbeddedProcess.appendCommandTurn("/usage", metadata: try metadata(seq: 71, device: AgentChatLink.deviceID),
                                                   to: journal.path)
        SwiftTermEmbeddedProcess.appendCommandOutput("3% used", command: "/usage", to: journal.path)
        clock = clock.addingTimeInterval(1)
        model.refresh([session])
        XCTAssertEqual(toPhone.count, 1)
        XCTAssertEqual(model.messages(.sky).last?.text, "```\n3% used\n```")
        XCTAssertFalse(model.isWorking(.sky))
    }

    func testATerminalCommandIsAcknowledgedOnceSubmittedForBothProviders() throws {
        for provider in ["claude", "codex"] {
            let spool = FileManager.default.temporaryDirectory
                .appendingPathComponent("terminal-command-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: spool) }
            func path(_ name: String) -> String { spool.appendingPathComponent(name).path }
            let paths = RelayVoiceCommandDelivery.Paths(
                command: path("voice_cmd_ready"), metadata: path("voice_cmd_ready.meta"),
                claimed: path("voice_cmd_claimed.json"), consumerAcknowledgement: path("voice_cmd_manual_ack.json"),
                commandState: path("voice_command_state.json"), providerTurns: path("voice_provider_turns_v2.json"),
                manualSubmissions: path("relay_terminal_manual_submission.json"),
                deliveryEvents: path("relay_terminal_delivery_events.jsonl"), actionJournal: path("events.jsonl"),
                voiceInput: path("voice_in.fifo"), heartbeat: path("voice_bridge_heartbeat")
            )
            let metadata: [String: Any] = [
                "relay_command_seq": 61, "relay_command_id": "cmd-61", "intent_id": "cmd-61",
                "provider": provider, "agent_prompt": "/context", "source_text": "/context",
                "action": "control", "terminal_command": true,
            ]
            let data = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
            try "/context\n".write(toFile: paths.command, atomically: true, encoding: .utf8)
            try data.write(to: URL(fileURLWithPath: paths.metadata))
            try data.write(to: URL(fileURLWithPath: paths.commandState))

            var sent: [String] = []
            var scheduled: [() -> Void] = []
            var submitted: [String] = []
            let delivery = RelayVoiceCommandDelivery(
                paths: paths,
                send: { sent.append(String(decoding: $0, as: UTF8.self)) },
                onTerminalCommandSubmitted: { text, _ in submitted.append(text) },
                schedule: { _, _, work in scheduled.append(work) },
                isRunning: { true },
                provider: provider
            )

            XCTAssertTrue(delivery.claimAndSendIfPossible(), provider)
            scheduled.removeFirst()()
            XCTAssertEqual(sent, ["/context", "\r"], provider)
            XCTAssertTrue(scheduled.isEmpty, "\(provider): no acknowledgement timer waits on a turn that never starts")
            XCTAssertEqual(submitted, ["/context"], provider)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.consumerAcknowledgement)), data, provider)
            XCTAssertFalse(delivery.isDeliveryBlocked, provider)
        }
    }

    func testCommandOutputFromTheSessionFileIsShownWithoutTerminalColours() throws {
        let line = try JSONSerialization.data(withJSONObject: [
            "type": "system", "subtype": "local_command", "timestamp": "2026-12-16T01:00:00.000Z",
            "content": "<local-command-stdout> \u{1B}[1mContext usage\u{1B}[22m\n\u{1B}[38;2;168;168;168m48.3k/500k tokens (10%)\u{1B}[39m</local-command-stdout>",
        ])
        var log = AgentChatProviderLog()
        guard case .commandOutput(let text, _)? = log.events(line).first else {
            return XCTFail("no command output")
        }
        XCTAssertEqual(text, "Context usage\n48.3k/500k tokens (10%)")

        let naming = try JSONSerialization.data(withJSONObject: [
            "type": "system", "subtype": "local_command",
            "content": "<command-name>/context</command-name>\n<command-message>context</command-message>",
        ])
        XCTAssertTrue(log.events(naming).isEmpty, "the line naming the command shows nothing")
    }

    private func userLine(_ content: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "type": "user", "timestamp": "2026-12-26T04:10:00.690Z",
            "message": ["role": "user", "content": content],
        ])
    }

    /// User, 2026-12-26: the phone never said the model had changed. Claude
    /// Code files "Set model to…" as a user message, "Kept model as…" not.
    func testAModelChangeFiledAsAUserMessageIsCommandOutput() throws {
        var log = AgentChatProviderLog()
        let set = "Set model to `Fable 5.2` and saved as your default for new sessions"
        guard case .commandOutput(let text, _)? = log.events(
            try userLine("<local-command-stdout>\(set)</local-command-stdout>")).first
        else { return XCTFail("no command output") }
        XCTAssertEqual(text, set)

        for silent in ["<command-name>/model</command-name>\n<command-message>model</command-message>",
                       "<local-command-caveat>The command below was run directly</local-command-caveat>",
                       "<local-command-stdout>(no content)</local-command-stdout>",
                       "<local-command-stdout>Compacted </local-command-stdout>",
                       "Why does it say <local-command-stdout>Set model</local-command-stdout>?"] {
            XCTAssertTrue(log.events(try userLine(silent)).isEmpty, silent)
        }
    }

    /// The menu the phone's command opened leaves a row of its own before
    /// the output arrives; the output still goes to the phone.
    func testOutputReachesThePhoneAfterItsMenuClosed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = directory.appendingPathComponent("relay_chat_events.jsonl")
        let model = AgentChatModel(store: AgentChatStore(directory: nil), link: FakeLink())
        var toPhone: [String] = []
        model.sendToPhone = { _, command, output in toPhone.append("\(command): \(output)") }
        let session = AgentChatSessionSnapshot(agent: .sky, journalPath: journal.path, turnActive: false,
                                               signals: .init(phase: .running, lastOutputAt: Date()))
        let phone = try JSONSerialization.data(withJSONObject: [
            "relay_command_seq": 72, "relay_command_id": "cmd-72", "input_source": "remote", "device_id": "phone-1",
        ])
        SwiftTermEmbeddedProcess.appendCommandTurn("/model", metadata: phone, to: journal.path)
        model.refresh([session])
        model.apply(.status(text: "Select model · Fable 5.2", kind: .notice, date: Date()), to: .sky)
        SwiftTermEmbeddedProcess.appendCommandOutput("Set model to Fable 5.2", command: "/model", to: journal.path)
        model.refresh([session])
        XCTAssertEqual(toPhone, ["/model: Set model to Fable 5.2"])
    }

    func testTheSettingsPanelIsReadUnderItsTabBar() {
        let screen = """
             /context all to expand
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          Settings  Status   Config   Usage   Stats

          Current session
          ┃                                    2% used
          Resets 1:40pm (Australia/Melbourne) · 5m of 5h


          Current week (all models)
          ████████████████▌                   ┃ 45% used
          Usage credits                                  ↓
        """
        XCTAssertEqual(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: screen).rows), """
        Current session
        ┃                                    2% used
        Resets 1:40pm (Australia/Melbourne) · 5m of 5h

        Current week (all models)
        ████████████████▌                   ┃ 45% used
        Usage credits
        """)
        XCTAssertNil(AgentChatCommandOutput.claudePanel(["❯ /context", "  ⎿  Context usage"]))
    }

    /// Every panel a command opens in Claude Code 2.1.348 that the chat
    /// cannot answer as a card, from the audit's screens: an edge, an edge
    /// with a notice in it, and a panel taller than the screen.
    func testClaudePanelsAreReadUnderTheirEdge() {
        let effort = """
        ❯ /model
          ⎿  Kept model as Fable 5.2
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
          Effort

                   low     medium     high
          ←/→ to adjust · s to use this session only · enter to save · n to cancel
        """
        XCTAssertEqual(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: effort).rows),
                       "Effort\n\n         low     medium     high")

        let remote = """
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔ No items imported. ▔
          Remote environment
          ❯ Default    env_01D4
          ↑/↓ to navigate · enter to select · n to cancel
        """
        XCTAssertEqual(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: remote).rows),
                       "Remote environment\n❯ Default    env_01D4")

        let permissions = """
          Permissions  Recently blocked   Allow   Ask   Deny
          Claude Code won't ask before using allowed tools.
          ❯ Add a new rule…
            mcp__relay__click
            ↓ 32 more
          ↓ to navigate · ←/→ to switch · / to search · n to close
        """
        XCTAssertEqual(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: permissions).rows), """
        Claude Code won't ask before using allowed tools.
        ❯ Add a new rule…
          mcp__relay__click
          ↓ 32 more
        """)

        // The prompt box during a turn is no panel, whatever its footer says.
        let working = """
          ⎿  Listed 1 directory
        ────────────────────────────────────────
        ❯
        ────────────────────────────────────────
          ⏸ manual mode on · esc to interrupt
        """
        XCTAssertNil(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: working).rows))
    }

    /// Codex prints `/status` and `/diff` only to the screen: the chat gets
    /// the rows the command added, without the composer it had before.
    func testCodexScreenOutputIsWhatTheCommandAdded() {
        let before = ["• Ran git status", "", "› ", "", "  ? for shortcuts"]
        let after = ["• Ran git status", "", "  Thread usage:  50 credits", "    Models:  GPT-6-Sol 80%", "",
                     "› ", "", "  ? for shortcuts"]
        XCTAssertEqual(AgentChatCommandOutput.addedRows(after, before: before),
                       "Thread usage:  50 credits\n  Models:  GPT-6-Sol 80%")
        XCTAssertNil(AgentChatCommandOutput.addedRows(before, before: before))
        XCTAssertTrue(AgentChatCommandOutput.codexScreenCommands.contains(AgentChatCommandOutput.name("/status verbose")))
        XCTAssertFalse(AgentChatCommandOutput.codexScreenCommands.contains(AgentChatCommandOutput.name("/review")))
    }

    /// Codex's model picker, as its own snapshot test draws it, is no card
    /// the chat can answer: its text goes to the chat and the terminal closes
    /// it, and `/model <name>` answers it from the chat.
    func testCodexsModelPickerGoesToTheChatAsText() {
        let before = ["• Ran git status", "", "› ", "", "  ? for shortcuts"]
        let popup = [
            "• Ran git status", "", "  Select Model and Effort", "",
            "  2. GPT-6-Astra        Frontier intelligence for the most demanding work.",
            "› 9. GPT-5.5 (current)  Legacy coding model.", "",
            "  enter select · esc back",
        ]
        XCTAssertNil(AgentPrompt.parse(AgentPromptScreen(rows: popup), style: .codex))
        XCTAssertEqual(AgentChatCommandOutput.addedRows(popup, before: before), """
          Select Model and Effort

          2. GPT-6-Astra        Frontier intelligence for the most demanding work.
        › 9. GPT-5.5 (current)  Legacy coding model.
        """)
    }

    /// The chat's menus list each CLI's current commands.
    func testTheCommandMenusListTodaysCommands() {
        let claude = Set(AgentChatCommandCatalog.claudeBuiltIns.map(\.name))
        let codex = Set(AgentChatCommandCatalog.codexBuiltIns.map(\.name))
        for name in ["context", "usage", "effort", "help", "mcp", "rewind", "goal"] { XCTAssertTrue(claude.contains(name), name) }
        for name in ["status", "permissions", "pwd", "plan", "usage"] { XCTAssertTrue(codex.contains(name), name) }
        XCTAssertFalse(codex.contains("approvals"), "renamed /permissions in Codex")
    }

    func testAPanelCapturedByTheTerminalReachesTheChat() throws {
        let journal = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: journal) }
        SwiftTermEmbeddedProcess.appendCommandOutput("Current session\n2% used", command: "/usage", to: journal.path)
        let line = try XCTUnwrap(String(contentsOf: journal, encoding: .utf8).split(separator: "\n").first)
        guard case .commandOutput(let text, _)? = AgentChatEvent.journalLine(Data(line.utf8)) else {
            return XCTFail("no command output")
        }
        XCTAssertEqual(text, "Current session\n2% used")

        var transcript = AgentChatTranscript()
        XCTAssertTrue(transcript.apply(.commandOutput(text: text, date: Date())))
        XCTAssertEqual(transcript.messages.last?.text, "```\nCurrent session\n2% used\n```")
        XCTAssertEqual(transcript.messages.last?.role, .agent)
    }
}
