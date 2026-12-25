// Records the lip-calibration sentences in Terminal (RR-664). A test tool for trying
// calibration before the app has a screen for it, not part of the app. scripts/lipread/calibrate
// builds it together with Sources/TrueWhisper and runs it:
//
//     calibrate-recorder <relay-lipread> [<clips.json>]
//
// With a clips file it takes the sentences and their videos from there instead of the camera:
// a JSON array of {"text", "test", "video"}, each video with a still mouth before and after.
import AVFoundation
import Foundation

struct Sentence: Decodable {
    var text: String
    var test: Bool
    var video: String?

    /// As relay-lipread stores it.
    var plain: String {
        let kept = text.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "'" ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}

func fail(_ message: String) -> Never {
    restoreTerminal()
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

// MARK: - The terminal

var savedTerminal: termios?

/// Has single keys arrive without Return.
func readSingleKeys() {
    var settings = termios()
    guard tcgetattr(STDIN_FILENO, &settings) == 0 else { return }
    savedTerminal = settings
    settings.c_lflag &= ~tcflag_t(ICANON | ECHO)
    tcsetattr(STDIN_FILENO, TCSANOW, &settings)
}

func restoreTerminal() {
    if var saved = savedTerminal { tcsetattr(STDIN_FILENO, TCSANOW, &saved) }
    savedTerminal = nil
}

/// Shows a line that the next one replaces. Not shown when the output goes to a file.
func note(_ text: String) {
    guard isatty(STDOUT_FILENO) == 1 else { return }
    print("\r\u{1B}[K   \(text)", terminator: "")
    fflush(stdout)
}

func say(_ text: String) {
    if isatty(STDOUT_FILENO) == 1 { print("\r\u{1B}[K", terminator: "") }
    print(text)
    fflush(stdout)
}

// MARK: - relay-lipread record

/// The recording service, its one connection, and its events on the main queue.
final class Recorder {
    private let process = Process()
    private let handle: FileHandle
    private let writing = NSLock()

    init(program: String, onEvent: @escaping ([String: Any]) -> Void) {
        // Short: a Unix socket path holds at most 104 bytes.
        let path = "/tmp/relay-lipread-calibrate-\(getpid()).sock"
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["record", "--socket", path]
        do { try process.run() } catch { fail("\(program) could not be started: \(error.localizedDescription)") }
        var connection: Int32 = -1
        while connection < 0 {
            guard process.isRunning else { fail("The recording service ended.") }
            connection = Self.connect(path)
            if connection < 0 { usleep(20_000) }
        }
        handle = FileHandle(fileDescriptor: connection, closeOnDealloc: true)
        let reading = handle
        Thread.detachNewThread {
            var pending = Data()
            while true {
                let data = reading.availableData
                if data.isEmpty { break }
                pending.append(data)
                while let end = pending.firstIndex(of: 10) {
                    let line = pending[pending.startIndex..<end]
                    if let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                        DispatchQueue.main.async { onEvent(event) }
                    }
                    pending.removeSubrange(pending.startIndex...end)
                }
            }
            DispatchQueue.main.async { onEvent(["event": "closed"]) }
        }
    }

    private static func connect(_ path: String) -> Int32 {
        let connection = socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(connection, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 { return connection }
        close(connection)
        return -1
    }

    private func send(type: UInt8, _ payload: Data) {
        var message = Data()
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { message.append(contentsOf: $0) }
        message.append(type)
        message.append(payload)
        writing.lock()
        defer { writing.unlock() }
        // A closed connection is reported by the reading side.
        try? handle.write(contentsOf: message)
    }

    func request(_ request: [String: Any]) {
        send(type: 0, (try? JSONSerialization.data(withJSONObject: request)) ?? Data())
    }

    func frame(_ frame: SentenceFrame) {
        var payload = Data()
        func append<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
        }
        append(UInt64(max(0, frame.time * 1_000_000)))
        append(UInt32(frame.width))
        append(UInt32(frame.height))
        append(UInt32(frame.anchors == nil ? 0 : 1))
        var face = [Double](repeating: 0, count: 11)
        if let anchors = frame.anchors {
            face = [anchors.rightEye, anchors.leftEye, anchors.noseBase, anchors.mouth].flatMap { [$0.x, $0.y] }
            face += [anchors.lipOpening, anchors.mouthWidth, anchors.eyeDistance]
        }
        for value in face { append(Float(value).bitPattern) }
        payload.append(frame.luma)
        send(type: 1, payload)
    }

    /// Ends the service and waits for it.
    func stop() {
        request(["op": "shutdown"])
        process.waitUntilExit()
    }
}

// MARK: - The session

final class Session {
    private let sentences: [Sentence]
    private let usesClips: Bool
    private var recorder: Recorder!
    private var camera: SentenceCaptureSession?
    /// The sentences still to record, the current one first.
    private var remaining: [Int] = []
    /// Those kept since the start and the numbers of their takes, newest last.
    private var kept: [(sentence: Int, take: Int)] = []
    private var asked = 0
    /// Whether the sentence shown was asked for and not answered yet.
    private var isWaiting = false
    private var refused = 0
    /// The clips follow one another on one clock.
    private var clock = 0.0

    private static let reasons = [
        "no_face": "I cannot see your face. Sit in front of the camera.",
        "face_lost": "I lost your face on the way. Stay in view and mouth it again.",
        "hardly_moved": "Your mouth hardly moved. Mouth it as if someone had to read your lips.",
        "too_short": "That was too short for the whole sentence. Mouth it again in one go.",
        "too_long": "That was much longer than the sentence. Mouth only what is shown.",
        "too_dark": "It is too dark. Put some light on your face.",
    ]

    init(program: String, sentences: [Sentence], usesClips: Bool) {
        self.sentences = sentences
        self.usesClips = usesClips
        recorder = Recorder(program: program) { [unowned self] event in handle(event) }
    }

    private func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "ready":
            let takes = event["takes"] as? [[String: Any]] ?? []
            let recorded = Set(takes.compactMap { $0["text"] as? String })
            remaining = sentences.indices.filter { !recorded.contains(sentences[$0].plain) }
            begin()
        case "face" where isWaiting && !usesClips:
            let found = event["found"] as? Bool == true, active = event["active"] as? Bool == true
            note(active ? "Reading your lips…" : found ? "I see you. Mouth the sentence without a sound." : "No face in view.")
        case "take" where event["id"] as? Int == asked && isWaiting:
            let isUsable = event["usable"] as? Bool == true
            if isUsable {
                say("   Kept.")
                kept.append((remaining.removeFirst(), event["take"] as? Int ?? 0))
            } else {
                refused += 1
                let reason = event["reason"] as? String ?? ""
                say("   " + (Self.reasons[reason] ?? reason))
            }
            if usesClips {
                // The next one is shown when this clip is over. It will not get better.
                isWaiting = false
                if !isUsable { remaining.removeFirst() }
            } else if isUsable {
                show()
            }
        case "discarded":
            // Another number is a take that was kept just as the key was pressed.
            if let last = kept.last, event["take"] as? Int == last.take {
                kept.removeLast()
                remaining.insert(last.sentence, at: 0)
            }
            show()
        case "error":
            fail("The recording service failed: \(event["message"] as? String ?? "")")
        case "closed":
            fail("The recording service ended.")
        default:
            break
        }
    }

    private func begin() {
        if remaining.isEmpty {
            say("All \(sentences.count) sentences are recorded.")
            return finish()
        }
        if remaining.count < sentences.count {
            say("\(sentences.count - remaining.count) of \(sentences.count) sentences are already recorded; going on with the others.")
        }
        guard !usesClips else { return show() }
        say("""
        Mouth each sentence as you would to be read: whole words, without a sound, facing the camera.
        It moves on by itself about a second after you finish. Read the sentence first, then begin.
        r: record the last sentence again    q: stop; the next start goes on from there
        """)
        let camera = SentenceCaptureSession()
        camera.onFrame = { [recorder] in recorder!.frame($0) }
        do { try camera.start() } catch { fail("The camera could not be opened: \(error)") }
        self.camera = camera
        show()
    }

    private func show() {
        guard let next = remaining.first else {
            say("\nAll \(sentences.count) sentences are recorded.")
            return finish()
        }
        let sentence = sentences[next]
        say("\n\(sentences.count - remaining.count + 1) of \(sentences.count)   \(sentence.text)")
        asked += 1
        isWaiting = true
        recorder.request(["op": "sentence", "id": asked, "text": sentence.text, "test": sentence.test])
        if usesClips { play(sentence.video ?? "") }
    }

    /// Sends a clip's frames, waits a little for the answer, and goes on.
    private func play(_ video: String) {
        let start = clock
        Task { @MainActor in
            do {
                clock = 10 + (try await Self.frames(of: video, from: start) { [recorder] in recorder!.frame($0) })
                for _ in 0..<40 where isWaiting { try await Task.sleep(nanoseconds: 50_000_000) }
            } catch {
                fail("\(video): \(error.localizedDescription)")
            }
            if isWaiting {
                say("   Nothing was found in \(video).")
                refused += 1
                remaining.removeFirst()
            }
            show()
        }
    }

    private static func frames(of video: String, from start: Double, send: @escaping (SentenceFrame) -> Void) async throws -> Double {
        let asset = AVURLAsset(url: URL(fileURLWithPath: video))
        let reader = try AVAssetReader(asset: asset)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let format = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: format)
        reader.add(output)
        reader.startReading()
        let processor = SentenceFrameProcessor(onFrame: send)
        var time = start
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            time = start + CMSampleBufferGetPresentationTimeStamp(sample).seconds
            processor.process(pixels, time: time)
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return time
    }

    /// Records the last sentence again.
    func redo() {
        guard !kept.isEmpty else { return note("There is nothing to record again since you started.") }
        isWaiting = false
        recorder.request(["op": "discard"])
    }

    func finish() {
        isWaiting = false
        camera?.stop()
        recorder.stop()
        restoreTerminal()
        if refused > 0 { say("\(refused) \(refused == 1 ? "take was" : "takes were") of no use.") }
        say("Kept \(kept.count) since the start.")
        exit(0)
    }
}

// MARK: - Start

@main
enum Calibrate {
    static var session: Session!

    static func main() async {
        let arguments = CommandLine.arguments
        guard (2...3).contains(arguments.count) else { fail("usage: calibrate-recorder <relay-lipread> [<clips.json>]") }
        let clips = arguments.count == 3 ? arguments[2] : nil
        let list: Data
        if let clips {
            guard let data = FileManager.default.contents(atPath: clips) else { fail("\(clips) cannot be read.") }
            list = data
        } else {
            list = sentences(from: arguments[1])
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                fail("""
                Terminal may not use the camera. Allow it in System Settings > Privacy & Security > Camera,
                then start again. Run this in the Terminal app, not in an agent's session.
                """)
            }
        }
        guard let sentences = try? JSONDecoder().decode([Sentence].self, from: list) else { fail("The sentences cannot be read.") }
        if clips == nil {
            readSingleKeys()
            watchKeys()
        }
        await MainActor.run {
            session = Session(program: arguments[1], sentences: sentences, usesClips: clips != nil)
        }
        // The terminal gets its settings back also after Control-C.
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        interrupt.setEventHandler { session.finish() }
        interrupt.resume()
        while true { try? await Task.sleep(nanoseconds: 1_000_000_000_000) }
    }

    private static func sentences(from program: String) -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["sentences"]
        process.standardOutput = output
        do { try process.run() } catch { fail("\(program) could not be started: \(error.localizedDescription)") }
        return output.fileHandleForReading.readDataToEndOfFile()
    }

    private static func watchKeys() {
        Thread.detachNewThread {
            var key: UInt8 = 0
            while read(STDIN_FILENO, &key, 1) == 1 {
                switch key {
                case UInt8(ascii: "r"): DispatchQueue.main.async { session?.redo() }
                case UInt8(ascii: "q"): DispatchQueue.main.async { session?.finish() }
                default: break
                }
            }
        }
    }
}
