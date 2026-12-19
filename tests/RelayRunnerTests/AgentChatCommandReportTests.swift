import XCTest
@testable import relay_runner

/// RR-642: what a command that only prints sends to the chat is drawn as
/// chat parts (a bar, tables, Markdown, a coloured diff), not a copy of the
/// terminal; anything else keeps its fixed-width block.
final class AgentChatCommandReportTests: XCTestCase {
    private typealias Report = AgentChatCommandReport
    private typealias Fixtures = AgentChatCommandFixtures

    private func panel(_ screen: String) throws -> String {
        try XCTUnwrap(AgentChatCommandOutput.claudePanel(AgentPromptScreen(text: screen).rows))
    }

    private func report(_ text: String) throws -> [Report.Part] {
        try XCTUnwrap(Report.parse(text), text).parts
    }

    func testContextIsAUsageBarAndACategoryTable() throws {
        let line = try JSONSerialization.data(withJSONObject: [
            "type": "system", "subtype": "local_command", "timestamp": "2026-12-19T00:00:00.000Z",
            "content": Fixtures.contextSessionContent,
        ])
        var log = AgentChatProviderLog()
        guard case .commandOutput(let text, _)? = log.events(line).first else { return XCTFail("no command output") }
        let parts = try report(text)
        XCTAssertEqual(parts[0], .meter(.init(title: "Fable 5.2", value: "49.9k / 500k tokens",
                                              detail: "claude-fable-5-2", used: 10)))
        guard case .table(let title, let header, let rows) = parts[1] else { return XCTFail("no table: \(parts)") }
        XCTAssertEqual(title, "Estimated tokens by category")
        XCTAssertEqual(header, ["Category", "Tokens", "Share"])
        XCTAssertEqual(rows.map { $0[0] }, ["System prompt", "System tools", "MCP tools", "MCP server instructions",
                                            "Memory files", "Skills", "Messages", "Free space", "Autocompact buffer"])
        XCTAssertEqual(rows[0], ["System prompt", "4.5k", "0.9%"])
        XCTAssertEqual(rows[4], ["Memory files", "877", "0.2%"])
        XCTAssertEqual(Array(parts[2...]), [
            .fields(title: nil, fields: [.init(name: "Auto-compact window", value: "500k tokens")]),
            .markdown("264 MCP tools (loaded on-demand) · 118 skills\n/context all to expand"),
        ])
    }

    func testContextAllFoldsItsLists() throws {
        let parts = try report(Fixtures.contextAll)
        let lists = parts.compactMap { part -> (String, [Report.Group])? in
            guard case .list(let title, let groups) = part else { return nil }
            return (title, groups)
        }
        XCTAssertEqual(lists.map(\.0), ["MCP tools · /mcp (loaded on-demand)", "Skills · /skills"])
        XCTAssertEqual(lists[0].1, [
            .init(name: "Loaded", items: ["mcp__claude_ai_Claude_Docs__batch: 150 tokens",
                                          "mcp__claude_ai_Claude_Docs__guide: 215 tokens"]),
            .init(name: "Available", items: ["mcp__claude_ai_Claude_Docs__create", "mcp__claude_ai_Claude_Docs__delete"]),
        ])
        XCTAssertEqual(lists[1].1.map(\.name), ["User", "claude.ai sync", "MCP", "Built-in"])
    }

    /// `/cost` opens the Settings panel's Usage tab: the session's cost as a
    /// table, each limit as a bar.
    func testCostIsATableAndBars() throws {
        let parts = try report(try panel(Fixtures.costScreen))
        XCTAssertEqual(parts.first, .fields(title: "Session", fields: [
            .init(name: "Estimated cost", value: "$0.0000"),
            .init(name: "Total duration (API)", value: "0s"),
            .init(name: "Total duration (wall)", value: "29s"),
            .init(name: "Total code changes", value: "0 lines added, 0 lines removed"),
            .init(name: "Usage", value: "0 input, 0 output, 0 cache read, 0 cache write"),
        ]))
        let meters = parts.compactMap { part -> Report.Meter? in
            if case .meter(let meter) = part { return meter }
            return nil
        }
        XCTAssertEqual(meters, [
            .init(title: "Current session", value: "6% used",
                  detail: "Resets 3:30pm (Australia/Melbourne) · 8m of 5h", used: 6),
            .init(title: "Current week (all models)", value: "5% used",
                  detail: "Resets Dec 23 at 12pm (Australia/Melbourne) · day 3 of 7", used: 5),
            .init(title: "Current week (Fable)", value: "0% used",
                  detail: "Resets Dec 23 at 12pm (Australia/Melbourne)", used: 0),
        ])
        XCTAssertTrue(parts.contains(.table(title: nil, header: ["MCP servers", "% of usage"], rows: [
            ["figma-remote", "12%"], ["relay-app", "1%"], ["relay-orchestrator", "1%"],
        ])))
        // A sentence the panel wrapped is one line again.
        XCTAssertTrue(parts.contains { part in
            guard case .markdown(let text) = part else { return false }
            return text.contains("share covers whole sessions, not only subagents")
        })
    }

    /// `/stats` opens the Stats tab: its figures, two to a row, as a table,
    /// and the activity heatmap kept as the picture it is.
    func testStatsIsATableAndAHeatmap() throws {
        let parts = try report(try panel(Fixtures.statsScreen))
        let fields = parts.flatMap { part -> [Report.Field] in
            if case .fields(_, let fields) = part { return fields }
            return []
        }
        XCTAssertEqual(fields.map(\.name), ["Favorite model", "Total tokens", "Sessions", "Longest session",
                                            "Active days", "Longest streak", "Most active day", "Current streak"])
        XCTAssertEqual(fields.first?.value, "Opus 5.5")
        guard let picture = parts.lazy.compactMap({ part -> String? in
            if case .picture(let text) = part { return text }
            return nil
        }).first else { return XCTFail("no heatmap: \(parts)") }
        let rows = picture.components(separatedBy: "\n")
        XCTAssertTrue(rows.first?.contains("Jan Feb Mar") == true, picture)
        XCTAssertEqual(rows.last, "    Less ░ ▒ ▓ █ More")
        XCTAssertEqual(rows.filter { $0.contains("·") }.count, 7)
    }

    func testTheChangelogIsMarkdown() throws {
        let parts = try report(try panel(Fixtures.changelogScreen))
        guard case .markdown(let text) = parts.first, parts.count == 1 else { return XCTFail("\(parts)") }
        let blocks = AgentChatMarkdown.blocks(text)
        XCTAssertEqual(blocks.first, .heading(level: 3, text: "Changelog"))
        guard case .table(let header, let rows) = blocks[1] else { return XCTFail("\(blocks)") }
        XCTAssertEqual(header, ["Version", "Changes"])
        XCTAssertEqual(rows.first, ["Everything new", "35 features · 221 fixes · 80 other changes"])
        XCTAssertEqual(rows.last, ["2.1.347", "19 features · 61 fixes · 29 other changes"])
        XCTAssertEqual(Array(blocks[2...]), [.paragraph("You updated from 2.1.348"),
                                             .paragraph("432 older versions in the terminal")])
    }

    /// What `/copy` and `/export` print, recorded from Claude Code 2.1.353.
    func testCopyAndExportConfirmationsAreText() throws {
        for printed in ["No assistant message to copy", "Export cancelled",
                        "Conversation exported to /private/tmp/proj/conversation-2026-12-19-104818.txt"] {
            XCTAssertEqual(try report(printed), [.markdown(printed)])
        }
    }

    /// Codex `/status` from its snapshot (Codex itself not run): the rows
    /// the command added, as a table with the context window and limits as bars.
    func testCodexStatusIsATableWithBars() throws {
        let before = ["• Ran git status", "", "› ", "", "  ? for shortcuts"]
        let rows = Fixtures.codexStatusRows.components(separatedBy: "\n")
        let printed = try XCTUnwrap(AgentChatCommandOutput.addedRows(Array(before.prefix(2)) + rows + Array(before.dropFirst(2)),
                                                                     before: before))
        let parts = try report(printed)
        XCTAssertEqual(parts, [
            .markdown("### OpenAI Codex (v0.167.0)"),
            .markdown("Visit https://chatgpt.com/settings/usage for up-to-date\ninformation on rate limits and credits"),
            .fields(title: nil, fields: [
                .init(name: "Model", value: "gpt-5.1-codex (reasoning none, summaries auto)"),
                .init(name: "Directory", value: "[[workspace]]"),
                .init(name: "Permissions", value: "Custom (workspace with network access, Ask for approval)"),
                .init(name: "Agents.md", value: "<none>"),
                .init(name: "Account", value: "user@example.com (Pro 200)"),
            ]),
            .meter(.init(title: "Context window", value: "100% left", detail: "2.2K used / 272K", used: 0)),
            .meter(.init(title: "5h limit", value: "55% left", detail: "resets 09:25", used: 45)),
            .meter(.init(title: "Weekly limit", value: "70% left", detail: "resets 09:55", used: 30)),
            .fields(title: nil, fields: [.init(name: "Credits", value: "Available")]),
        ])
    }

    /// Codex `/diff` in its pager (Codex itself not run): the diff's lines,
    /// coloured, without the pager's title, filler, rule and keys.
    func testCodexDiffIsAColouredDiff() throws {
        let before = ["• Ran git status", "", "› ", "", "  ? for shortcuts"]
        let printed = try XCTUnwrap(AgentChatCommandOutput.addedRows(Fixtures.codexDiffRows.components(separatedBy: "\n"),
                                                                     before: before))
        XCTAssertEqual(try report(printed), [.diff([
            .init(kind: .header, text: "README.md"),
            .init(kind: .more, text: "@@ -1,3 +1,4 @@"),
            .init(kind: .context, text: "# Demo"),
            .init(kind: .removed, text: "Old line"),
            .init(kind: .added, text: "New line"),
            .init(kind: .added, text: "Another line"),
            .init(kind: .context, text: "End"),
        ])])
        XCTAssertEqual(try report("/ D I F F / / / / /\nNo changes detected.\n~\n~"), [.markdown("No changes detected.")])
    }

    func testOutputTheChatDoesNotKnowKeepsItsBlock() {
        for printed in ["Thread usage:  50 credits\n  Models:  GPT-6-Sol 80%",
                        "Manage MCP servers\n❯ relay-app · ✔ connected\n  figma-remote · ✔ connected",
                        "/Users/me/dev/project", "Kept model as Fable 5.2"] {
            XCTAssertNil(Report.parse(printed), printed)
        }
        var transcript = AgentChatTranscript()
        transcript.apply(.commandOutput(text: "/Users/me/dev/project", date: Date()))
        XCTAssertNil(transcript.messages.last?.report)
        XCTAssertEqual(transcript.messages.last?.text, "```\n/Users/me/dev/project\n```")
    }

    /// A recognised output keeps the text as printed, for copying, and is
    /// saved with its parts.
    func testTheTranscriptKeepsTheReportWithThePrintedText() throws {
        let text = try panel(Fixtures.costScreen)
        var transcript = AgentChatTranscript()
        XCTAssertTrue(transcript.apply(.commandOutput(text: text, date: Date())))
        let message = try XCTUnwrap(transcript.messages.last)
        XCTAssertEqual(message.text, "```\n\(text)\n```")
        XCTAssertEqual(message.report, Report.parse(text))
        let saved = try JSONDecoder().decode(AgentChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(saved, message)
    }

    /// Claude Code 2.1.353's `/doctor` is a turn of the model's, not printed
    /// output: its session file files the command as the user's prompt, and
    /// the reply arrives as the turn's final message, drawn as Markdown.
    func testDoctorIsATurnWhoseReplyIsMarkdown() throws {
        let line = try JSONSerialization.data(withJSONObject: [
            "type": "user", "timestamp": "2026-12-19T00:00:00.000Z",
            "message": ["role": "user", "content": "<command-message>doctor</command-message>\n<command-name>/doctor</command-name>"],
        ])
        var log = AgentChatProviderLog()
        XCTAssertTrue(log.events(line).isEmpty)
        var transcript = AgentChatTranscript()
        transcript.apply(.userTurn(text: "/doctor", source: .chat, commandSeq: 5, date: Date()))
        transcript.apply(.finalMessage(text: "## Setup\n\n- Version is current\n- `claude doctor` passed", date: Date()))
        XCTAssertNil(transcript.messages.last?.report)
        XCTAssertEqual(AgentChatMarkdown.blocks(transcript.messages.last?.text ?? "").first,
                       .heading(level: 2, text: "Setup"))
    }

    func testTheBarLightsAtLeastOneDotForAnyUse() {
        XCTAssertEqual(AgentChatDotBar.lit(0, of: 40), 0)
        XCTAssertEqual(AgentChatDotBar.lit(0.5, of: 40), 1)
        XCTAssertEqual(AgentChatDotBar.lit(10, of: 40), 4)
        XCTAssertEqual(AgentChatDotBar.lit(100, of: 40), 40)
    }
}
