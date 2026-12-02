import Darwin
import Metal
import XCTest
@testable import relay_runner

/// RR-610: ActionGlow shows only for tools that read or act on the screen,
/// never replaces listening or speaking, and renders on the GPU.
final class ActionGlowScopeTests: XCTestCase {
    func testOnlyScreenToolsGlow() {
        for tool in ["screenshot", "record", "snapshot", "find", "get", "act", "press",
                     "click", "type", "key", "scroll"] {
            XCTAssertTrue(ActionsConfirmBus.usesScreen(tool: tool), tool)
        }
        for tool in ["set_working_on", "app_status", "get_settings", "set_settings", "list_projects",
                     "select_project", "navigate", "relay_remote_devices", "relay_remote_send_media",
                     "toggle_board", "find_project", "project_scope_token", "activate_project",
                     "activate_general", "register_project", "frontmost_app", "list_windows",
                     "list_apps", "get_relay_instructions", "propose_action"] {
            XCTAssertFalse(ActionsConfirmBus.usesScreen(tool: tool), tool)
        }
        XCTAssertFalse(ActionsConfirmBus.usesScreen(tool: nil))
    }

    func testToolFiredGlowsForScreenToolsAndStillRepliesToOthers() async throws {
        let machine = StateMachine()
        let bus = ActionsConfirmBus(stateMachine: machine)

        for tool in ["set_working_on", "app_status", "toggle_board"] {
            let reply = try await request(["type": "tool_fired", "tool": tool, "reply": true], from: bus)
            XCTAssertEqual(reply["result"] as? String, "ok", tool)
            let state = await MainActor.run { machine.state }
            XCTAssertEqual(state, .idle, tool)
        }

        let reply = try await request(["type": "tool_fired", "tool": "screenshot", "reply": true], from: bus)
        XCTAssertEqual(reply["result"] as? String, "ok")
        let state = await MainActor.run { machine.state }
        XCTAssertEqual(state, .actionGlow(awaitingConfirmation: nil))
    }

    func testScreenToolDuringRecordingLeavesListeningVisual() {
        let machine = StateMachine()
        machine.updateSTT(isRecording: true, partial: "")
        XCTAssertEqual(machine.state, .recording)

        machine.setActionGlow(awaitingConfirmation: nil)

        XCTAssertEqual(machine.state, .recording)
        XCTAssertEqual(machine.state.particleTheme, .stt)
    }

    func testScreenToolDuringSpeakingLeavesSpeakingVisual() {
        let machine = StateMachine()
        machine.handleServiceEvent(source: "tts", newState: "speaking", text: "Here's the answer.")
        XCTAssertEqual(machine.state, .speaking)

        machine.setActionGlow(awaitingConfirmation: nil)

        XCTAssertEqual(machine.state, .speaking)
        XCTAssertEqual(machine.state.particleTheme, .tts)
    }

    func testScreenToolWhileIdleStillGlows() {
        let machine = StateMachine()
        machine.setActionGlow(awaitingConfirmation: nil)
        XCTAssertEqual(machine.state, .actionGlow(awaitingConfirmation: nil))
    }

    func testGPUDotLayoutMatchesShaderAndPipelineCompiles() throws {
        XCTAssertEqual(MemoryLayout<PerimeterGPUDot>.stride, 9 * MemoryLayout<Float>.size)
        XCTAssertEqual(MemoryLayout<PerimeterDotUniforms>.stride, 4 * MemoryLayout<Float>.size)
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw XCTSkip("No Metal device on this machine")
        }
        XCTAssertNotNil(PerimeterDotRenderer(), "perimeter dot shader failed to compile")
    }

    private func request(_ payload: [String: Any], from bus: ActionsConfirmBus) async throws -> [String: Any] {
        var descriptors = [Int32](repeating: -1, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors), 0)
        let client = descriptors[0]
        let server = descriptors[1]
        guard client >= 0, server >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(client) }
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        let sent = data.withUnsafeBytes { send(client, $0.baseAddress!, $0.count, 0) }
        XCTAssertEqual(sent, data.count)

        await Task.detached { await bus.handleConnection(fd: server) }.value

        var buffer = [UInt8](repeating: 0, count: 8192)
        let received = recv(client, &buffer, buffer.count, 0)
        XCTAssertGreaterThan(received, 0)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(buffer.prefix(max(received, 0)))) as? [String: Any])
    }
}
