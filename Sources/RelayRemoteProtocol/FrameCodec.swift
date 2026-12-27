import Foundation

/// Errors shared with the Python twin; `code` strings are identical on both sides.
public enum FrameError: Error, Equatable, Sendable {
    case invalidJSON
    case unknownType(String)
    case missingField(String)
    case invalidField(String)
    case lineTooLong(Int)

    public var code: String {
        switch self {
        case .invalidJSON: return "invalid_json"
        case .unknownType: return "unknown_type"
        case .missingField: return "missing_field"
        case .invalidField: return "invalid_field"
        case .lineTooLong: return "line_too_long"
        }
    }
}

/// Newline-delimited JSON codec. Keys are sorted and output is compact so the
/// bytes are canonical and identical to the Python encoder.
public enum FrameCodec {
    /// Returns the frame as one line including the trailing newline.
    public static func encode(_ frame: Frame) throws -> Data {
        try validate(frame)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        var line = try encoder.encode(frame)
        guard line.count <= RelayRemoteProtocol.maxLineBytes else {
            throw FrameError.lineTooLong(line.count)
        }
        line.append(0x0A)
        return line
    }

    /// Decodes one line; a single trailing newline is accepted.
    public static func decode(_ line: Data) throws -> Frame {
        var body = line
        if body.last == 0x0A { body.removeLast() }
        guard body.count <= RelayRemoteProtocol.maxLineBytes else {
            throw FrameError.lineTooLong(body.count)
        }
        guard (try? JSONSerialization.jsonObject(with: body)) is [String: Any] else {
            throw FrameError.invalidJSON
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let frame: Frame
        do {
            frame = try decoder.decode(Frame.self, from: body)
        } catch let error as FrameError {
            throw error
        } catch DecodingError.keyNotFound(let key, _) {
            throw FrameError.missingField(key.stringValue)
        } catch DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
                DecodingError.dataCorrupted(let context) {
            throw FrameError.invalidField(context.codingPath.last?.stringValue ?? "")
        }
        try validate(frame)
        return frame
    }

    private static func requireElapsed(_ seconds: Int?) throws {
        if let seconds, seconds < 0 { throw FrameError.invalidField("recording_seconds") }
    }

    private static func validate(_ frame: Frame) throws {
        switch frame {
        case .utterance(let f): try requireUUID(f.clientId)
        case .control(let f): try requireUUID(f.clientId)
        case .remoteMode(let f): try requireUUID(f.clientId)
        case .hello(let f): try requireElapsed(f.recordingSeconds)
        case .recordingState(let f):
            try requireUUID(f.clientId)
            try requireElapsed(f.recordingSeconds)
        case .sessionCommand(let f): try requireUUID(f.clientId)
        case .workspaceCommand(let f): try requireUUID(f.clientId)
        case .settingsCommand(let f): try requireUUID(f.clientId)
        case .accepted(let f): try requireUUID(f.clientId)
        case .fileUpload(let f):
            guard UUID(uuidString: f.uploadId) != nil else { throw FrameError.invalidField("upload_id") }
            guard f.total > 0, f.total * RelayRemoteProtocol.uploadChunkBytes
                    < RelayRemoteProtocol.maxUploadBytes + RelayRemoteProtocol.uploadChunkBytes else {
                throw FrameError.invalidField("total")
            }
            guard (0..<f.total).contains(f.index) else { throw FrameError.invalidField("index") }
            guard f.data.utf8.count <= (RelayRemoteProtocol.uploadChunkBytes / 3) * 4 else { throw FrameError.invalidField("data") }
        case .speechAudio(let f):
            guard f.data.utf8.count <= RelayRemoteProtocol.maxAudioDataBytes else { throw FrameError.invalidField("data") }
        case .media(let f):
            try requireMediaID(f.mediaId)
            guard (1...RelayRemoteProtocol.maxMediaVideoBytes).contains(f.byteSize) else {
                throw FrameError.invalidField("byte_size")
            }
            guard RelayRemoteProtocol.isSHA256(f.sha256) else { throw FrameError.invalidField("sha256") }
        case .mediaChunk(let f):
            try requireMediaID(f.mediaId)
            guard f.parts > 0 else { throw FrameError.invalidField("parts") }
            guard (0..<f.parts).contains(f.part) else { throw FrameError.invalidField("part") }
            guard f.data.utf8.count <= RelayRemoteProtocol.maxAudioDataBytes else { throw FrameError.invalidField("data") }
        case .mediaAck(let f):
            try requireMediaID(f.mediaId)
            if let next = f.nextPart, next < 0 { throw FrameError.invalidField("next_part") }
        case .linkPreviewRequest(let f):
            try requireWebURL(f.url)
        case .linkPreview(let f):
            try requireWebURL(f.url)
            if let image = f.image, image.utf8.count > (RelayRemoteProtocol.maxLinkPreviewImageBytes + 2) / 3 * 4 {
                throw FrameError.invalidField("image")
            }
        case .commandListRequest(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
        case .commandList(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
            guard f.commands.allSatisfy({ ["/", "$"].contains($0.trigger) && !$0.name.isEmpty }) else {
                throw FrameError.invalidField("commands")
            }
        case .promptCard(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
            guard !f.cardId.isEmpty else { throw FrameError.invalidField("card_id") }
            if let highlighted = f.highlighted, !f.rows.indices.contains(highlighted) {
                throw FrameError.invalidField("highlighted")
            }
            guard (f.blocks ?? []).allSatisfy({ $0.type != "row" || f.rows.indices.contains($0.index ?? -1) }) else {
                throw FrameError.invalidField("blocks")
            }
            if let chooser = f.chooser, !chooser.options.indices.contains(chooser.selected) {
                throw FrameError.invalidField("chooser")
            }
        case .promptCardClear(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
            guard !f.cardId.isEmpty else { throw FrameError.invalidField("card_id") }
        case .promptAnswer(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
            guard !f.cardId.isEmpty else { throw FrameError.invalidField("card_id") }
            let named = [f.action != nil, f.row != nil, f.tab != nil, f.option != nil].filter { $0 }.count
            guard named == 1 else { throw FrameError.invalidField("action") }
            guard [f.row, f.tab, f.option].allSatisfy({ ($0 ?? 0) >= 0 }) else { throw FrameError.invalidField("row") }
        case .promptAnswerResult(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
        case .agentWork(let f):
            guard !f.agent.isEmpty else { throw FrameError.invalidField("agent") }
        case .chatRow(let f):
            guard f.isValid else { throw FrameError.invalidField("chat_row") }
        case .notesCommand(let f):
            try requireUUID(f.clientId)
            if let field = f.invalidField { throw FrameError.invalidField(field) }
        case .noteDetail(let f): try requireUUID(f.clientId)
        case .noteText(let f):
            try requireUUID(f.clientId)
            if let field = f.invalidField { throw FrameError.invalidField(field) }
        case .noteDeleted(let f): try requireUUID(f.clientId)
        case .noteAnswer(let f): try requireUUID(f.clientId)
        case .recordingOffer(let f): try requireRecording(f.recordingId, f.invalidField)
        case .recordingChunk(let f): try requireRecording(f.recordingId, f.invalidField)
        case .recordingStatus(let f): try requireRecording(f.recordingId, f.invalidField)
        default: break
        }
    }

    private static func requireMediaID(_ value: String) throws {
        guard UUID(uuidString: value) != nil else { throw FrameError.invalidField("media_id") }
    }

    private static func requireRecording(_ id: String, _ invalidField: String?) throws {
        guard UUID(uuidString: id) != nil else { throw FrameError.invalidField("recording_id") }
        if let invalidField { throw FrameError.invalidField(invalidField) }
    }

    /// RR-617: an absolute `http` or `https` URL of bounded length.
    private static func requireWebURL(_ value: String) throws {
        guard value.utf8.count <= LinkPreviewRequest.maxURLBytes, let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else {
            throw FrameError.invalidField("url")
        }
    }

    private static func requireUUID(_ value: String) throws {
        guard UUID(uuidString: value) != nil else { throw FrameError.invalidField("client_id") }
    }
}
