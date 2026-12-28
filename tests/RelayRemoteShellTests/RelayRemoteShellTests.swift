import Foundation
import XCTest

/// Runs the built `relay-remote-shell` binary against a fake Unix socket server.
final class RelayRemoteShellTests: XCTestCase {
    private var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "rrs\(getpid())\(UInt32.random(in: 0...9999))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private var binary: URL {
        Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("relay-remote-shell")
    }

    final class FakeServer {
        let path: String
        let listenFD: Int32
        var clientFD: Int32 = -1

        init(path: String) throws {
            self.path = path
            listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                for (i, b) in path.utf8.enumerated() { raw[i] = b }
            }
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard rc == 0, Darwin.listen(listenFD, 1) == 0 else { throw NSError(domain: "bind", code: Int(errno)) }
        }

        func accept() { clientFD = Darwin.accept(listenFD, nil, nil) }

        func readLine() -> String? {
            var bytes: [UInt8] = []
            var b: UInt8 = 0
            while Darwin.read(clientFD, &b, 1) == 1 {
                if b == 0x0A { return String(decoding: bytes, as: UTF8.self) }
                bytes.append(b)
            }
            return nil
        }

        func send(_ data: Data) { _ = data.withUnsafeBytes { Darwin.write(clientFD, $0.baseAddress, data.count) } }
        func send(_ s: String) { send(Data(s.utf8)) }
        func closeClient() { close(clientFD) }
        func shutdown() { close(listenFD); unlink(path) }
    }

    private func spawn(_ args: [String], env: [String: String] = [:]) throws -> (Process, FileHandle, FileHandle) {
        let p = Process()
        p.executableURL = binary
        p.arguments = args
        var environment = [
            "RELAY_REMOTE_SOCKET_PATH": dir + "/d.sock",
            "RELAY_REMOTE_PAIR_SOCKET_PATH": dir + "/p.sock",
            "RELAY_SESSION_CONTROL_SOCKET_PATH": dir + "/c.sock",
            "RELAY_REMOTE_UPLOADS_DIR": dir + "/uploads",
        ]
        environment.merge(env) { $1 }
        p.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin
        p.standardOutput = stdout
        try p.run()
        return (p, stdin.fileHandleForWriting, stdout.fileHandleForReading)
    }

    private func waitExit(_ p: Process, timeout: TimeInterval = 5) -> Int32? {
        let end = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < end { usleep(10_000) }
        return p.isRunning ? nil : p.terminationStatus
    }

    private func readLine(_ h: FileHandle) -> String? {
        var bytes: [UInt8] = []
        while let b = try? h.read(upToCount: 1), b.count == 1 {
            if b[0] == 0x0A { return String(decoding: bytes, as: UTF8.self) }
            bytes.append(b[0])
        }
        return nil
    }

    func testDeviceModePassesLinesBothWays() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        XCTAssertEqual(server.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        try stdin.write(contentsOf: Data(#"{"type":"ping","t":1}"#.utf8 + [0x0A]))
        XCTAssertEqual(server.readLine(), #"{"type":"ping","t":1}"#)
        server.send(#"{"type":"pong","t":1}"# + "\n")
        XCTAssertEqual(readLine(stdout), #"{"type":"pong","t":1}"#)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    /// A file from the phone is saved by the helper, never reaches the
    /// bridge, reports progress every 16 pieces and answers with its path
    /// (user, 2026-11-28).
    func testFileUploadIsSavedAndNeverForwarded() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        let id = UUID().uuidString.lowercased()
        let chunk = 24 * 1024
        let payload = Data((0..<(chunk * 17 + 5)).map { UInt8($0 % 251) })
        let total = (payload.count + chunk - 1) / chunk
        for index in 0..<total {
            let piece = payload.subdata(in: index * chunk..<min((index + 1) * chunk, payload.count))
            let line = try JSONSerialization.data(withJSONObject: [
                "type": "file_upload", "upload_id": id, "name": "../notes/plan.pdf",
                "index": index, "total": total, "data": piece.base64EncodedString(),
            ])
            try stdin.write(contentsOf: line + [0x0A])
        }
        try stdin.write(contentsOf: Data(#"{"type":"ping","t":1}"#.utf8 + [0x0A]))
        let progress = try XCTUnwrap(readLine(stdout))
        XCTAssertEqual(progress, #"{"received":16,"type":"upload_result","upload_id":"\#(id)"}"#)
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(readLine(stdout)).utf8))
            as? [String: Any])
        let path = try XCTUnwrap(result["path"] as? String)
        XCTAssertEqual(path, dir + "/uploads/\(id)/plan.pdf")
        XCTAssertEqual(FileManager.default.contents(atPath: path), payload)
        // The bridge sees only the ping after the identify line.
        XCTAssertEqual(server.readLine(), #"{"type":"ping","t":1}"#)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testFileUploadOutOfOrderIsRefusedAndRemoved() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        let id = UUID().uuidString.lowercased()
        for index in [0, 2] {
            let line = try JSONSerialization.data(withJSONObject: [
                "type": "file_upload", "upload_id": id, "name": "a.txt", "index": index, "total": 3,
                "data": Data("x".utf8).base64EncodedString(),
            ])
            try stdin.write(contentsOf: line + [0x0A])
        }
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(readLine(stdout)).utf8))
            as? [String: Any])
        XCTAssertEqual(result["error"] as? String, "The file arrived out of order")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/uploads/\(id)"))
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testPairModeUsesPairSocket() throws {
        let server = try FakeServer(path: dir + "/p.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--pair", "pair-9"])
        server.accept()
        XCTAssertEqual(server.readLine(), #"{"pairing_id":"pair-9","type":"identify"}"#)
        server.send(#"{"type":"status","seq":1,"text":"ok"}"# + "\n")
        XCTAssertEqual(readLine(stdout), #"{"type":"status","seq":1,"text":"ok"}"#)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testOversizeClientLineIsRejected() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        let big = #"{"type":"utterance","text":""# + String(repeating: "a", count: 70_000) + #""}"#
        try? stdin.write(contentsOf: Data((big + "\n").utf8))
        let reply = readLine(stdout) ?? ""
        XCTAssertTrue(reply.contains(#""code":"line_too_long""#), reply)
        XCTAssertEqual(waitExit(p), 1)
        XCTAssertNil(server.readLine(), "oversize line must not reach the socket")
    }

    func testOversizeBridgeLineIsRejected() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, _, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        server.send(Data(repeating: 0x61, count: 70_000))
        let reply = readLine(stdout) ?? ""
        XCTAssertTrue(reply.contains(#""code":"line_too_long""#), reply)
        XCTAssertEqual(waitExit(p), 1)
    }

    func testUnparsableLineIsRejected() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        try stdin.write(contentsOf: Data("not json\n".utf8))
        XCTAssertTrue((readLine(stdout) ?? "").contains(#""code":"invalid_json""#))
        XCTAssertEqual(waitExit(p), 1)
    }

    func testBridgeClosingEndsProcess() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, _, _) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        server.closeClient()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testClientClosingEndsProcessAndSocket() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, stdin, _) = try spawn(["--device", "dev-1"])
        server.accept()
        _ = server.readLine()
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
        XCTAssertNil(server.readLine())
    }

    func testStatusSubcommandReturnsOneFrame() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        let (p, _, stdout) = try spawn(["--device", "dev-1"], env: ["SSH_ORIGINAL_COMMAND": "status"])
        server.accept()
        XCTAssertEqual(server.readLine(), #"{"command":"status","device_id":"dev-1","type":"identify"}"#)
        server.send(#"{"type":"status","seq":0,"text":"running"}"# + "\n")
        XCTAssertEqual(readLine(stdout), #"{"type":"status","seq":0,"text":"running"}"#)
        XCTAssertEqual(waitExit(p), 0)
    }

    func testDisallowedCommandExitsTwoWithoutConnecting() throws {
        let server = try FakeServer(path: dir + "/d.sock")
        defer { server.shutdown() }
        var flags = fcntl(server.listenFD, F_GETFL)
        flags |= O_NONBLOCK
        _ = fcntl(server.listenFD, F_SETFL, flags)
        let (p, _, stdout) = try spawn(["--device", "dev-1"], env: ["SSH_ORIGINAL_COMMAND": "cat /etc/passwd"])
        XCTAssertEqual(waitExit(p), 2)
        XCTAssertTrue((readLine(stdout) ?? "").contains(#""type":"error""#))
        XCTAssertLessThan(Darwin.accept(server.listenFD, nil, nil), 0, "no connection must have been attempted")
    }

    // MARK: RR-456 session-control routing

    /// The golden `session_state` line both codecs agree on.
    private func vectorLine(_ name: String, file: String = "frames") throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RelayRemoteProtocolTests/Vectors/\(file).json")
        let entries = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        return try XCTUnwrap(entries.first { $0["name"] as? String == name }?["line"] as? String)
    }

    private func nonBlocking(_ server: FakeServer) {
        _ = fcntl(server.listenFD, F_SETFL, fcntl(server.listenFD, F_GETFL) | O_NONBLOCK)
    }

    func testNeitherSocketReportsAppNotRunning() throws {
        let (p, _, stdout) = try spawn(["--device", "dev-1"])
        XCTAssertEqual(readLine(stdout), try vectorLine("session_state_app_not_running"))
        XCTAssertEqual(waitExit(p), 1)
    }

    func testWithoutABridgeTheDeviceReachesTheSessionControlSocket() throws {
        let app = try FakeServer(path: dir + "/c.sock")
        defer { app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        app.accept()
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        let state = try vectorLine("session_state_no_session_with_projects")
        app.send(state + "\n")
        XCTAssertEqual(readLine(stdout), state)
        // Everything the phone sends goes to the app, hello and commands alike.
        let hello = #"{"app_version":"0.1","device_id":"dev-1","device_name":"iPhone","protocol":1,"type":"hello"}"#
        try stdin.write(contentsOf: Data((hello + "\n").utf8))
        XCTAssertEqual(app.readLine(), hello)
        let start = try vectorLine("session_command_start")
        try stdin.write(contentsOf: Data((start + "\n").utf8))
        XCTAssertEqual(app.readLine(), start)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testAppClosingTheControlLinkEndsTheProcess() throws {
        let app = try FakeServer(path: dir + "/c.sock")
        defer { app.shutdown() }
        let (p, _, _) = try spawn(["--device", "dev-1"])
        app.accept()
        _ = app.readLine()
        app.closeClient()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testABridgeIsPreferredOverTheSessionControlSocket() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        nonBlocking(app)
        let (p, stdin, _) = try spawn(["--device", "dev-1"])
        bridge.accept()
        XCTAssertEqual(bridge.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        try stdin.write(contentsOf: Data(#"{"type":"ping","t":1}"#.utf8 + [0x0A]))
        XCTAssertEqual(bridge.readLine(), #"{"type":"ping","t":1}"#)
        XCTAssertLessThan(Darwin.accept(app.listenFD, nil, nil), 0, "the app socket is not opened without a session_command")
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testSessionCommandsGoToTheAppWhileAttachedToTheBridge() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        let stop = try vectorLine("session_command_stop")
        try stdin.write(contentsOf: Data((stop + "\n").utf8))
        app.accept()
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        XCTAssertEqual(app.readLine(), stop)
        let state = try vectorLine("session_state_ready")
        app.send(state + "\n")
        XCTAssertEqual(readLine(stdout), state)
        // The bridge never saw the command; its next line is the ping.
        try stdin.write(contentsOf: Data(#"{"type":"ping","t":2}"#.utf8 + [0x0A]))
        XCTAssertEqual(bridge.readLine(), #"{"type":"ping","t":2}"#)
        // The app closing its link leaves the bridge session running.
        app.closeClient()
        bridge.send(#"{"type":"pong","t":2}"# + "\n")
        XCTAssertEqual(readLine(stdout), #"{"type":"pong","t":2}"#)
        XCTAssertTrue(p.isRunning)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    /// RR-644: beside a bridge, the phone's `prompt_answer` goes to the app,
    /// whose chat answers the card, and the app's cards reach the phone.
    func testPromptAnswersGoToTheAppAndItsCardsReachThePhone() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        let answer = #"{"action":"allow","agent":"sky","card_id":"c1","type":"prompt_answer"}"#
        try stdin.write(contentsOf: Data((answer + "\n").utf8))
        app.accept()
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        XCTAssertEqual(app.readLine(), answer, "the bridge never sees a prompt_answer")
        let clear = #"{"agent":"sky","card_id":"c1","type":"prompt_card_clear"}"#
        app.send(clear + "\n")
        XCTAssertEqual(readLine(stdout), clear)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    /// RR-588: the phone's `media_ack` goes to the app, which serves media,
    /// and a flood of `media_chunk` lines from the app never holds up the
    /// bridge's speech: the helper takes the bridge's lines first on every
    /// turn, so a `speech_audio` part overtakes the queued chunks.
    func testMediaAcksGoToTheAppAndSpeechOvertakesAMediaFlood() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        let id = "9b1c0e7a-4d2f-4a8b-b3c6-1f2e3d4c5b6a"
        let ack = #"{"media_id":"\#(id)","next_part":0,"received":false,"type":"media_ack"}"#
        try stdin.write(contentsOf: Data((ack + "\n").utf8))
        app.accept()
        var one: Int32 = 1
        setsockopt(app.clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        XCTAssertEqual(app.readLine(), ack, "the bridge never sees a media_ack")

        // The app writes 200 full chunks (6.4 MB) as fast as the helper takes them.
        let data = Data(repeating: 0x5A, count: 24 * 1024).base64EncodedString()
        let parts = 200
        let fd = app.clientFD
        let flood = Thread {
            for part in 0..<parts {
                let line = Data(#"{"data":"\#(data)","media_id":"\#(id)","part":\#(part),"parts":\#(parts),"type":"media_chunk"}"#.utf8 + [0x0A])
                let sent = line.withUnsafeBytes { raw -> Bool in
                    var offset = 0
                    while offset < raw.count {
                        let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                        if n <= 0 { return false }
                        offset += n
                    }
                    return true
                }
                if !sent { return }
            }
        }
        flood.start()
        var chunksRead = 0
        while chunksRead < 3, let line = readLine(stdout) {
            if line.contains(#""type":"media_chunk""#) { chunksRead += 1 }
        }
        let audio = try vectorLine("speech_audio_first_part")
        bridge.send(audio + "\n")
        var chunksBefore = 0
        while let line = readLine(stdout) {
            if line == audio { break }
            XCTAssertTrue(line.contains(#""type":"media_chunk""#))
            chunksBefore += 1
        }
        XCTAssertLessThan(chunksBefore, 8, "speech waited behind \(chunksBefore) chunks of a \(parts)-chunk flood")
        // The phone going away ends the helper mid-flood.
        try stdout.close()
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    /// RR-672: a recording from the phone goes to the app, never the bridge.
    /// While its parts pour in as fast as the helper takes them, the bridge's
    /// speech and the app's list still reach the phone, and an utterance sent
    /// after a window of parts still reaches the bridge.
    func testARecordingGoesToTheAppAndHoldsNothingUp() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        let offer = try vectorLine("recording_offer", file: "frames_recordings")
        try stdin.write(contentsOf: Data((offer + "\n").utf8))
        app.accept()
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        XCTAssertEqual(app.readLine(), offer)

        let data = Data(repeating: 0x5A, count: 24 * 1024).base64EncodedString()
        func chunk(_ part: Int) -> Data {
            Data(#"{"data":"\#(data)","part":\#(part),"parts":400,"recording_id":"5d0c7a1e-93b4-4c2f-8e61-7a2b9c0d1e3f","type":"recording_chunk"}"#.utf8 + [0x0A])
        }
        let sent = expectation(description: "the phone sent everything")
        let utterance = try vectorLine("utterance_agent", file: "frames_extended")
        let parts = 200
        Thread {
            for part in 0..<parts { try? stdin.write(contentsOf: chunk(part)) }
            try? stdin.write(contentsOf: Data((utterance + "\n").utf8))
            sent.fulfill()
        }.start()

        // The app takes a few parts, then stops reading: the rest wait.
        for _ in 0..<5 { XCTAssertTrue((app.readLine() ?? "").contains(#""type":"recording_chunk""#)) }
        let audio = try vectorLine("speech_audio_first_part")
        bridge.send(audio + "\n")
        let list = try vectorLine("notes_state", file: "frames_notes")
        app.send(list + "\n")
        let drained = expectation(description: "the app read every part")
        Thread {
            for _ in 5..<parts { _ = app.readLine() }
            drained.fulfill()
        }.start()
        XCTAssertEqual(Set([readLine(stdout), readLine(stdout)]), [audio, list])
        XCTAssertEqual(bridge.readLine(), utterance, "and no part of the recording")
        wait(for: [sent, drained], timeout: 20)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    /// RR-532: Workspace and settings commands go to the app like session
    /// commands; an agent-tagged utterance still goes to the bridge.
    func testWorkspaceAndSettingsCommandsGoToTheAppWhileAttachedToTheBridge() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        let app = try FakeServer(path: dir + "/c.sock")
        defer { bridge.shutdown(); app.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        let workspace = try vectorLine("workspace_command_list", file: "frames_extended")
        let settings = try vectorLine("settings_command_set", file: "frames_extended")
        try stdin.write(contentsOf: Data((workspace + "\n" + settings + "\n").utf8))
        app.accept()
        XCTAssertEqual(app.readLine(), #"{"device_id":"dev-1","type":"identify"}"#)
        XCTAssertEqual(app.readLine(), workspace)
        XCTAssertEqual(app.readLine(), settings)
        let state = try vectorLine("settings_state_unsupported", file: "frames_extended")
        app.send(state + "\n")
        XCTAssertEqual(readLine(stdout), state)
        // RR-551: `get` takes the same route as `list`, and its reply comes back the same way.
        let get = try vectorLine("workspace_command_get", file: "frames_extended")
        try stdin.write(contentsOf: Data((get + "\n").utf8))
        XCTAssertEqual(app.readLine(), get)
        let ticket = try vectorLine("workspace_ticket", file: "frames_extended")
        app.send(ticket + "\n")
        XCTAssertEqual(readLine(stdout), ticket)
        // RR-669: so does the notes library.
        let ask = try vectorLine("notes_command_ask", file: "frames_notes")
        try stdin.write(contentsOf: Data((ask + "\n").utf8))
        XCTAssertEqual(app.readLine(), ask)
        let answer = try vectorLine("note_answer", file: "frames_notes")
        app.send(answer + "\n")
        XCTAssertEqual(readLine(stdout), answer)
        let utterance = try vectorLine("utterance_agent", file: "frames_extended")
        try stdin.write(contentsOf: Data((utterance + "\n").utf8))
        XCTAssertEqual(bridge.readLine(), utterance)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testSessionCommandWithoutTheAppReportsAppUnavailable() throws {
        let bridge = try FakeServer(path: dir + "/d.sock")
        defer { bridge.shutdown() }
        let (p, stdin, stdout) = try spawn(["--device", "dev-1"])
        bridge.accept()
        _ = bridge.readLine()
        try stdin.write(contentsOf: Data((try vectorLine("session_command_state") + "\n").utf8))
        XCTAssertTrue((readLine(stdout) ?? "").contains(#""code":"app_unavailable""#))
        try stdin.write(contentsOf: Data(#"{"type":"ping","t":3}"#.utf8 + [0x0A]))
        XCTAssertEqual(bridge.readLine(), #"{"type":"ping","t":3}"#)
        try stdin.close()
        XCTAssertEqual(waitExit(p), 0)
    }

    func testStatusAndPairingNeverFallBackToTheSessionControlSocket() throws {
        let app = try FakeServer(path: dir + "/c.sock")
        defer { app.shutdown() }
        nonBlocking(app)
        let (status, _, statusOut) = try spawn(["--device", "dev-1"], env: ["SSH_ORIGINAL_COMMAND": "status"])
        XCTAssertTrue((readLine(statusOut) ?? "").contains(#""code":"bridge_unavailable""#))
        XCTAssertEqual(waitExit(status), 1)
        let (pair, _, pairOut) = try spawn(["--pair", "pair-9"])
        XCTAssertTrue((readLine(pairOut) ?? "").contains(#""code":"bridge_unavailable""#))
        XCTAssertEqual(waitExit(pair), 1)
        XCTAssertLessThan(Darwin.accept(app.listenFD, nil, nil), 0)
    }
}
