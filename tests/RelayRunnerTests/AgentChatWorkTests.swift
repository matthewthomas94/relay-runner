import XCTest
@testable import relay_runner

/// The chat shows the agent's tool calls, diffs, to-do list and context use
/// from Claude Code's own transcript, as the TUI does (user, 2026-12-15).
final class AgentChatWorkTests: XCTestCase {
    /// The working row says what the running call is doing, not just "working".
    func testARunningStepNamesWhatTheAgentIsDoing() {
        func step(_ verb: String) -> AgentChatToolStep {
            AgentChatToolStep(id: verb, tool: verb, verb: verb, target: "x")
        }
        XCTAssertEqual(step("Ran").activity, "running a command")
        XCTAssertEqual(step("Read").activity, "reading files")
        XCTAssertEqual(step("Edited").activity, "editing files")
        XCTAssertEqual(step("Wrote").activity, "editing files")
        XCTAssertEqual(step("Searched").activity, "searching the code")
        XCTAssertEqual(step("Searched the web").activity, "searching the web")
        XCTAssertEqual(step("Fetched").activity, "reading a web page")
        XCTAssertEqual(step("Asked").activity, "working with an agent")
        XCTAssertEqual(step("Used").activity, "using a tool")
    }

    private func line(_ json: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: json)
    }

    private func assistant(_ blocks: [[String: Any]], usage: [String: Any]? = nil,
                           at time: String = "2026-12-15T12:00:00.000Z", sidechain: Bool = false) -> Data {
        var message: [String: Any] = ["role": "assistant", "content": blocks]
        message["usage"] = usage
        return line(["type": "assistant", "timestamp": time, "isSidechain": sidechain, "message": message])
    }

    private func result(_ id: String, error: Bool = false, content: String = "ok",
                        at time: String = "2026-12-15T12:00:01.000Z") -> Data {
        line(["type": "user", "timestamp": time, "message": ["role": "user", "content": [
            ["type": "tool_result", "tool_use_id": id, "is_error": error, "content": content],
        ]]])
    }

    func testClaudeToolCallsBecomeStepsWithTheirDiffAndResult() throws {
        var log = AgentChatProviderLog()
        let started = log.events(assistant([
            ["type": "text", "text": "Fixing it."],
            ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "swift build\necho done"]],
            ["type": "tool_use", "id": "t2", "name": "Edit", "input": [
                "file_path": "/repo/Sources/App.swift",
                "old_string": "let a = 1\nlet b = 2\nlet c = 3",
                "new_string": "let a = 1\nlet b = 20\nlet c = 3",
            ]],
        ], usage: ["input_tokens": 10, "cache_read_input_tokens": 80_000, "cache_creation_input_tokens": 2000,
                   "output_tokens": 500]))
        guard case .toolStarted(let bash, _) = started[0], case .toolStarted(let edit, _) = started[1],
              case .context(let use) = started[2] else { return XCTFail("\(started)") }
        XCTAssertEqual(bash.verb, "Ran")
        XCTAssertEqual(bash.target, "swift build …", "the first line of a script")
        XCTAssertEqual(edit.verb, "Edited")
        XCTAssertEqual(edit.diff, [AgentChatDiffLine(kind: .removed, text: "let b = 2"),
                                   AgentChatDiffLine(kind: .added, text: "let b = 20")],
                       "the lines both strings share are left out")
        XCTAssertEqual(edit.added, 1)
        XCTAssertEqual(use, AgentChatContextUse(tokens: 82_510))
        XCTAssertEqual(use.label, "83k context")

        XCTAssertEqual(log.events(result("t1", error: true)).first,
                       .toolFinished(id: "t1", failed: true, date: AgentChatProviderLog.date("2026-12-15T12:00:01.000Z")!))
        XCTAssertTrue(log.events(result("unknown")).isEmpty, "a result whose call was never read")
        XCTAssertTrue(log.events(assistant([["type": "tool_use", "id": "s1", "name": "Bash",
                                              "input": ["command": "ls"]]], sidechain: true)).isEmpty,
                      "a subagent's own calls")
    }

    func testToolCallsInARowShareOneRowThatTheTurnEnds() {
        let date = Date(timeIntervalSince1970: 1000)
        var transcript = AgentChatTranscript()
        transcript.apply(.userTurn(text: "Fix it", source: .chat, commandSeq: nil, date: date))
        let ran = AgentChatToolStep(id: "1", tool: "Bash", verb: "Ran", target: "swift build")
        let read = AgentChatToolStep(id: "2", tool: "Read", verb: "Read", target: "/repo/a.swift")
        XCTAssertTrue(transcript.apply(.toolStarted(ran, date: date)))
        XCTAssertTrue(transcript.apply(.toolStarted(read, date: date)))
        XCTAssertFalse(transcript.apply(.toolStarted(read, date: date)), "the same call read twice")
        XCTAssertEqual(transcript.messages.count, 2)
        XCTAssertEqual(transcript.messages.last?.tools?.map(\.id), ["1", "2"])

        XCTAssertTrue(transcript.apply(.toolFinished(id: "1", failed: false, date: date)))
        XCTAssertEqual(transcript.messages.last?.tools?.map(\.state), [.done, .running])
        transcript.apply(.finalMessage(text: "Fixed.", date: date))
        XCTAssertTrue(transcript.apply(.toolStarted(AgentChatToolStep(id: "3", tool: "Bash", verb: "Ran", target: "ls"),
                                                    date: date)))
        XCTAssertEqual(transcript.messages.count, 4, "a call after the reply starts a new row")
        XCTAssertTrue(transcript.endRunningTools())
        XCTAssertFalse(transcript.messages.contains { $0.tools?.contains { $0.state == .running } == true },
                       "a call with no result ends with its turn")
        for index in 0..<AgentChatTranscript.toolsPerRow {
            transcript.apply(.toolStarted(AgentChatToolStep(id: "many-\(index)", tool: "Read", verb: "Read", target: "f"),
                                          date: date))
        }
        XCTAssertEqual(transcript.messages.count, 5, "a full row is followed by another")
    }

    func testTheRowSaysWhatItsCallsDid() {
        func step(_ verb: String, _ target: String = "x") -> AgentChatToolStep {
            AgentChatToolStep(id: UUID().uuidString, tool: verb, verb: verb, target: target)
        }
        XCTAssertEqual(AgentChatToolSummary.summary([step("Edited", "/repo/Sources/App.swift")], workingDirectory: "/repo"),
                       "Edited Sources/App.swift")
        XCTAssertEqual(AgentChatToolSummary.summary([step("Ran"), step("Edited"), step("Ran"), step("Read")]),
                       "Ran 2 commands, edited 1 file and read 1 file")
        XCTAssertEqual(AgentChatToolSummary.summary([step("Read"), step("Read")]), "Read 2 files")
    }

    func testTheToDoListFollowsTodoWriteAndTheTaskTools() {
        var log = AgentChatProviderLog()
        var list = AgentChatTodoList()
        for event in log.events(assistant([["type": "tool_use", "id": "w", "name": "TodoWrite", "input": ["todos": [
            ["content": "Write the parser", "activeForm": "Writing the parser", "status": "completed"],
            ["content": "Add the view", "activeForm": "Adding the view", "status": "in_progress"],
        ]]]])) { list.apply(event) }
        XCTAssertEqual(list.items.map(\.status), [.completed, .inProgress])
        XCTAssertEqual(list.items.last?.activeText, "Adding the view")
        XCTAssertTrue(list.isOpen)

        // The task tools: created ones take the id their result names.
        list = AgentChatTodoList()
        var events = log.events(assistant([["type": "tool_use", "id": "c1", "name": "TaskCreate",
                                            "input": ["subject": "Build", "description": "", "activeForm": "Building"]]]))
        events += log.events(result("c1", content: "Task #7 created successfully: Build"))
        events += log.events(assistant([["type": "tool_use", "id": "u1", "name": "TaskUpdate",
                                         "input": ["taskId": "7", "status": "completed"]]]))
        events.forEach { list.apply($0) }
        XCTAssertEqual(list.items, [AgentChatTodo(id: "7", text: "Build", activeText: "Building", status: .completed)])
        XCTAssertFalse(list.isOpen, "nothing left to do hides the list")
        XCTAssertFalse(events.contains { if case .toolStarted = $0 { return true } else { return false } },
                       "the list's own calls are not steps")
    }

    func testALongDiffIsCut() {
        let lines = AgentChatDiff.capped((0..<100).map { AgentChatDiffLine(kind: .added, text: "\($0)") })
        XCTAssertEqual(lines.count, AgentChatDiff.lineLimit + 1)
        XCTAssertEqual(lines.last, AgentChatDiffLine(kind: .more, text: "40 more lines"))
    }

    func testTheReaderFindsTheTranscriptThroughTheBindingAndReadsOnlyItsLastPart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transcript = folder.appendingPathComponent("session.jsonl")
        let binding = folder.appendingPathComponent("binding.json")
        try JSONSerialization.data(withJSONObject: ["transcript_path": transcript.path]).write(to: binding)
        let filler = String(repeating: "x", count: 1000)
        var text = ""
        while text.utf8.count < Int(AgentChatProviderLogReader.tailBytes) + 5000 { text += "{\"pad\":\"\(filler)\"}\n" }
        text += "{\"last\":true}\n{\"partial\":"
        try text.write(to: transcript, atomically: true, encoding: .utf8)

        var reader = AgentChatProviderLogReader()
        let lines = reader.read(bindingPath: binding.path)
        XCTAssertEqual(reader.path, transcript.path)
        XCTAssertTrue(reader.isNewFile)
        XCTAssertLessThan(lines.count, 2100, "only the last part of a long file")
        XCTAssertEqual(lines.last, Data("{\"last\":true}".utf8), "a line still being written waits")
        XCTAssertTrue(lines.allSatisfy { (try? JSONSerialization.jsonObject(with: $0)) != nil }, "no cut first line")

        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("true}\n".utf8))
        try handle.close()
        XCTAssertEqual(reader.read(bindingPath: binding.path), [Data("{\"partial\":true}".utf8)])
    }

    // MARK: Context window and 5-hour limit

    func testTokensShowAgainstTheWindow() {
        XCTAssertEqual(AgentChatContextUse(tokens: 337_400, window: 500_000).label, "337k / 500k context")
        XCTAssertEqual(AgentChatContextUse(tokens: 82_510, window: 1_000_000).label, "83k / 1M context")
        XCTAssertEqual(AgentChatContextUse.short(1_500_000), "1.5M")
        XCTAssertEqual(AgentChatContextUse(tokens: 82_510).label, "83k context")
    }

    /// The shape Claude Code 2.1.347 gives its status line, as the status
    /// line command saves it.
    func testStatusLineGivesTheWindowAndTheFiveHourLimit() throws {
        let saved = #"{"auto_compact_window":"500000","status":{"model":{"id":"claude-opus-5-5"},"context_window":{"total_input_tokens":0,"context_window_size":1000000,"used_percentage":null},"rate_limits":{"five_hour":{"used_percentage":26,"resets_at":1797342600},"seven_day":{"used_percentage":44,"resets_at":1797382800}}}}"#
        let status = try XCTUnwrap(AgentChatProviderStatus.parse(Data(saved.utf8)))
        XCTAssertEqual(status.contextWindow, 500_000, "the auto-compact window, the smaller")
        XCTAssertEqual(status.fiveHourUsed, 26)
        XCTAssertEqual(status.fiveHourResetsAt, Date(timeIntervalSince1970: 1_797_342_600))
        XCTAssertEqual(status.fiveHourUsed(at: Date(timeIntervalSince1970: 1_797_342_601)), 0, "reset since")

        let bare = #"{"auto_compact_window":"","status":{"context_window":{"context_window_size":200000}}}"#
        let noLimit = try XCTUnwrap(AgentChatProviderStatus.parse(Data(bare.utf8)))
        XCTAssertEqual(noLimit.contextWindow, 200_000)
        XCTAssertNil(noLimit.fiveHourUsed)
        XCTAssertNil(AgentChatProviderStatus.parse(Data("not json".utf8)))
    }

    func testStatusReaderFollowsTheFile() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("status-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: path) }
        var reader = AgentChatProviderStatusReader()
        XCTAssertNil(reader.read(path.path))
        try Data(#"{"status":{"rate_limits":{"five_hour":{"used_percentage":10}}}}"#.utf8).write(to: path)
        XCTAssertEqual(reader.read(path.path)?.fiveHourUsed, 10)
        try Data(#"{"status":{"rate_limits":{"five_hour":{"used_percentage":55.5}}}}"#.utf8).write(to: path)
        XCTAssertEqual(reader.read(path.path)?.fiveHourUsed, 55.5)
        XCTAssertNil(reader.read(nil))
    }

    func testLimitRingFillsClockwiseFromWhiteToDarkRed() {
        let warm = DotMatrixStyle.Palette.warm.steps
        XCTAssertEqual(AgentChatLimitRing.stops.first, warm[7], "white first")
        XCTAssertEqual(AgentChatLimitRing.stops.last, warm[2], "dark red last")
        XCTAssertFalse(AgentChatLimitRing.stops.contains(warm[5]), "no peach")
        XCTAssertFalse(AgentChatLimitRing.stops.contains(warm[6]), "no pale peach")
        let steps = (0..<AgentChatLimitRing.dots).map(AgentChatLimitRing.step)
        XCTAssertEqual(steps, steps.sorted(), "it only moves on")
        XCTAssertEqual(Set(steps).count, AgentChatLimitRing.stops.count, "every colour shows")
        XCTAssertEqual(AgentChatLimitRing.lit(0), 0)
        XCTAssertEqual(AgentChatLimitRing.lit(1), 1, "any use shows")
        XCTAssertEqual(AgentChatLimitRing.lit(50), 6)
        XCTAssertEqual(AgentChatLimitRing.lit(100), AgentChatLimitRing.dots)
        XCTAssertLessThanOrEqual(AgentChatLimitRing.size, 24, "fits the footer row")
        let gap = 2 * AgentChatLimitRing.radius * sin(CGFloat.pi / CGFloat(AgentChatLimitRing.dots))
        XCTAssertEqual(gap, DotMatrixStyle.pitch, accuracy: 0.001, "neighbours one glyph pitch apart")
        // The user: the same dots as the notch glyph and the working orb.
        XCTAssertEqual(AgentChatLimitRing.dotRadius * 2, SkeletonLoaderView.dotDiameter)
        XCTAssertEqual(AgentChatLimitRing.dotRadius, ParticleFieldRenderer.OrbFit.preview.dotRadius)
    }
}
