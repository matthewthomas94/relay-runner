import Foundation
import XCTest
@testable import RelayRemoteProtocol

final class RelayRemoteProtocolTests: XCTestCase {
    private func vector(_ name: String) throws -> Any {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Vectors"))
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    private func objects(_ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(vector(name) as? [[String: Any]])
    }

    func testFrameVectorsRoundTripByteForByte() throws {
        let frames = try objects("frames")
        XCTAssertGreaterThanOrEqual(frames.count, 12)
        var types = Set<String>()
        for entry in frames {
            let name = entry["name"] as! String
            let line = Data((entry["line"] as! String).utf8)
            let frame = try FrameCodec.decode(line)
            types.insert(frame.typeName)
            XCTAssertEqual(frame.direction == .phoneToMac, entry["direction"] as? String == "phone_to_mac", name)
            XCTAssertEqual(try FrameCodec.encode(frame), line + Data([0x0A]), name)
            XCTAssertEqual(try FrameCodec.decode(line + Data([0x0A])), frame, name)
        }
        XCTAssertEqual(types, ["hello", "utterance", "control", "remote_mode", "session_command", "ack", "ping",
                               "welcome", "accepted", "speech", "speech_audio", "speech_control", "status",
                               "error", "pong", "session_state"])
    }

    func testInvalidVectorsReportSharedErrorCodes() throws {
        for entry in try objects("invalid") {
            let name = entry["name"] as! String
            XCTAssertThrowsError(try FrameCodec.decode(Data((entry["line"] as! String).utf8)), name) { error in
                XCTAssertEqual((error as? FrameError)?.code, entry["error"] as? String, name)
            }
        }
    }

    func testLineLimitOnEncodeAndDecode() throws {
        let limits = try XCTUnwrap(vector("limits") as? [String: Any])
        let max = limits["max_line_bytes"] as! Int
        XCTAssertEqual(max, RelayRemoteProtocol.maxLineBytes)
        func utterance(textBytes: Int) -> Frame {
            .utterance(Utterance(clientId: limits["pad_client_id"] as! String,
                                 text: String(repeating: "a", count: textBytes),
                                 capturedAt: limits["captured_at"] as! String))
        }
        let overhead = try FrameCodec.encode(utterance(textBytes: 0)).count - 1
        let exact = try FrameCodec.encode(utterance(textBytes: max - overhead))
        XCTAssertEqual(exact.count - 1, max)
        XCTAssertNoThrow(try FrameCodec.decode(exact))
        XCTAssertThrowsError(try FrameCodec.encode(utterance(textBytes: max - overhead + 1))) {
            XCTAssertEqual(($0 as? FrameError)?.code, "line_too_long")
        }
        var over = exact
        over.insert(contentsOf: Data("a".utf8), at: over.index(over.endIndex, offsetBy: -2))
        XCTAssertThrowsError(try FrameCodec.decode(over)) {
            XCTAssertEqual(($0 as? FrameError)?.code, "line_too_long")
        }
    }

    func testSessionFramesCarryNoSeqAndDecodeTheirProjects() throws {
        let frames = try objects("frames")
        let line = try XCTUnwrap(frames.first { $0["name"] as? String == "session_state_no_session_with_projects" }?["line"] as? String)
        guard case .sessionState(let state) = try FrameCodec.decode(Data(line.utf8)) else {
            return XCTFail("expected session_state")
        }
        XCTAssertNil(Frame.sessionState(state).seq, "session_state is not replayed")
        XCTAssertTrue(state.appRunning)
        XCTAssertEqual(state.session, .noSession)
        XCTAssertEqual(state.projects?.map(\.displayName), ["relay-runner", "café notes"])
        XCTAssertEqual(state.projects?.map(\.isAvailable), [true, false])
        let command = Frame.sessionCommand(SessionCommand(clientId: UUID().uuidString, action: .start, projectId: "p"))
        XCTAssertNil(command.seq)
        XCTAssertEqual(command.direction, .phoneToMac)
    }

    /// RR-523: a start names its agent; one without it, from an older phone
    /// build, still decodes, and the state reports the active and running agents.
    func testSessionCommandAgentRoundTripsAndStateCarriesAgents() throws {
        let id = "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10"
        for agent in ["george", nil] {
            let frame = Frame.sessionCommand(SessionCommand(clientId: id, action: .start, projectId: "p", agent: agent))
            let line = try FrameCodec.encode(frame)
            XCTAssertEqual(String(decoding: line, as: UTF8.self).contains("\"agent\""), agent != nil)
            XCTAssertEqual(try FrameCodec.decode(line), frame)
        }
        let frames = try objects("frames")
        func line(_ name: String) throws -> Data {
            Data(try XCTUnwrap(frames.first { $0["name"] as? String == name }?["line"] as? String).utf8)
        }
        guard case .sessionCommand(let older) = try FrameCodec.decode(line("session_command_start")) else {
            return XCTFail("expected session_command")
        }
        XCTAssertNil(older.agent)
        XCTAssertEqual(older.projectId, "6d23b5b1-6da7-4056-b328-7ea8167388c0")
        guard case .sessionCommand(let named) = try FrameCodec.decode(line("session_command_start_agent")) else {
            return XCTFail("expected session_command")
        }
        XCTAssertEqual(named.agent, "george")
        guard case .sessionState(let state) = try FrameCodec.decode(line("session_state_ready_agents")) else {
            return XCTFail("expected session_state")
        }
        XCTAssertEqual(state.activeAgent, "george")
        XCTAssertEqual(state.runningAgents, ["puck", "george"])
        guard case .sessionState(let plain) = try FrameCodec.decode(line("session_state_ready")) else {
            return XCTFail("expected session_state")
        }
        XCTAssertNil(plain.activeAgent)
        XCTAssertNil(plain.runningAgents)
    }

    /// RR-649: an agent's orb cue rides in its `agents` entry, and an entry
    /// without one, from an older Mac, still decodes.
    func testAgentOrbCueRoundTrips() throws {
        let orb = AgentOrbStatus(state: "working", hold: "command", moment: "done", pulse: 12)
        let frame = Frame.sessionState(SessionState(appRunning: true, session: .ready, agents: [
            AgentStatus(agent: "puck", running: true, state: .working, orb: orb),
            AgentStatus(agent: "sky", running: false, state: .off),
        ]))
        let line = try FrameCodec.encode(frame)
        let text = String(decoding: line, as: UTF8.self)
        XCTAssertTrue(text.contains(#"{"agent":"puck","orb":{"hold":"command","moment":"done","pulse":12,"state":"working"},"running":true,"state":"working"}"#), text)
        XCTAssertTrue(text.contains(#"{"agent":"sky","running":false,"state":"off"}"#), text)
        XCTAssertEqual(try FrameCodec.decode(line), frame)
        let older = #"{"type":"session_state","app_running":true,"session":"ready","agents":[{"agent":"puck","running":true,"state":"ready","orb":{"state":"idle"}}]}"#
        guard case .sessionState(let state) = try FrameCodec.decode(Data(older.utf8)) else {
            return XCTFail("expected session_state")
        }
        XCTAssertEqual(state.agents?.first?.orb, AgentOrbStatus(state: "idle"))
    }

    /// RR-532: agent addressing, per-agent state, the Workspace feed and
    /// settings round-trip byte for byte, as the Rust twin reads them.
    func testExtendedFrameVectorsRoundTripByteForByte() throws {
        var types = Set<String>()
        for entry in try objects("frames_extended") {
            let name = entry["name"] as! String
            let line = Data((entry["line"] as! String).utf8)
            let frame = try FrameCodec.decode(line)
            types.insert(frame.typeName)
            XCTAssertEqual(frame.direction == .phoneToMac, entry["direction"] as? String == "phone_to_mac", name)
            XCTAssertEqual(try FrameCodec.encode(frame), line + Data([0x0A]), name)
            XCTAssertEqual(try FrameCodec.decode(line + Data([0x0A])), frame, name)
        }
        XCTAssertTrue(types.isSuperset(of: ["workspace_command", "workspace_state", "workspace_ticket",
                                            "settings_command", "settings_state"]))
    }

    /// RR-532: the new fields decode as the Mac and phone read them, and the
    /// RR-456 vectors that carry none of them still decode as before.
    func testAgentWorkspaceAndSettingsFieldsDecode() throws {
        let extended = try objects("frames_extended")
        let plain = try objects("frames")
        func frame(_ name: String, in entries: [[String: Any]]) throws -> Frame {
            try FrameCodec.decode(Data(try XCTUnwrap(entries.first { $0["name"] as? String == name }?["line"] as? String).utf8))
        }
        for name in ["utterance_agent", "control_agent", "accepted_agent", "speech_agent", "speech_audio_agent",
                     "speech_control_agent", "status_agent"] {
            XCTAssertNotNil(try frame(name, in: extended).agent, name)
        }
        XCTAssertEqual(try frame("utterance_agent", in: extended).agent, "george")
        for name in ["utterance", "control_stop", "accepted", "speech_final", "speech_audio_first_part",
                     "speech_control", "status", "session_command_start"] {
            XCTAssertNil(try frame(name, in: plain).agent, name)
        }
        guard case .sessionState(let older) = try frame("session_state_ready_agents", in: plain) else {
            return XCTFail("expected session_state")
        }
        XCTAssertNil(older.agents)

        guard case .sessionCommand(let general) = try frame("session_command_start_general", in: extended) else {
            return XCTFail("expected session_command")
        }
        XCTAssertEqual(general.action, .start)
        XCTAssertNil(general.projectId, "no project means general-tasks")
        XCTAssertEqual(general.agent, "sky")

        guard case .sessionState(let state) = try frame("session_state_agents", in: extended) else {
            return XCTFail("expected session_state")
        }
        XCTAssertEqual(state.agents?.map(\.agent), RelayRemoteProtocol.agents)
        XCTAssertEqual(state.agents?.map(\.state), [.working, .off, .playing, .listening])
        XCTAssertEqual(state.agents?.first?.workingOn, "RR-120 review")
        XCTAssertNil(state.agents?[1].workingOn)

        guard case .workspaceState(let workspace) = try frame("workspace_state", in: extended) else {
            return XCTFail("expected workspace_state")
        }
        XCTAssertEqual(workspace.projects.map(\.name), ["relay-runner", "general-tasks"])
        XCTAssertEqual(workspace.tickets.map(\.status), [.inProgress, .queued, .backlog])
        XCTAssertEqual(workspace.tickets.map(\.agent), ["puck", nil, "sky"])
        XCTAssertNil(workspace.error)
        XCTAssertNil(Frame.workspaceState(workspace).seq, "workspace_state is not replayed")
        XCTAssertNil(workspace.truncated)
        guard case .workspaceState(let truncated) = try frame("workspace_state_truncated", in: extended) else {
            return XCTFail("expected workspace_state")
        }
        XCTAssertEqual(truncated.truncated, true)
        XCTAssertNil(workspace.stale)
        guard case .workspaceState(let stale) = try frame("workspace_state_stale", in: extended) else {
            return XCTFail("expected workspace_state")
        }
        XCTAssertEqual(stale.stale, true, "RR-585: the last list, kept while the Mac cannot read the board")
        XCTAssertNil(stale.error)
        XCTAssertEqual(stale.tickets.map(\.id), ["RR-120"])

        guard case .settingsCommand(let set) = try frame("settings_command_set", in: extended) else {
            return XCTFail("expected settings_command")
        }
        XCTAssertEqual(set, SettingsCommand(clientId: "3f2b8a52-6c1e-4f0a-9d57-0b7a1c2e4d10", action: .set,
                                            speechSpeedPercent: 150, model: "sonnet"))
        guard case .settingsState(let settings) = try frame("settings_state", in: extended) else {
            return XCTFail("expected settings_state")
        }
        XCTAssertEqual(settings.speechSpeedPercent, 130)
        XCTAssertEqual(settings.modelOptions?.map(\.value), ["fable", "opus", "sonnet", "haiku"])
        XCTAssertEqual(settings.sizingOptions?.last, SettingOption(value: "user_default", label: "Use my defaults"))
        guard case .settingsState(let unsupported) = try frame("settings_state_unsupported", in: extended) else {
            return XCTFail("expected settings_state")
        }
        XCTAssertEqual(unsupported, SettingsState(error: "Settings cannot be changed from the phone on this Mac yet."))
        XCTAssertEqual(Frame.settingsCommand(set).direction, .phoneToMac)
        XCTAssertEqual(Frame.workspaceCommand(WorkspaceCommand(clientId: set.clientId)).direction, .phoneToMac)
    }

    /// RR-551: `get` names a ticket and `workspace_ticket` carries its text,
    /// or an error in place of it, and a `done` status that the list never has.
    func testWorkspaceTicketVectorsDecode() throws {
        let extended = try objects("frames_extended")
        func frame(_ name: String, in entries: [[String: Any]]) throws -> Frame {
            try FrameCodec.decode(Data(try XCTUnwrap(entries.first { $0["name"] as? String == name }?["line"] as? String).utf8))
        }
        guard case .workspaceCommand(let get) = try frame("workspace_command_get", in: extended) else {
            return XCTFail("expected workspace_command")
        }
        XCTAssertEqual(get.action, .get)
        XCTAssertEqual(get.projectId, "6d23b5b1-6da7-4056-b328-7ea8167388c0")
        XCTAssertEqual(get.ticketId, "RR-120")
        guard case .workspaceCommand(let list) = try frame("workspace_command_list", in: extended) else {
            return XCTFail("expected workspace_command")
        }
        XCTAssertNil(list.projectId)
        XCTAssertNil(list.ticketId)
        guard case .workspaceTicket(let ticket) = try frame("workspace_ticket", in: extended) else {
            return XCTFail("expected workspace_ticket")
        }
        XCTAssertEqual(ticket.status, .inProgress)
        XCTAssertEqual(ticket.agent, "puck")
        XCTAssertTrue(try XCTUnwrap(ticket.markdown).hasPrefix("## Description\n"))
        XCTAssertNil(ticket.truncated)
        XCTAssertNil(ticket.error)
        XCTAssertEqual(Frame.workspaceTicket(ticket).direction, .macToPhone)
        XCTAssertNil(Frame.workspaceTicket(ticket).seq, "workspace_ticket is not replayed")
        guard case .workspaceTicket(let cut) = try frame("workspace_ticket_truncated", in: extended) else {
            return XCTFail("expected workspace_ticket")
        }
        XCTAssertEqual(cut.status, .done)
        XCTAssertEqual(cut.truncated, true)
        guard case .workspaceTicket(let failed) = try frame("workspace_ticket_error", in: extended) else {
            return XCTFail("expected workspace_ticket")
        }
        XCTAssertEqual(failed.error, "That ticket no longer exists.")
        XCTAssertNil(failed.markdown)
        XCTAssertNil(failed.title)
    }

    func testAudioDataLimitOnEncodeAndDecode() throws {
        let limits = try XCTUnwrap(vector("limits") as? [String: Any])
        let limit = limits["max_audio_data_bytes"] as! Int
        XCTAssertEqual(limit, RelayRemoteProtocol.maxAudioDataBytes)
        func part(_ bytes: Int) -> Frame {
            .speechAudio(SpeechAudio(seq: 46, part: 0, parts: 1, format: .aac, sampleRate: 24000,
                                     data: String(repeating: "A", count: bytes), last: true))
        }
        let line = try FrameCodec.encode(part(limit))
        XCTAssertLessThan(line.count, RelayRemoteProtocol.maxLineBytes)
        XCTAssertEqual(try FrameCodec.decode(line), part(limit))
        XCTAssertThrowsError(try FrameCodec.encode(part(limit + 1))) {
            XCTAssertEqual(($0 as? FrameError)?.code, "invalid_field")
        }
        let over = Data(String(decoding: line, as: UTF8.self)
            .replacingOccurrences(of: "\"data\":\"", with: "\"data\":\"A").utf8)
        XCTAssertThrowsError(try FrameCodec.decode(over)) {
            XCTAssertEqual(($0 as? FrameError)?.code, "invalid_field")
        }
    }

    func testSeqCounterIsMonotonic() {
        var counter = SeqCounter()
        XCTAssertEqual([counter.next(), counter.next(), counter.next()], [1, 2, 3])
    }

    func testClientIDDeduplicationVectors() throws {
        let vectors = try XCTUnwrap(vector("dedup") as? [String: Any])
        var dedup = ClientIDDeduplicator(window: vectors["window"] as! Int)
        let actual = (vectors["ids"] as! [String]).map { dedup.isDuplicate($0) }
        XCTAssertEqual(actual, vectors["expected_duplicates"] as! [Bool])
    }

    func testReplayVectors() throws {
        for scenario in try objects("replay") {
            let name = scenario["name"] as! String
            var counter = SeqCounter()
            var buffer = ReplayBuffer()
            for step in scenario["steps"] as! [[String: Any]] {
                let at = (step["at"] as? NSNumber)?.doubleValue ?? 0
                switch step["op"] as! String {
                case "send":
                    for _ in 0..<(step["count"] as! Int) {
                        let seq = counter.next()
                        try buffer.record(.status(Status(seq: seq, text: "frame \(seq)")), at: at)
                    }
                case "ack":
                    buffer.ack(step["seq"] as! Int)
                default:
                    let result = buffer.resume(after: step["after"] as? Int, at: at)
                    let expect = step["expect"] as! [String: Any]
                    let seqs = result.frames.compactMap(\.seq)
                    if let first = seqs.first, let last = seqs.last { XCTAssertEqual(seqs, Array(first...last), name) }
                    let range = (expect["replayed_range"] as? [Int]).map { [$0[0], $0[1]] }
                    XCTAssertEqual(seqs.isEmpty ? nil : [seqs.first!, seqs.last!], range, name)
                    XCTAssertEqual(result.dropped, expect["dropped"] as? Bool, name)
                    XCTAssertEqual(result.serverSeq, expect["server_seq"] as? Int, name)
                }
            }
        }
    }

    func testAudioReplayVectors() throws {
        func label(_ frame: Frame) -> String {
            switch frame {
            case .speechAudio(let audio): return "audio \(audio.seq).\(audio.part)"
            default: return "\(frame.typeName) \(frame.seq ?? -1)"
            }
        }
        for scenario in try objects("audio_replay") {
            let name = scenario["name"] as! String
            var counter = SeqCounter()
            var buffer = ReplayBuffer()
            var parts: [Int: Int] = [:]
            for step in scenario["steps"] as! [[String: Any]] {
                let at = (step["at"] as? NSNumber)?.doubleValue ?? 0
                switch step["op"] as! String {
                case "speech":
                    let seq = counter.next()
                    try buffer.record(.speech(Speech(seq: seq, kind: .final, source: .orchestrator,
                                                     text: "frame \(seq)", audio: true)), at: at)
                case "status":
                    let seq = counter.next()
                    try buffer.record(.status(Status(seq: seq, text: "frame \(seq)")), at: at)
                case "audio":
                    let seq = step["seq"] as! Int
                    for _ in 0..<(step["count"] as! Int) {
                        let part = parts[seq, default: 0]
                        parts[seq] = part + 1
                        let audio = SpeechAudio(seq: seq, part: part, parts: 0, format: .aac, sampleRate: 24000,
                                                data: "AAAA")
                        XCTAssertEqual(buffer.attach(audio), step["kept"] as? Bool, name)
                        XCTAssertNil(Frame.speechAudio(audio).seq, name)
                        XCTAssertThrowsError(try buffer.record(.speechAudio(audio), at: 0), name)
                    }
                case "ack":
                    buffer.ack(step["seq"] as! Int)
                default:
                    let result = buffer.resume(after: step["after"] as? Int, at: at)
                    let expect = step["expect"] as! [String: Any]
                    XCTAssertEqual(result.frames.map(label), expect["replayed"] as? [String], name)
                    XCTAssertEqual(result.dropped, expect["dropped"] as? Bool, name)
                    XCTAssertEqual(result.serverSeq, expect["server_seq"] as? Int, name)
                }
            }
        }
    }

    /// RR file uploads (user, 2026-11-28): the phone's pieces and the Mac's
    /// answer round-trip, and a piece past its limits is refused.
    func testFileUploadFramesRoundTripAndAreBounded() throws {
        let id = UUID().uuidString.lowercased()
        let piece = Frame.fileUpload(FileUpload(uploadId: id, name: "a.png", index: 0, total: 2, data: "AAAA"))
        XCTAssertEqual(piece.direction, .phoneToMac)
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(piece)), piece)
        let result = Frame.uploadResult(UploadResult(uploadId: id, received: 16))
        XCTAssertEqual(result.direction, .macToPhone)
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(result)), result)
        let bigData = String(repeating: "A", count: 33 * 1024)
        XCTAssertThrowsError(try FrameCodec.encode(.fileUpload(FileUpload(uploadId: id, name: "a", index: 0, total: 1,
                                                                         data: bigData))))
        XCTAssertThrowsError(try FrameCodec.encode(.fileUpload(FileUpload(uploadId: id, name: "a", index: 2, total: 2,
                                                                         data: ""))))
        XCTAssertThrowsError(try FrameCodec.encode(.fileUpload(FileUpload(uploadId: "x", name: "a", index: 0, total: 1,
                                                                         data: ""))))
        let tooMany = RelayRemoteProtocol.maxUploadBytes / RelayRemoteProtocol.uploadChunkBytes + 2
        XCTAssertThrowsError(try FrameCodec.encode(.fileUpload(FileUpload(uploadId: id, name: "a", index: 0,
                                                                         total: tooMany, data: ""))))
    }

    /// RR-588: the media frames round-trip byte for byte, as the Rust twin
    /// reads them, carry no replayable seq and are bounded.
    func testMediaFrameVectorsRoundTripByteForByte() throws {
        var types = Set<String>()
        for entry in try objects("frames_media") {
            let name = entry["name"] as! String
            let line = Data((entry["line"] as! String).utf8)
            let frame = try FrameCodec.decode(line)
            types.insert(frame.typeName)
            XCTAssertNil(frame.seq, name)
            XCTAssertEqual(frame.direction == .phoneToMac, entry["direction"] as? String == "phone_to_mac", name)
            XCTAssertEqual(try FrameCodec.encode(frame), line + Data([0x0A]), name)
            XCTAssertEqual(try FrameCodec.decode(line + Data([0x0A])), frame, name)
        }
        XCTAssertEqual(types, ["media", "media_chunk", "media_ack"])
        let media = try objects("frames_media")
        guard case .media(let video) = try FrameCodec.decode(Data((media[2]["line"] as! String).utf8)) else {
            return XCTFail("media_video")
        }
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.durationMs, 4033)
        XCTAssertEqual(video.parts, 4267)
        XCTAssertEqual(Frame.media(video).agent, "puck")
        // RR-617: a snippet is a media item of kind `snippet`; its caption is
        // its title and `language` names its syntax.
        guard case .media(let snippet) = try FrameCodec.decode(Data((media[3]["line"] as! String).utf8)) else {
            return XCTFail("media_snippet")
        }
        XCTAssertEqual(snippet.kind, .snippet)
        XCTAssertEqual(snippet.caption, "Uninstall command")
        XCTAssertEqual(snippet.language, "bash")
        XCTAssertEqual(snippet.parts, 1)
        XCTAssertEqual(Frame.media(snippet).agent, "sky")
    }

    /// RR-669: the notes frames round-trip byte for byte, as the Rust twin
    /// reads them, and are not replayed.
    func testNotesFrameVectorsRoundTripByteForByte() throws {
        var types = Set<String>()
        for entry in try objects("frames_notes") {
            let name = entry["name"] as! String
            let line = Data((entry["line"] as! String).utf8)
            let frame = try FrameCodec.decode(line)
            types.insert(frame.typeName)
            XCTAssertNil(frame.seq, name)
            XCTAssertEqual(frame.direction == .phoneToMac, entry["direction"] as? String == "phone_to_mac", name)
            XCTAssertEqual(try FrameCodec.encode(frame), line + Data([0x0A]), name)
            XCTAssertEqual(try FrameCodec.decode(line + Data([0x0A])), frame, name)
        }
        XCTAssertEqual(types, ["session_state", "notes_command", "notes_state", "note_detail", "note_text",
                               "note_deleted", "note_answer"])
    }

    /// RR-672: the recording frames round-trip byte for byte, as the Rust
    /// twin reads them, and are not replayed.
    func testRecordingFrameVectorsRoundTripByteForByte() throws {
        var types = Set<String>()
        for entry in try objects("frames_recordings") {
            let name = entry["name"] as! String
            let line = Data((entry["line"] as! String).utf8)
            let frame = try FrameCodec.decode(line)
            types.insert(frame.typeName)
            XCTAssertNil(frame.seq, name)
            XCTAssertEqual(frame.direction == .phoneToMac, entry["direction"] as? String == "phone_to_mac", name)
            XCTAssertEqual(try FrameCodec.encode(frame), line + Data([0x0A]), name)
            XCTAssertEqual(try FrameCodec.decode(line + Data([0x0A])), frame, name)
            if case .recordingOffer(let offer) = frame, offer.byteSize == 14_400_000 { XCTAssertEqual(offer.parts, 586) }
        }
        XCTAssertEqual(types, ["session_state", "recording_offer", "recording_chunk", "recording_status"])
    }

    /// RR-669: a long text joins back from its parts, wherever one ends, and
    /// anything else is refused.
    func testNoteTextPartsJoinBackToTheText() throws {
        let command = NotesCommand(clientId: UUID().uuidString.lowercased(), action: .text, noteId: "note-1",
                                   format: .markdown)
        for text in ["", "Short.", String(repeating: "\"é\\☕\n", count: 30_000)] {
            let transfer = NoteTextTransfer(command: command, format: .markdown, text: text)
            var bytes = Data()
            for part in 0..<transfer.parts {
                let line = try FrameCodec.encode(.noteText(transfer.frame(part: part)))
                XCTAssertLessThanOrEqual(line.count, RelayRemoteProtocol.maxLineBytes)
                bytes += try XCTUnwrap(Data(base64Encoded: transfer.frame(part: part).data ?? ""))
            }
            let sha256 = try XCTUnwrap(transfer.frame(part: 0).sha256)
            XCTAssertEqual(NoteTextTransfer.text(from: bytes, sha256: sha256), text)
            XCTAssertNil(NoteTextTransfer.text(from: bytes + Data([0x20]), sha256: sha256))
        }
    }

    /// RR-617: the phone asks for a link's preview and the Mac answers with it,
    /// inline and bounded; only `http(s)` URLs are accepted either way.
    func testLinkPreviewFramesRoundTripAndAreBounded() throws {
        let request = Frame.linkPreviewRequest(LinkPreviewRequest(url: "https://github.com/example/app/pull/61"))
        let requestLine = try FrameCodec.encode(request)
        XCTAssertEqual(String(decoding: requestLine, as: UTF8.self),
                       #"{"type":"link_preview_request","url":"https://github.com/example/app/pull/61"}"# + "\n")
        XCTAssertEqual(try FrameCodec.decode(requestLine), request)
        XCTAssertEqual(request.direction, .phoneToMac)
        XCTAssertNil(request.seq)

        let image = Data(repeating: 0xAB, count: RelayRemoteProtocol.maxLinkPreviewImageBytes).base64EncodedString()
        let preview = Frame.linkPreview(LinkPreview(url: "https://github.com/example/app/pull/61",
                                                    title: "Fix the dividers by example · Pull Request #61",
                                                    siteName: "GitHub", image: image, imageWidth: 600, imageHeight: 300))
        let previewLine = try FrameCodec.encode(preview)
        XCTAssertLessThan(previewLine.count, RelayRemoteProtocol.maxLineBytes)
        XCTAssertEqual(try FrameCodec.decode(previewLine), preview)
        XCTAssertEqual(preview.direction, .macToPhone)
        let object = try JSONSerialization.jsonObject(with: previewLine) as! [String: Any]
        XCTAssertEqual(Set(object.keys), ["type", "url", "title", "site_name", "image", "image_width", "image_height"])

        let plain = Frame.linkPreview(LinkPreview(url: "http://localhost:3000/"))
        XCTAssertEqual(String(decoding: try FrameCodec.encode(plain), as: UTF8.self),
                       #"{"type":"link_preview","url":"http://localhost:3000/"}"# + "\n")
        guard case .linkPreview(let decoded) = plain else { return XCTFail() }
        XCTAssertTrue(decoded.isPlain)

        XCTAssertThrowsError(try FrameCodec.encode(.linkPreview(LinkPreview(url: "https://example.com", image: image + "AAAA"))))
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "https://", "not a url",
                    "https://example.com/" + String(repeating: "a", count: LinkPreviewRequest.maxURLBytes)] {
            XCTAssertThrowsError(try FrameCodec.encode(.linkPreviewRequest(LinkPreviewRequest(url: bad))), bad)
            let line = Data(#"{"type":"link_preview_request","url":"\#(bad)"}"#.utf8)
            XCTAssertThrowsError(try FrameCodec.decode(line), bad) { error in
                XCTAssertEqual((error as? FrameError)?.code, "invalid_field", bad)
            }
        }
    }

    /// The phone asks for an agent's commands and the Mac answers with as
    /// many as fit one line.
    func testCommandListFramesRoundTripAndFitOneLine() throws {
        let request = Frame.commandListRequest(CommandListRequest(agent: "sky"))
        let requestLine = try FrameCodec.encode(request)
        XCTAssertEqual(String(decoding: requestLine, as: UTF8.self), #"{"agent":"sky","type":"command_list_request"}"# + "\n")
        XCTAssertEqual(try FrameCodec.decode(requestLine), request)
        XCTAssertEqual(request.direction, .phoneToMac)

        let list = Frame.commandList(CommandList(agent: "sky", commands: [
            CommandEntry(trigger: "/", name: "compact", detail: "Clear history but keep a summary"),
            CommandEntry(trigger: "$", name: "figma-use", detail: ""),
        ]))
        let listLine = try FrameCodec.encode(list)
        XCTAssertEqual(try FrameCodec.decode(listLine), list)
        XCTAssertEqual(list.direction, .macToPhone)
        XCTAssertThrowsError(try FrameCodec.encode(.commandList(CommandList(agent: "sky", commands: [
            CommandEntry(trigger: "@", name: "README.md", detail: ""),
        ]))))

        let many = (0..<2000).map { CommandEntry(trigger: "/", name: "skill-\($0)", detail: String(repeating: "d", count: 200)) }
        let fitted = CommandList.fitting(agent: "sky", many)
        XCTAssertGreaterThan(fitted.commands.count, 100)
        XCTAssertLessThan(fitted.commands.count, many.count)
        XCTAssertEqual(fitted.commands.first?.name, "skill-0", "the first ones are kept")
        XCTAssertNoThrow(try FrameCodec.encode(.commandList(fitted)))
    }

    /// RR-645: the Mac asks the phone for Remote mode on or off. It carries no
    /// seq and no agent; a codec that does not know the type refuses it as
    /// `unknown_type`, which an older phone logs and skips.
    func testRemoteModeRequestRoundTripsAndIsUnknownToOlderCodecs() throws {
        for enabled in [true, false] {
            let request = Frame.remoteModeRequest(RemoteModeRequest(enabled: enabled))
            let line = try FrameCodec.encode(request)
            XCTAssertEqual(String(decoding: line, as: UTF8.self), #"{"enabled":\#(enabled),"type":"remote_mode_request"}"# + "\n")
            XCTAssertEqual(try FrameCodec.decode(line), request)
            XCTAssertEqual(request.typeName, "remote_mode_request")
            XCTAssertEqual(request.direction, .macToPhone)
            XCTAssertNil(request.seq)
            XCTAssertNil(request.agent)
        }
        XCTAssertEqual(try FrameCodec.decode(Data(#"{"enabled":true,"extra":1,"type":"remote_mode_request"}"#.utf8)),
                       .remoteModeRequest(RemoteModeRequest(enabled: true)), "Unknown keys are ignored")
        XCTAssertThrowsError(try FrameCodec.decode(Data(#"{"type":"remote_mode_request"}"#.utf8)))
        XCTAssertThrowsError(try FrameCodec.decode(Data(#"{"enabled":true,"type":"remote_mode_request_v2"}"#.utf8))) {
            XCTAssertEqual(($0 as? FrameError)?.code, "unknown_type")
        }
    }

    /// RR-644: the Mac's prompt cards and the phone's answers round-trip with
    /// snake_case keys, name their agent, carry no seq, and fail closed.
    func testPromptCardFramesRoundTrip() throws {
        let card = Frame.promptCard(PromptCard(
            agent: "sky", cardId: "c1", kind: .question, title: "Tests", message: "Which suite should I run first?",
            tabs: [PromptCardTab(title: "Tests", done: false)], activeTab: 0,
            rows: [PromptCardRow(label: "Chat model", note: "the fastest", mark: "1"),
                   PromptCardRow(label: "Chat view", mark: "2")],
            highlighted: 0, field: PromptCardField(placeholder: "Type your own answer", action: "other"),
            actions: [PromptCardAction(id: "chat", title: "Chat about this instead")]))
        let line = try FrameCodec.encode(card)
        let text = String(decoding: line, as: UTF8.self)
        for key in [#""type":"prompt_card""#, #""card_id":"c1""#, #""card_version":1"#, #""active_tab":0"#,
                    #""kind":"question""#] {
            XCTAssertTrue(text.contains(key), key)
        }
        XCTAssertEqual(try FrameCodec.decode(line), card)
        XCTAssertEqual(card.direction, .macToPhone)
        XCTAssertEqual(card.agent, "sky")
        XCTAssertNil(card.seq)

        let panel = Frame.promptCard(PromptCard(
            agent: "puck", cardId: "c2", kind: .panel, title: "Effort", tabs: [PromptCardTab(title: "Status")],
            activeTab: 0, tabsSelectable: true, rows: [PromptCardRow(label: "relay-actions", mark: "✔")],
            chooser: PromptCardChooser(options: ["Low", "High"], selected: 1, captions: ["Faster", "Smarter"]),
            blocks: [PromptCardBlock(type: "heading", text: "Local"), PromptCardBlock(type: "row", index: 0),
                     PromptCardBlock(type: "control", text: "◐ Medium effort",
                                     actions: [PromptCardAction(id: "control.0.0", title: "←")])],
            actions: [PromptCardAction(id: "key.0", title: "Close")], sending: true, notice: "Busy"))
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(panel)), panel)

        let clear = Frame.promptCardClear(PromptCardClear(agent: "sky", cardId: "c1"))
        XCTAssertEqual(String(decoding: try FrameCodec.encode(clear), as: UTF8.self),
                       #"{"agent":"sky","card_id":"c1","type":"prompt_card_clear"}"# + "\n")
        XCTAssertEqual(clear.direction, .macToPhone)

        let answer = Frame.promptAnswer(PromptAnswer(agent: "sky", cardId: "c1", action: "other", text: "Unit tests"))
        XCTAssertEqual(String(decoding: try FrameCodec.encode(answer), as: UTF8.self),
                       #"{"action":"other","agent":"sky","card_id":"c1","text":"Unit tests","type":"prompt_answer"}"# + "\n")
        XCTAssertEqual(answer.direction, .phoneToMac)
        let row = Frame.promptAnswer(PromptAnswer(agent: "sky", cardId: "c1", row: 2))
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(row)), row)

        let result = Frame.promptAnswerResult(PromptAnswerResult(agent: "sky", cardId: "c1", accepted: false,
                                                                 reason: "This changed on the Mac."))
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(result)), result)
        XCTAssertEqual(result.direction, .macToPhone)

        // Unknown keys are ignored, so a later Mac can add fields.
        XCTAssertEqual(try FrameCodec.decode(Data(#"{"agent":"sky","card_id":"c1","extra":1,"type":"prompt_card_clear"}"#.utf8)),
                       clear)
        // An answer names exactly one thing, and a card its rows in range.
        for bad in [PromptAnswer(agent: "sky", cardId: "c1"),
                    PromptAnswer(agent: "sky", cardId: "c1", action: "allow", row: 0),
                    PromptAnswer(agent: "sky", cardId: "", action: "allow"),
                    PromptAnswer(agent: "sky", cardId: "c1", row: -1)] {
            XCTAssertThrowsError(try FrameCodec.encode(.promptAnswer(bad)))
        }
        XCTAssertThrowsError(try FrameCodec.encode(.promptCard(PromptCard(
            agent: "sky", cardId: "c1", kind: .picker, title: "x", rows: [], highlighted: 0))))
        XCTAssertThrowsError(try FrameCodec.encode(.promptCard(PromptCard(
            agent: "sky", cardId: "c1", kind: .panel, title: "x", blocks: [PromptCardBlock(type: "row", index: 3)]))))
    }

    /// An agent's work as the Mac's chat shows it, and a command's printed
    /// output as parts in a snippet's header, round-trip; a long step is fitted.
    func testAgentWorkFramesRoundTrip() throws {
        let work = Frame.agentWork(AgentWork(
            agent: "sky", rowId: "r1",
            steps: [WorkStep(id: "t1", verb: "Edited", target: "Sources/App.swift", state: .done,
                             diff: [ChatDiffLine(kind: .removed, text: "a"), ChatDiffLine(kind: .added, text: "b")],
                             added: 1, removed: 1),
                    WorkStep(id: "t2", verb: "Ran", target: "swift test")],
            working: true, since: 1_800_000_000, activity: "running a command",
            todos: [WorkTodo(text: "Run the tests", status: .inProgress)], contextTokens: 137_000,
            contextWindow: 500_000, fiveHourUsed: 42, fiveHourResetsAt: 1_800_003_600,
            compaction: "Compacting the conversation…", compactionId: "c1"))
        let line = try FrameCodec.encode(work)
        let text = String(decoding: line, as: UTF8.self)
        for key in [#""type":"agent_work""#, #""row_id":"r1""#, #""status":"in_progress""#, #""state":"running""#,
                    #""context_window":500000"#, #""five_hour_used":42"#] {
            XCTAssertTrue(text.contains(key), key)
        }
        XCTAssertEqual(try FrameCodec.decode(line), work)
        XCTAssertEqual(work.direction, .macToPhone)
        XCTAssertEqual(work.agent, "sky")
        XCTAssertThrowsError(try FrameCodec.encode(.agentWork(AgentWork(agent: ""))))
        if case .agentWork(let decoded) = work { XCTAssertEqual(decoded.contextLabel, "137k / 500k context") }

        let long = AgentWork(agent: "sky", steps: (0..<100).map {
            WorkStep(id: "\($0)", verb: "Edited", target: String(repeating: "p", count: 1000),
                     diff: (0..<200).map { ChatDiffLine(kind: .added, text: "\($0)") })
        }).fitting()
        XCTAssertEqual(long.steps.count, AgentWork.stepLimit)
        XCTAssertEqual(long.steps.last?.id, "99", "the newest steps stay")
        XCTAssertEqual(long.steps[0].diff?.count, AgentWork.diffLimit + 1)
        XCTAssertEqual(long.steps[0].diff?.last, ChatDiffLine(kind: .more, text: "176 more lines"))
        XCTAssertNoThrow(try FrameCodec.encode(.agentWork(long)))

        let report = CommandReport(parts: [
            .meter(CommandReport.Meter(title: "Opus 5.5", value: "49.9k / 500k tokens", used: 10)),
            .fields(title: nil, fields: [CommandReport.Field(name: "Model", value: "Opus 5.5")]),
            .diff([ChatDiffLine(kind: .header, text: "a.swift")]),
        ])
        let media = Frame.media(Media(seq: 1, mediaId: "6f1d2c3b-4a5e-4f60-8a7b-9c0d1e2f3a4b", agent: "sky", kind: .snippet, mime: "text/plain",
                                      filename: "snippet.txt", byteSize: 4, sha256: String(repeating: "0", count: 64),
                                      caption: "/context", report: report))
        XCTAssertEqual(try FrameCodec.decode(try FrameCodec.encode(media)), media)
        // Unknown to an older codec, which ignores the line.
        XCTAssertThrowsError(try FrameCodec.decode(Data(#"{"agent":"sky","type":"agent_work_v2"}"#.utf8))) {
            XCTAssertEqual(($0 as? FrameError)?.code, "unknown_type")
        }
    }

    /// RR-668: a chat row travels whole, or is offered and pulled in parts.
    func testChatRowFramesRoundTrip() throws {
        let row = ChatRow(id: "r1", kind: .reply, date: 1_800_000_000, text: "# Done\n\n| a | b |\n|---|---|\n| 1 | \"2\" |",
                          commandSeq: 7, acknowledgement: "On it.")
        let whole = Frame.chatRow(ChatRowFrame(agent: "sky", rowId: "r1", after: "r0", row: row))
        let line = try FrameCodec.encode(whole)
        XCTAssertEqual(try FrameCodec.decode(line), whole)
        XCTAssertEqual(whole.direction, .macToPhone)
        XCTAssertEqual(whole.agent, "sky")
        XCTAssertNil(whole.seq)
        for key in [#""type":"chat_row""#, #""row_id":"r1""#, #""command_seq":7"#, #""kind":"reply""#] {
            XCTAssertTrue(String(decoding: line, as: UTF8.self).contains(key), key)
        }
        XCTAssertNil(ChatRowTransfer(agent: "sky", row: row), "short enough to travel whole")

        // Every kind, with everything a row can carry.
        for kind in ChatRowKind.allCases {
            let full = ChatRow(id: "r2", kind: kind, date: 1, text: "text", commandSeq: 1, isAcknowledgement: true,
                               acknowledgement: "a", files: ["a.txt"],
                               steps: [WorkStep(id: "t", verb: "Ran", target: "ls", state: .failed)],
                               media: ChatRowMedia(id: "m", kind: .video, filename: "a.mp4", caption: "c", language: "x",
                                                   width: 1, height: 2, durationMs: 3),
                               report: CommandReport(parts: [.table(title: "t", header: ["a"], rows: [["b"]])]))
            let frame = Frame.chatRow(ChatRowFrame(agent: "sky", rowId: "r2", row: full))
            XCTAssertEqual(try FrameCodec.decode(FrameCodec.encode(frame)), frame, kind.rawValue)
        }

        // A long one: offered, then every part within a line, and whole again.
        var long = row
        long.text = String(repeating: "\"é\\✓\n\u{1}", count: 20_000)
        let transfer = try XCTUnwrap(ChatRowTransfer(agent: "sky", row: long))
        let offer = Frame.chatRow(transfer.offer(after: "r0"))
        XCTAssertEqual(try FrameCodec.decode(FrameCodec.encode(offer)), offer)
        var json = Data()
        for part in 0..<transfer.parts {
            let frame = Frame.chatRow(transfer.frame(part: part))
            guard case .chatRow(let decoded) = try FrameCodec.decode(FrameCodec.encode(frame)) else { return XCTFail() }
            XCTAssertEqual(decoded.part, part)
            json += try XCTUnwrap(Data(base64Encoded: decoded.data ?? ""))
        }
        XCTAssertEqual(ChatRowTransfer.row(from: json, id: transfer.id), long)
        XCTAssertNil(ChatRowTransfer.row(from: json.dropLast(), id: transfer.id), "not what was offered")
        XCTAssertEqual(ChatRowTransfer(agent: "sky", row: long)?.id, transfer.id)
        long.text += "."
        XCTAssertNotEqual(ChatRowTransfer(agent: "sky", row: long)?.id, transfer.id, "other content is another transfer")

        for bad in [ChatRowFrame(agent: "", rowId: "r1", row: row), ChatRowFrame(agent: "sky", rowId: "r9", row: row),
                    ChatRowFrame(agent: "sky", rowId: "r1"),
                    ChatRowFrame(agent: "sky", rowId: "r1", row: row, transferId: transfer.id, parts: 2),
                    ChatRowFrame(agent: "sky", rowId: "r1", transferId: "x", parts: 2),
                    ChatRowFrame(agent: "sky", rowId: "r1", transferId: transfer.id, parts: 2, part: 2, data: ""),
                    ChatRowFrame(agent: "sky", rowId: "r1", transferId: transfer.id, parts: 2, part: 1)] {
            XCTAssertThrowsError(try FrameCodec.encode(.chatRow(bad)))
        }
    }

    /// RR-668: a kind of row a later Mac adds decodes, and so does a field; a
    /// codec that does not know the frame reports it as `unknown_type`.
    func testAChatRowFromALaterMac() throws {
        let later = #"{"agent":"sky","row":{"date":1,"id":"r1","kind":"poll","text":"Lunch?","votes":3},"row_id":"r1","type":"chat_row"}"#
        guard case .chatRow(let frame) = try FrameCodec.decode(Data(later.utf8)) else { return XCTFail() }
        XCTAssertEqual(frame.row, ChatRow(id: "r1", kind: .other, date: 1, text: "Lunch?"))
        XCTAssertThrowsError(try FrameCodec.decode(Data(later.replacingOccurrences(of: "chat_row", with: "chat_row_v2").utf8))) {
            XCTAssertEqual($0 as? FrameError, .unknownType("chat_row_v2"))
        }
    }

    /// RR-644: an older codec, which knows none of the card frames, reports
    /// them as `unknown_type` (the phone logs and ignores the line), and an
    /// unknown card kind from a later Mac fails decoding rather than drawing.
    func testPromptCardFramesAreUnknownToOlderCodecs() throws {
        for type in ["prompt_card_v2", "prompt_card_clear_v2"] {
            XCTAssertThrowsError(try FrameCodec.decode(Data(#"{"agent":"sky","card_id":"c1","type":"\#(type)"}"#.utf8))) {
                XCTAssertEqual(($0 as? FrameError)?.code, "unknown_type")
            }
        }
        let later = #"{"actions":[],"agent":"sky","card_id":"c1","card_version":1,"kind":"form","rows":[],"title":"x","type":"prompt_card"}"#
        XCTAssertThrowsError(try FrameCodec.decode(Data(later.utf8))) {
            XCTAssertEqual(($0 as? FrameError)?.code, "invalid_field")
        }
    }

    /// RR-644: a card too long for one line is cut to fit, rows from the end.
    func testPromptCardFitsOneLine() throws {
        let rows = (0..<600).map { PromptCardRow(label: "Row \($0) " + String(repeating: "x", count: 300)) }
        let card = PromptCard(agent: "sky", cardId: "c1", kind: .panel, title: "Big", rows: rows, highlighted: 599,
                              blocks: rows.indices.map { PromptCardBlock(type: "row", index: $0) })
        XCTAssertThrowsError(try FrameCodec.encode(.promptCard(card)))
        let fitted = card.fitting()
        XCTAssertNoThrow(try FrameCodec.encode(.promptCard(fitted)))
        XCTAssertLessThan(fitted.rows.count, rows.count)
        XCTAssertEqual(fitted.blocks?.count, fitted.rows.count)
        XCTAssertNil(fitted.highlighted)
        let long = PromptCard(agent: "sky", cardId: "c1", kind: .permission, title: "Run",
                              subject: String(repeating: "y", count: 10_000))
        XCTAssertEqual(long.fitting().subject?.count, PromptCard.maxSubject)
    }

    /// RR-617: only written-out `http(s)` links get cards, at most three, once each.
    func testWebLinksAreFoundInText() {
        let text = """
        Merged in https://github.com/example/app/pull/61. See README.md, www.example.com and \
        http://localhost:3000/trails (twice: https://github.com/example/app/pull/61) and https://a.example/1 \
        and https://b.example/2.
        """
        XCTAssertEqual(WebLinks.find(in: text).map(\.absoluteString), [
            "https://github.com/example/app/pull/61", "http://localhost:3000/trails", "https://a.example/1",
        ])
        XCTAssertEqual(WebLinks.find(in: "No links here, just README.md and file:///tmp/a.").count, 0)
        XCTAssertEqual(WebLinks.find(in: "").count, 0)
    }

    /// RR-617: previews are fetched only for public hosts.
    func testOnlyPublicLinksArePreviewable() {
        for link in ["https://github.com/example/app/pull/61", "http://example.com", "https://8.8.8.8/",
                     "https://[2606:4700:4700::1111]/", "https://sub.example.co.uk/path?q=1"] {
            XCTAssertTrue(WebLinks.isPreviewable(URL(string: link)!), link)
        }
        for link in ["http://localhost:3000/", "http://LOCALHOST/", "http://app.localhost/", "http://127.0.0.1:8080",
                     "http://127.1.2.3/", "http://0.0.0.0/", "http://10.1.2.3/", "http://172.16.0.1/", "http://172.31.255.255/",
                     "http://192.168.1.20/", "http://169.254.169.254/latest/meta-data", "http://100.64.0.1/",
                     "http://100.127.255.254/", "http://224.0.0.1/", "http://255.255.255.255/", "http://[::1]/",
                     "http://[::]/", "http://[fe80::1]/", "http://[fd00::1]/", "http://[fc00::1]/", "http://[ff02::1]/",
                     "http://[::ffff:192.168.1.1]/", "http://[::ffff:127.0.0.1]/", "http://nas.local/", "http://printer.lan/",
                     "http://router/", "http://intranet/", "file:///etc/hosts", "ftp://example.com/", "mailto:a@example.com"] {
            XCTAssertFalse(WebLinks.isPreviewable(URL(string: link)!), link)
        }
        XCTAssertTrue(WebLinks.isPreviewable(URL(string: "http://172.32.0.1/")!), "just past 172.16/12")
        XCTAssertTrue(WebLinks.isPreviewable(URL(string: "http://100.128.0.1/")!), "just past 100.64/10")
        XCTAssertEqual(WebLinks.isPublicAddress("github.com"), nil)
    }

    func testSnippetTextCollapsesPastItsLineLimit() {
        let text = (1...20).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(SnippetText.collapsed(text, lines: 12).hidden, 8)
        XCTAssertEqual(SnippetText.collapsed(text, lines: 12).shown.split(separator: "\n").count, 12)
        XCTAssertEqual(SnippetText.collapsed(text, lines: 20).shown, text)
        XCTAssertEqual(SnippetText.collapsed("a\r\nb\r\nc", lines: 2).hidden, 1, "CRLF counts as a line break")
    }

    /// RR-588: a full chunk stays well inside the line limit, and one byte
    /// more data is refused on both encode and decode.
    func testMediaChunkDataLimit() throws {
        let id = UUID().uuidString.lowercased()
        let full = Data(repeating: 0xAB, count: RelayRemoteProtocol.mediaChunkBytes).base64EncodedString()
        XCTAssertEqual(full.utf8.count, RelayRemoteProtocol.maxAudioDataBytes)
        let line = try FrameCodec.encode(.mediaChunk(MediaChunk(mediaId: id, part: 0, parts: 1, data: full, last: true)))
        XCTAssertLessThan(line.count, RelayRemoteProtocol.maxLineBytes)
        XCTAssertThrowsError(try FrameCodec.encode(.mediaChunk(MediaChunk(mediaId: id, part: 0, parts: 1,
                                                                         data: full + "A"))))
    }
}
