import XCTest
@testable import relay_runner

/// The chat lists the agent's commands and skills as `/` is typed, as
/// Claude Code's TUI does.
final class AgentChatCommandsTests: XCTestCase {
    private var home: URL!
    private var project: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        project = root.appendingPathComponent("project", isDirectory: true)
        try write("---\nname: figma-use\ndescription: \"Use Figma's plugin API\"\n---\n# Body", to: "home/.claude/skills/figma-use/SKILL.md")
        try write("# Status report\n\nStart the dev server and report.", to: "home/.claude/commands/status-report.md")
        try write("---\ndescription: Deploy the site\n---\nSteps", to: "home/.claude/commands/ops/deploy.md")
        try write("---\ndescription: The project's own release\n---\n", to: "project/.claude/commands/release.md")
        try write("---\ndescription: The user's release\n---\n", to: "home/.claude/commands/release.md")
        let plugin = root.appendingPathComponent("plugin", isDirectory: true)
        try write("---\ndescription: Look up symbols\n---\n", to: "plugin/skills/lookup/SKILL.md")
        let installed = #"{"version":2,"plugins":{"swift-lsp@claude-plugins-official":[{"installPath":"\#(plugin.path)"}]}}"#
        try write(installed, to: "home/.claude/plugins/installed_plugins.json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    private func write(_ text: String, to path: String) throws {
        let url = home.deletingLastPathComponent().appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func claude() -> [AgentChatCommand] {
        AgentChatCommandCatalog.commands(provider: .claude, workingDirectory: project.path, home: home)
    }

    func testClaudeListsItsOwnCommandsThenSkillsCommandsAndPlugins() throws {
        let commands = claude()
        let byName = Dictionary(commands.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byName["compact"]?.kind, .builtIn)
        XCTAssertEqual(byName["figma-use"], AgentChatCommand(trigger: "/", name: "figma-use",
                                                             detail: "Use Figma's plugin API", kind: .skill))
        XCTAssertEqual(byName["status-report"]?.detail, "Start the dev server and report.")
        XCTAssertEqual(byName["ops:deploy"]?.detail, "Deploy the site")
        XCTAssertEqual(byName["swift-lsp:lookup"]?.detail, "Look up symbols")
        // The project's command of a name comes before the user's.
        XCTAssertEqual(commands.filter { $0.name == "release" }.map(\.detail), ["The project's own release"])
        XCTAssertTrue(commands.allSatisfy { $0.trigger == "/" })
    }

    func testSlashOnlyOpensTheListAsTheMessagesFirstWord() throws {
        XCTAssertEqual(AgentChatCommandQuery(draft: "/", provider: .claude)?.prefix, "")
        XCTAssertEqual(AgentChatCommandQuery(draft: "/fig", provider: .claude)?.prefix, "fig")
        XCTAssertNil(AgentChatCommandQuery(draft: "/figma-use ", provider: .claude), "a space ends the name")
        XCTAssertNil(AgentChatCommandQuery(draft: "see /tmp", provider: .claude), "a path mid-message")
        XCTAssertNil(AgentChatCommandQuery(draft: "$skill", provider: .claude), "$ is Codex's")
        XCTAssertNil(AgentChatCommandQuery(draft: "", provider: .claude))
    }

    func testMatchesStartWithTheTypedNameThenContainIt() throws {
        let commands = claude()
        let query = try XCTUnwrap(AgentChatCommandQuery(draft: "/re", provider: .claude))
        let names = AgentChatCommandCatalog.matches(query, in: commands, limit: 100).map(\.name)
        XCTAssertEqual(Array(names.prefix(4)), ["recap", "reload-plugins", "reload-skills", "remote-env"])
        XCTAssertTrue(names.contains("release"))
        XCTAssertTrue(names.contains("status-report"), "contains 're'")
        XCTAssertLessThan(names.firstIndex(of: "release")!, names.firstIndex(of: "status-report")!)
        XCTAssertEqual(AgentChatCommandCatalog.matches(query, in: commands, limit: 3).count, 3)
    }

    func testCompletingReplacesTheTypedNameAndLeavesASpace() throws {
        let query = try XCTUnwrap(AgentChatCommandQuery(draft: "/fig", provider: .claude))
        let skill = AgentChatCommand(trigger: "/", name: "figma-use", detail: "", kind: .skill)
        XCTAssertEqual(query.complete("/fig", with: skill), "/figma-use ")
    }

    func testFrontMatterAndFirstLine() {
        XCTAssertEqual(AgentChatCommandCatalog.frontMatter("---\nname: a\ndescription: 'b: c'\n---\nx"),
                       ["name": "a", "description": "b: c"])
        XCTAssertEqual(AgentChatCommandCatalog.frontMatter("no front matter"), [:])
        XCTAssertEqual(AgentChatCommandCatalog.firstLine("---\nname: a\n---\n\n# Title\nThe line."), "The line.")
    }

    func testTheListIsReadOnceThenKeptBriefly() throws {
        var list = AgentChatCommandList()
        let start = Date()
        list.loadIfStale(provider: .claude, workingDirectory: nil, now: start)
        let first = list.all.count
        XCTAssertGreaterThan(first, 0)
        list.dismiss("/x")
        XCTAssertTrue(list.isDismissed("/x"))
        XCTAssertFalse(list.isDismissed("/xy"), "typing on opens it again")
    }

    // MARK: History

    func testUpAndDownStepThroughTypedMessagesInAnEmptyBox() {
        let date = Date(timeIntervalSince1970: 0)
        var history = AgentChatHistory([
            AgentChatMessage(role: .user, text: "first", date: date, source: .chat),
            AgentChatMessage(role: .agent, text: "a reply", date: date),
            AgentChatMessage(role: .user, text: "spoken", date: date, source: .voice),
            AgentChatMessage(role: .user, text: "in the terminal", date: date, source: .terminal),
            AgentChatMessage(role: .user, text: "newest", date: date, source: .chat),
        ])
        XCTAssertEqual(history.entries, ["first", "in the terminal", "newest"], "only typed messages")
        XCTAssertTrue(history.owns(""))
        XCTAssertFalse(history.owns("a draft"), "Up in a draft moves the cursor instead")
        XCTAssertEqual(history.older(), "newest")
        XCTAssertTrue(history.owns("newest"))
        XCTAssertFalse(history.owns("newest, edited"))
        XCTAssertEqual(history.older(), "in the terminal")
        XCTAssertEqual(history.older(), "first")
        XCTAssertNil(history.older(), "the oldest stays")
        XCTAssertEqual(history.newer(), "in the terminal")
        XCTAssertEqual(history.newer(), "newest")
        XCTAssertEqual(history.newer(), "", "past the newest, the empty box")
        XCTAssertNil(history.newer())
    }

    // MARK: Permission mode

    private func screen(_ status: String) -> AgentPromptScreen {
        AgentPromptScreen(text: """
        ⏺ The plan mode on the left was discussed.

        ────────────────────────────────────────
        ❯ \u{00A0}
        ────────────────────────────────────────
          \(status)
        """)
    }

    func testTheModeIsReadFromUnderClaudeCodesPromptBox() {
        XCTAssertEqual(AgentChatPermissionMode.parse(screen("⏸ plan mode on (shift+tab to cycle)")), "Plan mode")
        XCTAssertEqual(AgentChatPermissionMode.parse(screen("⏵⏵ accept edits on (shift+tab to cycle)")), "Accept edits")
        XCTAssertEqual(AgentChatPermissionMode.parse(
            screen("⏵⏵ bypass permissions on (shift+tab to cycle) · 2 background tasks")), "Bypass permissions")
        XCTAssertNil(AgentChatPermissionMode.parse(screen("? for shortcuts")), "the default mode draws no mode")
        XCTAssertNil(AgentChatPermissionMode.parse(AgentPromptScreen(text: "⏸ plan mode on\nno box")),
                     "output above no box is not the status line")
        XCTAssertEqual(AgentChatPermissionMode.cycleKeys, [27, 91, 90], "Shift-Tab")
    }

    // MARK: Files

    func testAtListsTheProjectsFilesAndFoldersInEitherCLI() throws {
        try write("x", to: "project/README.md")
        try write("x", to: "project/Sources/Chat/AgentChatView.swift")
        try write("x", to: "project/Sources/Chat/AgentChatModel.swift")
        try write("x", to: "project/node_modules/left-pad/index.js")
        let files = AgentChatCommandCatalog.files(in: project.path)
        let names = files.map(\.name)
        XCTAssertTrue(files.allSatisfy { $0.trigger == "@" && $0.kind == .file })
        XCTAssertEqual(Array(names.prefix(2)), ["README.md", "Sources/"], "the top of the project first")
        XCTAssertTrue(names.contains("Sources/Chat/"))
        XCTAssertTrue(names.contains("Sources/Chat/AgentChatView.swift"))
        XCTAssertFalse(names.contains { $0.contains("node_modules") || $0.hasPrefix(".claude") })

        for provider in [GeneralConfig.AgentProvider.claude, .codex] {
            let query = try XCTUnwrap(AgentChatCommandQuery(draft: "look at @chatv", provider: provider))
            XCTAssertEqual(AgentChatCommandCatalog.matches(query, in: files).map(\.name), ["Sources/Chat/AgentChatView.swift"])
            XCTAssertEqual(query.complete("look at @chatv", with: files.first { $0.name.hasSuffix("View.swift") }!),
                           "look at @Sources/Chat/AgentChatView.swift ")
        }
        let folder = try XCTUnwrap(AgentChatCommandQuery(draft: "@chat", provider: .claude))
        XCTAssertEqual(AgentChatCommandCatalog.matches(folder, in: files).first?.name, "Sources/Chat/",
                       "a folder named by its last part comes first")
        XCTAssertNil(AgentChatCommandQuery(draft: "mail me@example.com", provider: .claude), "@ inside a word")
    }

    func testInARepositoryGitsIgnoredFilesStayOut() throws {
        try write("build/\n", to: "project/.gitignore")
        try write("x", to: "project/main.swift")
        try write("x", to: "project/build/main.o")
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", project.path, "init", "-q"]
        try git.run()
        git.waitUntilExit()
        let names = AgentChatCommandCatalog.files(in: project.path).map(\.name)
        XCTAssertTrue(names.contains("main.swift"), "untracked but not ignored")
        XCTAssertFalse(names.contains { $0.hasPrefix("build") })
    }
}
