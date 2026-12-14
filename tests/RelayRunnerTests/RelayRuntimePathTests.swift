import XCTest
@testable import relay_runner

/// RR-574: two accounts on one Mac never share a Relay socket or port file.
final class RelayRuntimePathTests: XCTestCase {
    func testFixedSocketsAndThePortFileCarryTheAccountsUID() {
        XCTAssertEqual(RelayRuntimePath.perUser("relay_actions.sock", uid: 501), "/tmp/relay_actions-501.sock")
        XCTAssertEqual(RelayRuntimePath.perUser("relay_orchestrator.port", uid: 502), "/tmp/relay_orchestrator-502.port")
        XCTAssertNotEqual(
            RelayRuntimePath.perUser("voice_bridge.sock", uid: 501),
            RelayRuntimePath.perUser("voice_bridge.sock", uid: 502)
        )

        let uid = getuid()
        let paths = [
            RelayRuntimePath.actionsSocket, RelayRuntimePath.sessionControlSocket,
            RelayRuntimePath.remoteSocket, RelayRuntimePath.remotePairSocket,
            RelayRuntimePath.bridgeSocket, RelayRuntimePath.voiceStateSocket,
            RelayRuntimePath.ttsControlSocket, RelayRuntimePath.tutorialTTSControlSocket,
            RelayRuntimePath.orchestratorPortFile,
        ]
        for path in paths {
            XCTAssertTrue(path.hasPrefix("/tmp/"), path)
            XCTAssertTrue(path.contains("-\(uid)."), path)
        }
        XCTAssertEqual(Set(paths).count, paths.count)
    }

    func testEveryComponentDerivesTheSameNames() {
        XCTAssertEqual(ActionsConfirmBus.socketPath, RelayRuntimePath.actionsSocket)
        XCTAssertEqual(StateEventBus.socketPath, RelayRuntimePath.voiceStateSocket)
        XCTAssertEqual(RelaySessionControlServer.defaultSocketPath, RelayRuntimePath.sessionControlSocket)
        XCTAssertEqual(RelaySessionControlServer.defaultBridgeSocketPath, RelayRuntimePath.remoteSocket)
        XCTAssertEqual(RelayRemoteEnvironment.defaultPairSocketPath, RelayRuntimePath.remotePairSocket)
        // The Agents chat reaches the bridge over the same Relay Remote socket.
        XCTAssertEqual(AgentChatLink.socketPath, RelayRuntimePath.remoteSocket)
    }
}
