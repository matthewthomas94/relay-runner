import Foundation
import XCTest
@testable import relay_app_mcp

/// RR-459: the relay-app-mcp server against a fake app command socket.
final class AppMCPTests: XCTestCase {
    private var directory: String!

    override func setUpWithError() throws {
        directory = "/tmp/ram-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (text: String, isError: Bool) {
        let reply = try await server.dispatch(method: "tools/call", params: ["name": name, "arguments": arguments]) as? [String: Any]
        let text = ((reply?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (text, try XCTUnwrap(reply?["isError"] as? Bool))
    }

    /// RR-609: the rule every Relay screen-control server carries.
    static let neverDriveRelayRunner = "Relay Runner itself is operated only through `mcp__relay-app__*` and the orchestrator tools, never by screenshots, accessibility actions or clicks"

    // MARK: - Protocol surface

    func testClaudeCodeGetsCompactInstructionsAndOthersGetFullRules() async throws {
        let claude = MCPServer()
        let claudeResult = try await claude.dispatch(method: "initialize", params: ["clientInfo": ["name": "claude-code"]]) as? [String: Any]
        let compact = try XCTUnwrap(claudeResult?["instructions"] as? String)
        XCTAssertEqual(compact, Instructions.claudeCompact)
        XCTAssertLessThanOrEqual(compact.utf16.count, 2048)
        XCTAssertTrue(compact.contains("mcp__relay-app__get_relay_instructions"))
        XCTAssertTrue(compact.contains(Self.neverDriveRelayRunner))

        let codex = MCPServer()
        let codexResult = try await codex.dispatch(method: "initialize", params: ["clientInfo": ["name": "codex-mcp-client"]]) as? [String: Any]
        let full = try XCTUnwrap(codexResult?["instructions"] as? String)
        XCTAssertEqual(full, Instructions.payload)
        XCTAssertTrue(full.contains("## Relay App"))
        XCTAssertTrue(full.contains("**Never drive Relay Runner's UI.**"))
        XCTAssertTrue(full.contains(Self.neverDriveRelayRunner))
        XCTAssertTrue(full.contains("mcp__computer-use__*"))
        // RR-629: the generated rules name the Digests tab among navigate's surfaces.
        XCTAssertTrue(full.contains("`navigate` opens the Workspace, Notetaker, Digests, Terminal or Settings tab"))
        XCTAssertEqual((codexResult?["serverInfo"] as? [String: Any])?["name"] as? String, "relay-app")
    }

    func testToolsListAdvertisesEveryRelayAppTool() async throws {
        let list = try await MCPServer().dispatch(method: "tools/list", params: [:]) as? [String: Any]
        let tools = try XCTUnwrap(list?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, [
            "app_status", "check_for_update", "close_workspace", "end_session", "export_diagnostics",
            "get_relay_instructions", "get_settings", "install_update", "keep_awake", "list_projects",
            "navigate", "notetaker", "relay_remote_approve", "relay_remote_begin_pairing", "relay_remote_deny",
            "relay_remote_devices", "relay_remote_pending_approval", "relay_remote_send_media", "relay_remote_unpair",
            "select_project", "send_snippet",
            "set_settings", "set_working_on", "start_session", "stop_agent", "switch_agent",
        ])
        for tool in tools {
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            XCTAssertEqual((tool["inputSchema"] as? [String: Any])?["type"] as? String, "object")
        }
        let schemas = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"] as! String, $0["inputSchema"] as! [String: Any]) })
        XCTAssertEqual(schemas["end_session"]?["required"] as? [String], ["confirm"])
        // RR-523: a session never starts without its agent.
        XCTAssertEqual(schemas["start_session"]?["required"] as? [String], ["project_id", "agent"])
        let startProperties = schemas["start_session"]?["properties"] as? [String: Any]
        XCTAssertNotNil(startProperties?["agent"])
        let startDescription = tools.first { $0["name"] as? String == "start_session" }?["description"] as? String ?? ""
        for name in ["Puck", "Isabella", "George", "Sky", "ask them"] {
            XCTAssertTrue(startDescription.contains(name), name)
        }
        XCTAssertEqual(schemas["relay_remote_unpair"]?["required"] as? [String], ["device_id", "confirm"])
        XCTAssertEqual(schemas["relay_remote_approve"]?["required"] as? [String], ["restrict_to_network"])
        // RR-609: stopping an agent and installing an update are confirm-gated; a note's confirm depends on its action.
        XCTAssertEqual(schemas["stop_agent"]?["required"] as? [String], ["agent", "confirm"])
        XCTAssertEqual(schemas["install_update"]?["required"] as? [String], ["confirm"])
        XCTAssertEqual(schemas["switch_agent"]?["required"] as? [String], ["agent"])
        XCTAssertEqual(schemas["notetaker"]?["required"] as? [String], ["action"])
        let noteActions = ((schemas["notetaker"]?["properties"] as? [String: Any])?["action"] as? [String: Any])?["enum"] as? [String]
        XCTAssertEqual(noteActions, ["start", "pause", "resume", "save", "cancel"])
        let destinations = ((schemas["navigate"]?["properties"] as? [String: Any])?["destination"] as? [String: Any])?["enum"] as? [String]
        XCTAssertEqual(destinations, ["workspace", "notetaker", "digests", "terminal", "settings"])
        let navigateDescription = tools.first { $0["name"] as? String == "navigate" }?["description"] as? String ?? ""
        XCTAssertTrue(navigateDescription.contains("the Digests tab"), "RR-629")
        // RR-588: only the path is required; the agent defaults to the session's.
        XCTAssertEqual(schemas["relay_remote_send_media"]?["required"] as? [String], ["path"])
        // RR-617: only the text is required; it is never spoken.
        XCTAssertEqual(schemas["send_snippet"]?["required"] as? [String], ["text"])
        let snippetProperties = try XCTUnwrap(schemas["send_snippet"]?["properties"] as? [String: Any])
        XCTAssertEqual(Set(snippetProperties.keys), ["text", "title", "language", "agent"])
        XCTAssertEqual((snippetProperties["text"] as? [String: Any])?["minLength"] as? Int, 1)
        XCTAssertEqual((snippetProperties["title"] as? [String: Any])?["maxLength"] as? Int, 80)
        let snippetDescription = tools.first { $0["name"] as? String == "send_snippet" }?["description"] as? String ?? ""
        for phrase in ["never spoken", "notch", "Copy", "64 KB", "queued", "I've sent you the command to copy"] {
            XCTAssertTrue(snippetDescription.contains(phrase), phrase)
        }
        let pages = ((schemas["navigate"]?["properties"] as? [String: Any])?["settings_page"] as? [String: Any])?["enum"] as? [String]
        XCTAssertEqual(pages, ["permissions", "speech_to_text", "text_to_speech", "general", "awareness", "relay_remote"])
        // RR-528: three or four words under the card's own state line, resent at once when refused.
        let workingOn = tools.first { $0["name"] as? String == "set_working_on" }?["description"] as? String ?? ""
        for phrase in ["three or four words", "\"Settings dropdown dividers\"", "\"Currently working on\"",
                       "\"Working on\"", "call set_working_on again straight away"] {
            XCTAssertTrue(workingOn.contains(phrase), phrase)
        }
        let workingOnProperties = schemas["set_working_on"]?["properties"] as? [String: Any]
        XCTAssertEqual((workingOnProperties?["description"] as? [String: Any])?["maxLength"] as? Int,
                       40, "SessionAgent.workDescriptionLimit in the app")
    }

    func testGetRelayInstructionsReturnsFullRulesWithoutGlowing() async throws {
        var fired: [String] = []
        let server = MCPServer(notify: { fired.append($0) })
        let result = try await call(server, "get_relay_instructions")
        XCTAssertEqual(result.text, Instructions.payload)
        XCTAssertFalse(result.isError)
        XCTAssertEqual(fired, [])
    }

    // MARK: - Refusals

    func testWhenTheAppIsNotRunningTheErrorSaysSo() async throws {
        var fired: [String] = []
        let path = directory + "/none.sock"
        let server = MCPServer(client: AppControlClient(path: path), notify: { fired.append($0) })
        let result = try await call(server, "app_status")
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.text, "Relay Runner is not running: nothing is listening on \(path). Open Relay Runner, then retry.")
        XCTAssertEqual(fired, [], "a failed call does not pulse ActionGlow")
    }

    func testDestructiveToolsRefuseWithoutConfirmBeforeReachingTheApp() async throws {
        let app = try FakeAppSocket(path: directory + "/app.sock")
        defer { app.close() }
        let server = MCPServer(client: AppControlClient(path: app.path), notify: { _ in })
        for (name, arguments) in [("end_session", [String: Any]()), ("end_session", ["confirm": false]), ("end_session", ["confirm": "true"]),
                                  ("relay_remote_unpair", ["device_id": "phone-1"]), ("relay_remote_unpair", ["device_id": "phone-1", "confirm": 1]),
                                  ("stop_agent", ["agent": "sky"]), ("stop_agent", ["agent": "sky", "confirm": false]),
                                  ("install_update", [:]), ("install_update", ["confirm": "yes"])] {
            let result = try await call(server, name, arguments)
            XCTAssertTrue(result.isError, "\(name) \(arguments)")
            XCTAssertTrue(result.text.hasPrefix("Refused: \(name) is destructive"), result.text)
        }
        XCTAssertEqual(app.requests.count, 0)

        let confirmed = try await call(server, "relay_remote_unpair", ["device_id": "phone-1", "confirm": true])
        XCTAssertFalse(confirmed.isError, confirmed.text)
        XCTAssertEqual(app.requests.last?["arguments"] as? NSDictionary, ["device_id": "phone-1", "confirm": true])
    }

    /// RR-617: empty or oversized snippet text is refused before anything reaches the app.
    func testSendSnippetRefusesEmptyOrOversizedTextLocally() async throws {
        let app = try FakeAppSocket(path: directory + "/app.sock")
        defer { app.close() }
        let server = MCPServer(client: AppControlClient(path: app.path), sessionAgent: "george", notify: { _ in })
        for (arguments, phrase) in [([:], "needs text"), (["text": ""], "text is empty"), (["text": " \n\t"], "text is empty"),
                                    (["text": 42], "needs text"),
                                    (["text": String(repeating: "a", count: 64 * 1024 + 1)], "65537 bytes")] as [([String: Any], String)] {
            let result = try await call(server, "send_snippet", arguments)
            XCTAssertTrue(result.isError, phrase)
            XCTAssertTrue(result.text.contains(phrase), result.text)
        }
        XCTAssertEqual(app.requests.count, 0)
        let exact = "  echo \"done\"\r\n" + String(repeating: "a", count: 64 * 1024 - 15)
        XCTAssertEqual(exact.utf8.count, 64 * 1024)
        let accepted = try await call(server, "send_snippet", ["text": exact])
        XCTAssertFalse(accepted.isError, accepted.text)
        XCTAssertEqual(app.requests.last?["arguments"] as? NSDictionary, ["text": exact, "agent": "george"] as NSDictionary,
                       "the full 64 KB goes to the app unchanged, for this session's agent")
    }

    func testAnAppRefusalIsReturnedAsAToolError() async throws {
        let app = try FakeAppSocket(path: directory + "/app.sock", refuse: "Unknown setting 'tts.loudness'.")
        defer { app.close() }
        var fired: [String] = []
        let server = MCPServer(client: AppControlClient(path: app.path), notify: { fired.append($0) })
        let result = try await call(server, "set_settings", ["settings": ["tts": ["loudness": 11]]])
        XCTAssertTrue(result.isError)
        XCTAssertEqual(result.text, "Unknown setting 'tts.loudness'.")
        XCTAssertEqual(fired, [])
    }

    // MARK: - Loopback

    func testEveryToolForwardsItsCommandReturnsJSONAndEmitsToolFired() async throws {
        let app = try FakeAppSocket(path: directory + "/app.sock")
        defer { app.close() }
        var fired: [String] = []
        let server = MCPServer(
            client: AppControlClient(path: app.path), sessionAgent: "george", notify: { fired.append($0) }
        )
        let calls: [(String, [String: Any])] = [
            ("app_status", [:]),
            ("navigate", ["destination": "settings", "settings_page": "relay_remote"]),
            ("get_settings", [:]),
            ("set_settings", ["settings": ["tts": ["rate": 1.2]]]),
            ("list_projects", [:]),
            ("select_project", ["project_id": "p-relay"]),
            ("start_session", ["project_id": "p-relay", "agent": "george"]),
            ("end_session", ["confirm": true]),
            ("relay_remote_devices", [:]),
            ("relay_remote_unpair", ["device_id": "phone-1", "confirm": true]),
            ("relay_remote_begin_pairing", [:]),
            ("relay_remote_pending_approval", [:]),
            ("relay_remote_approve", ["restrict_to_network": true]),
            ("relay_remote_deny", [:]),
            ("keep_awake", ["on": true]),
            ("switch_agent", ["agent": "sky"]),
            ("stop_agent", ["agent": "sky", "confirm": true]),
            ("notetaker", ["action": "pause"]),
            ("close_workspace", [:]),
            ("check_for_update", [:]),
            ("install_update", ["confirm": true]),
            ("export_diagnostics", [:]),
            ("set_working_on", ["description": "Fixing the dividers"]),
            ("relay_remote_send_media", ["path": "/tmp/shot.png", "caption": "The dividers"]),
            ("send_snippet", ["text": "brew uninstall --cask example\n", "title": "Uninstall command", "language": "bash"]),
        ]
        for (name, arguments) in calls {
            let result = try await call(server, name, arguments)
            XCTAssertFalse(result.isError, "\(name): \(result.text)")
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any], name)
            XCTAssertEqual(json["echo"] as? String, name)
        }
        // set_working_on speaks for the session's own agent, and only in an agent session.
        XCTAssertEqual(
            app.requests.dropLast(2).last?["arguments"] as? NSDictionary, ["description": "Fixing the dividers", "agent": "george"]
        )
        let sent = app.requests.count
        let outside = MCPServer(client: AppControlClient(path: app.path), sessionAgent: nil, notify: { _ in })
        let refusal = try await call(outside, "set_working_on", ["description": "Fixing the dividers"])
        XCTAssertTrue(refusal.isError)
        XCTAssertEqual(app.requests.count, sent)
        XCTAssertEqual(app.requests.compactMap { $0["command"] as? String }, calls.map(\.0))
        XCTAssertEqual(fired, calls.map(\.0))
        for (request, (name, arguments)) in zip(app.requests, calls) {
            XCTAssertEqual(request["type"] as? String, "app_command")
            let forAgent = ["set_working_on", "relay_remote_send_media", "send_snippet"].contains(name)
            let sent = forAgent ? arguments.merging(["agent": "george"]) { $1 } : arguments
            XCTAssertEqual(request["arguments"] as? NSDictionary, sent as NSDictionary)
        }
        // Pushed session_state lines meant for the phone are skipped.
        XCTAssertGreaterThan(app.pushes, 0)
    }
}

/// Answers each `app_command` with `{"echo": <command>}` after first pushing a
/// `session_state` line, as the real socket may.
private final class FakeAppSocket: @unchecked Sendable {
    let path: String
    private let listenFD: Int32
    private let lock = NSLock()
    private var received: [[String: Any]] = []
    private var pushed = 0

    var requests: [[String: Any]] { lock.withLock { received } }
    var pushes: Int { lock.withLock { pushed } }

    init(path: String, refuse: String? = nil) throws {
        self.path = path
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in path.utf8.enumerated() { raw[i] = b }
        }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0, listen(listenFD, 8) == 0 else { throw POSIXError(.EADDRINUSE) }
        let fd = listenFD
        Thread.detachNewThread { [weak self] in
            while true {
                let conn = accept(fd, nil, nil)
                guard conn >= 0 else { return }
                var bytes: [UInt8] = []
                var b: UInt8 = 0
                while read(conn, &b, 1) == 1, b != 0x0A { bytes.append(b) }
                let request = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any] ?? [:]
                self?.lock.withLock {
                    self?.received.append(request)
                    self?.pushed += 1
                }
                var reply: [String: Any] = ["type": "app_result", "id": request["id"] ?? ""]
                if let refuse {
                    reply["ok"] = false
                    reply["error"] = refuse
                } else {
                    reply["ok"] = true
                    reply["result"] = ["echo": request["command"] ?? ""]
                }
                var out = Data(#"{"app_running":true,"session":"none","type":"session_state"}"#.utf8 + [0x0A])
                out.append(try! JSONSerialization.data(withJSONObject: reply))
                out.append(0x0A)
                _ = out.withUnsafeBytes { write(conn, $0.baseAddress, out.count) }
                Darwin.close(conn)
            }
        }
    }

    func close() {
        shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        unlink(path)
    }
}
