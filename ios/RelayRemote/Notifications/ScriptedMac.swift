#if DEBUG
import AudioToolbox
import Foundation
import Network
import RelayRemoteKit
import RelayRemoteProtocol

/// Debug only (RR-545): a scripted Mac inside the app, for checking reply
/// notifications on the simulator without a paired Mac. `--scripted-mac=<s>`
/// connects to it instead of the paired Mac; it welcomes the phone, answers
/// pings, and every `s` seconds George sends a reply of two `speech` frames,
/// voiced by the Mac, so the phone shows them without playing them.
/// `--scripted-mac-drop=<s>` drops the connection after `s` seconds and then
/// refuses every reconnect, as an unreachable Mac does. RR-568:
/// `--scripted-mac-voiced` voices each reply on the phone with a short tone
/// instead, for checking Background playback. RR-671: it lists notes and takes
/// recordings from the phone, slowly enough to watch, and makes a note of each.
final class ScriptedMac: RemoteTransport, @unchecked Sendable {
    static let mac = PairedMac(deviceID: "scripted-mac", deviceName: "Simulator", user: "me", hosts: ["Mac.local"],
                               port: 22, hostKeyFingerprints: ["SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"])
    static let endpoints = StaticEndpoints([.hostPort(host: "192.0.2.1", port: 22)])

    private let replyEvery: Double
    private let dropAfter: Double?
    private let voiced: Bool
    private let lock = NSLock()
    private var seq = 0
    private var command = 0
    private var dropped = false
    private var recordings: [String: (offer: RecordingOffer, parts: Int)] = [:]
    private var notes = [NoteEntry(id: "scripted-1", code: "N1", title: "A note already on the Mac",
                                   startedAt: Date().addingTimeInterval(-3_600).ISO8601Format(), durationSeconds: 840,
                                   recordingState: .completed)]

    init(replyEvery: Double, dropAfter: Double?, voiced: Bool = false) {
        self.replyEvery = replyEvery
        self.dropAfter = dropAfter
        self.voiced = voiced
    }

    func connect(to endpoint: NWEndpoint, credentials: SSHCredentials) async throws -> RemoteConnection {
        if lock.withLock({ dropped }) { throw RemoteFailure.unreachable }
        return Connection(mac: self)
    }

    fileprivate func nextReply() -> [Frame] {
        lock.withLock {
            command += 1
            seq += 2
            let spokenBy: SpokenBy = voiced ? .phone : .mac
            let audio: Bool? = voiced ? true : nil
            var frames: [Frame] = [
                .speech(Speech(seq: seq - 1, kind: .handoff, source: .messenger, text: "Checking the release build now.",
                               relayCommandSeq: command, spokenBy: spokenBy, audio: audio, agent: "george")),
                .speech(Speech(seq: seq, kind: .final, source: .orchestrator,
                               text: "Reply \(command): the build passed and every test is green.",
                               relayCommandSeq: command, spokenBy: spokenBy, audio: audio, agent: "george")),
            ]
            if voiced, let tone = Self.tone {
                frames.insert(Self.voice(seq - 1, tone), at: 1)
                frames.append(Self.voice(seq, tone))
            }
            return frames
        }
    }

    fileprivate var notesState: NotesState { lock.withLock { NotesState(notes: notes) } }

    /// Takes a recording's next part (or none, for an offer); says which is wanted then.
    fileprivate func take(_ id: String, offer: RecordingOffer? = nil, part: Int? = nil) -> RecordingStatus? {
        lock.withLock {
            if let offer, recordings[id] == nil { recordings[id] = (offer, 0) }
            guard let held = recordings[id] else { return nil }
            if let part {
                guard part == held.parts else { return nil }
                recordings[id]?.parts += 1
            }
            let next = recordings[id]?.parts ?? 0
            return RecordingStatus(recordingId: id, state: next < held.offer.parts ? .receiving : .received, nextPart: next)
        }
    }

    /// The note of a whole recording, made once.
    fileprivate func makeNote(_ id: String) -> String {
        lock.withLock {
            let noteID = "note-\(id)"
            if let offer = recordings[id]?.offer, !notes.contains(where: { $0.id == noteID }) {
                notes.insert(NoteEntry(id: noteID, code: "N\(notes.count + 1)", title: "The note of your recording",
                                       startedAt: offer.startedAt, durationSeconds: offer.durationMs / 1_000,
                                       recordingState: .completed), at: 0)
            }
            return noteID
        }
    }

    private static func voice(_ seq: Int, _ tone: Data) -> Frame {
        .speechAudio(SpeechAudio(seq: seq, part: 0, parts: 1, format: .aac, sampleRate: 24_000,
                                 data: tone.base64EncodedString(), last: true, agent: "george"))
    }

    /// A 1.5 s, 440 Hz tone as AAC-LC in ADTS framing, encoded once.
    private static let tone: Data? = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scripted-mac-tone.aac")
        var fileFormat = AudioStreamBasicDescription(mSampleRate: 24_000, mFormatID: kAudioFormatMPEG4AAC,
                                                     mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1024,
                                                     mBytesPerFrame: 0, mChannelsPerFrame: 1, mBitsPerChannel: 0,
                                                     mReserved: 0)
        var file: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(url as CFURL, kAudioFileAAC_ADTSType, &fileFormat, nil,
                                        AudioFileFlags.eraseFile.rawValue, &file) == noErr, let file else { return nil }
        var clientFormat = AudioStreamBasicDescription(mSampleRate: 24_000, mFormatID: kAudioFormatLinearPCM,
                                                       mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                       mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                                       mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientFormat)
        var samples = (0..<36_000).map { Float(sin(2 * Double.pi * 440 * Double($0) / 24_000) * 0.3) }
        let status = samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return ExtAudioFileWrite(file, UInt32(36_000), &list)
        }
        ExtAudioFileDispose(file)
        guard status == noErr, let data = try? Data(contentsOf: url),
              data.base64EncodedString().utf8.count <= RelayRemoteProtocol.maxAudioDataBytes else { return nil }
        return data
    }()

    fileprivate var serverSeq: Int { lock.withLock { seq } }
    fileprivate func drop() { lock.withLock { dropped = true } }

    private final class Connection: RemoteConnection, @unchecked Sendable {
        let lines: AsyncThrowingStream<Data, Error>
        private let continuation: AsyncThrowingStream<Data, Error>.Continuation
        private let mac: ScriptedMac
        private let lock = NSLock()
        private var tasks: [Task<Void, Never>] = []

        init(mac: ScriptedMac) {
            self.mac = mac
            (lines, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        }

        func send(_ line: Data) {
            guard let frame = try? FrameCodec.decode(line) else { return }
            switch frame {
            case .hello:
                deliver(.welcome(Welcome(sessionState: "running", serverSeq: mac.serverSeq, dropped: false)))
                deliver(.sessionState(SessionState(appRunning: true, session: .ready, projectName: "relay-runner",
                                                   activeAgent: "george", runningAgents: ["george"], notes: true, recordings: true)))
                start()
            case .ping(let ping):
                deliver(.pong(Pong(t: ping.t)))
            case .notesCommand(let command) where command.action == .list:
                deliver(.notesState(mac.notesState))
            case .recordingOffer(let offer):
                answer(mac.take(offer.recordingId, offer: offer))
            case .recordingChunk(let chunk):
                answer(mac.take(chunk.recordingId, part: chunk.part))
            default:
                break
            }
        }

        func close() {
            lock.withLock { tasks }.forEach { $0.cancel() }
            continuation.finish()
        }

        private func start() {
            let every = mac.replyEvery
            let replies = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(every))
                    guard !Task.isCancelled, let self else { return }
                    for frame in mac.nextReply() { deliver(frame) }
                }
            }
            var started = [replies]
            if let dropAfter = mac.dropAfter {
                started.append(Task { [weak self] in
                    try? await Task.sleep(for: .seconds(dropAfter))
                    guard !Task.isCancelled, let self else { return }
                    mac.drop()
                    continuation.finish(throwing: RemoteFailure.unreachable)
                })
            }
            lock.withLock { tasks += started }
        }

        private func answer(_ status: RecordingStatus?) {
            guard let status else { return }
            let task = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                self?.deliver(.recordingStatus(status))
                guard status.state == .received else { return }
                try? await Task.sleep(for: .seconds(2))
                self?.deliver(.recordingStatus(RecordingStatus(recordingId: status.recordingId, state: .transcribing)))
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled else { return }
                let noteID = mac.makeNote(status.recordingId)
                // The list first, as the Mac's can come first too.
                deliver(.notesState(mac.notesState))
                deliver(.recordingStatus(RecordingStatus(recordingId: status.recordingId, state: .saved, noteId: noteID)))
            }
            lock.withLock { tasks.append(task) }
        }

        private func deliver(_ frame: Frame) {
            guard let line = try? FrameCodec.encode(frame) else { return }
            continuation.yield(line.dropLast())
        }
    }
}
#endif
