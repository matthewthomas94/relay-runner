import AVFoundation
import CoreAudio
import FluidAudio
import XCTest
@testable import relay_runner
@testable import TrueWhisper

/// What the microphone and the camera give for one stretch of recorded speech,
/// in seconds from its start and in steps of 40 ms: numbers and words only.
struct RecordedSpeech: Codable {
    struct Word: Codable { var text: String; var start: Double; var end: Double }
    struct Phrase: Codable { var start: Double; var end: Double; var text: String }

    var words: [Word]
    var loudness: [Float]
    /// Nil where no face was found.
    var movement: [Double?]
    var lips: [Phrase]
    /// The same face with its mouth at rest: its calmest 0.4 s, forth and back.
    var stillMovement: [Double?]
    var stillLips: [Phrase]

    static let step = 0.04

    static func load(_ url: URL) throws -> RecordedSpeech { try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }

    /// `sound` heard while `face` is seen, or nothing where one is nil.
    static func evidence(sound: RecordedSpeech?, face: RecordedSpeech?, still: Bool = false) -> PhraseArbiter.Evidence {
        var evidence = PhraseArbiter.Evidence()
        evidence.minimumLevel = 0.004
        evidence.words = sound?.words.map { .init(text: $0.text, start: $0.start, end: $0.end) } ?? []
        evidence.loudness = (sound?.loudness ?? Array(repeating: 0.0005, count: 1_250)).enumerated().map {
            .init(time: (Double($0.offset) + 0.5) * step, level: $0.element)
        }
        guard let face else { return evidence }
        // The rest is a loop of 12 s; go on with it for as long as the sound lasts.
        let movement = still ? (0..<1_250).map { face.stillMovement[$0 % face.stillMovement.count] } : face.movement
        evidence.mouth = movement.enumerated().map { .init(time: Double($0.offset) * step, movement: $0.element) }
        evidence.lips = (still ? face.stillLips : face.lips).enumerated().map {
            .init(id: $0.offset + 1, start: $0.element.start, end: $0.element.end, text: $0.element.text, isFinal: true)
        }
        return evidence
    }
}

/// How each rule of `PhraseArbiter` does on people talking to a camera. The
/// committed recordings are measurements of two public domain clips, described
/// in spikes/lipread-runtime/ANCHORS.md. `RELAY_BOTH_SPEECH_DIR` names a folder
/// with more of them, which `BothRecordingTests` writes.
final class BothRecordedSpeechTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("fixtures/both-speech")

    private var clips: [(name: String, speech: RecordedSpeech)] = []

    override func setUpWithError() throws {
        let folder = ProcessInfo.processInfo.environment["RELAY_BOTH_SPEECH_DIR"].map { URL(fileURLWithPath: $0) } ?? Self.fixtures
        clips = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .map { ($0.deletingPathExtension().lastPathComponent, try RecordedSpeech.load($0)) }
        XCTAssertGreaterThanOrEqual(clips.count, 2)
    }

    /// The share of `total` in per cent, printed for the record.
    private func report(_ what: String, _ part: Int, of total: Int) -> Double {
        print(String(format: "both-speech: %@: %d of %d (%.0f%%)", what, part, total, 100 * Double(part) / Double(max(total, 1))))
        return Double(part) / Double(max(total, 1))
    }

    private func wordCount(_ text: String) -> Int { text.split(separator: " ").count }

    /// Speech with the speaker in view: the microphone's words, and all of them.
    func testSpeakingComesFromTheMicrophone() {
        var kept = 0, spoken = 0, wrong = 0, phrases = 0
        for (name, speech) in clips {
            let decided = PhraseArbiter.decide(RecordedSpeech.evidence(sound: speech, face: speech))
            let own = decided.filter { $0.source == .microphone }.reduce(0) { $0 + wordCount($1.text) }
            _ = report("\(name): own words kept", own, of: speech.words.count)
            for phrase in decided where phrase.source != .microphone { print("both-speech:   \(name) \(phrase.source) (\(phrase.reason.rawValue)) at \(phrase.start)") }
            kept += own
            spoken += speech.words.count
            phrases += decided.count
            wrong += decided.filter { $0.source == .lips }.count
        }
        XCTAssertGreaterThanOrEqual(report("speaking: words kept", kept, of: spoken), 0.95)
        XCTAssertLessThanOrEqual(report("speaking: phrases taken from the lips", wrong, of: phrases), 0.1)
    }

    func testMouthingComesFromTheLips() {
        for (_, speech) in clips {
            let decided = PhraseArbiter.decide(RecordedSpeech.evidence(sound: nil, face: speech))
            XCTAssertEqual(decided.map(\.text), speech.lips.map(\.text).filter { !$0.isEmpty })
            XCTAssertTrue(decided.allSatisfy { $0.source == .lips && $0.reason == .noSpeech })
        }
    }

    func testSomeoneElseTalkingToAStillMouthIsLeftOut() {
        var used = 0, total = 0
        for (_, face) in clips {
            for (_, sound) in clips {
                total += 1
                if !PhraseArbiter.text(of: PhraseArbiter.decide(RecordedSpeech.evidence(sound: sound, face: face, still: true))).isEmpty { used += 1 }
            }
        }
        XCTAssertEqual(report("still mouth: recordings of speech used", used, of: total), 0)
    }

    func testSpeakingOutOfViewComesFromTheMicrophone() {
        for (_, speech) in clips {
            var evidence = RecordedSpeech.evidence(sound: speech, face: nil)
            for mouth in [[], speech.movement.indices.map { PhraseArbiter.Mouth(time: Double($0) * RecordedSpeech.step, movement: nil) }] {
                evidence.mouth = mouth
                XCTAssertEqual(PhraseArbiter.text(of: PhraseArbiter.decide(evidence)), speech.words.map(\.text).joined(separator: " "))
            }
        }
    }

    /// One person mouths while another talks.
    func testMouthingWhileSomeoneElseTalks() {
        var lips = 0, total = 0
        for (index, (_, face)) in clips.enumerated() {
            for (other, (_, sound)) in clips.enumerated() where other != index {
                let decided = PhraseArbiter.decide(RecordedSpeech.evidence(sound: sound, face: face))
                for phrase in face.lips where !phrase.text.isEmpty {
                    guard let match = decided.first(where: { $0.start == phrase.start }), match.reason != .noSpeech else { continue }
                    total += 1
                    if match.source == .lips { lips += 1 }
                }
            }
        }
        _ = report("mouthing while someone else talks: phrases from the lips", lips, of: total)
        XCTAssertGreaterThan(total, 0)
    }

    /// The lips were misread, but it was the user who spoke.
    func testMisreadLipsWhileSpeaking() {
        var microphone = 0, total = 0
        for (_, speech) in clips {
            var evidence = RecordedSpeech.evidence(sound: speech, face: speech)
            for index in evidence.lips.indices { evidence.lips[index].text = "nothing like it" }
            let decided = PhraseArbiter.decide(evidence).filter { $0.reason == .movementFollowsSound || $0.reason == .movementIgnoresSound }
            total += decided.count
            microphone += decided.filter { $0.source == .microphone }.count
        }
        _ = report("misread while speaking: phrases from the microphone", microphone, of: total)
        XCTAssertGreaterThan(total, 0)
    }

    /// The sound stops, or begins, half way through a phrase while the mouth goes on.
    func testAChangeBetweenSpeakingAndMouthingIsFound() {
        var found = 0, early = 0, total = 0
        for (_, speech) in clips {
            for phrase in RecordedSpeech.evidence(sound: speech, face: speech).lips {
                let half = (phrase.start + phrase.end) / 2
                for mouthsFirst in [false, true] {
                    var evidence = RecordedSpeech.evidence(sound: speech, face: speech)
                    evidence.words.removeAll { ($0.middle < half) == mouthsFirst }
                    for index in evidence.loudness.indices where (evidence.loudness[index].time < half) == mouthsFirst {
                        evidence.loudness[index].level = 0.0005
                    }
                    let spoken = evidence.words.filter { $0.middle >= phrase.start && $0.middle <= phrase.end }
                    guard let first = spoken.first, let last = spoken.last else { continue }
                    total += 1
                    guard let at = PhraseArbiter.change(in: phrase, heardUntil: phrase.end, evidence) else { continue }
                    if abs(at - (mouthsFirst ? first.start : last.end)) < 0.2 { found += 1 } else { early += 1 }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(report("change part way: found where it was", found, of: total), 0.6)
        XCTAssertLessThanOrEqual(report("change part way: found elsewhere", early, of: total), 0.1)
    }

    /// Pauses in speech must not pass for mouthing.
    func testPausesInSpeechDoNotCutPhrases() {
        var cuts = 0, phrases = 0
        for (name, speech) in clips {
            let evidence = RecordedSpeech.evidence(sound: speech, face: speech)
            for phrase in evidence.lips {
                phrases += 1
                if let at = PhraseArbiter.change(in: phrase, heardUntil: phrase.end, evidence) {
                    // The recogniser misses what comes before the first whole sentence of a clip; there the lips are right.
                    guard evidence.words.contains(where: { $0.end <= at }) else { continue }
                    cuts += 1
                    print("both-speech:   \(name) cut at \(at) in \(phrase.start) to \(phrase.end)")
                }
            }
        }
        XCTAssertLessThanOrEqual(report("speaking: phrases cut as if mouthing began", cuts, of: phrases), 0.1)
    }
}

/// Reads frames of a video file as the camera's delegate gets them.
private final class ClipReader {
    let output: AVAssetReaderTrackOutput
    private let reader: AVAssetReader
    private let start: Double

    init(_ url: URL, from start: Double = 0) async throws {
        self.start = start
        let asset = AVURLAsset(url: url)
        reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: .positiveInfinity)
        output = AVAssetReaderTrackOutput(
            track: try await asset.loadTracks(withMediaType: .video)[0],
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
    }

    func next() -> CVPixelBuffer? {
        while let sample = output.copyNextSampleBuffer() {
            // The reader begins at the key frame before the start.
            guard CMSampleBufferGetPresentationTimeStamp(sample).seconds >= start - 0.01 else { continue }
            if let pixels = CMSampleBufferGetImageBuffer(sample) { return pixels }
        }
        return nil
    }

    static func samples(_ url: URL, from start: Double = 0) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)).dropFirst(Int(start * 16_000)))
    }
}

/// Measures the clips, with the real lip-reading service and speech model.
/// Skipped unless `RELAY_BOTH_CLIPS` names a folder with `<name>.mp4` (25 fps)
/// and `<name>.wav` (16 kHz mono), and `RELAY_RUST_BIN_DIR` has `relay-lipread`.
/// `RELAY_BOTH_CLIP` limits it to one.
final class BothRecordingTests: XCTestCase {
    private var folder: URL!
    private var names: [String] = []
    private let environment = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        guard let path = environment["RELAY_BOTH_CLIPS"] else { throw XCTSkip("RELAY_BOTH_CLIPS is not set") }
        folder = URL(fileURLWithPath: path)
        names = try environment["RELAY_BOTH_CLIP"].map { [$0] }
            ?? FileManager.default.contentsOfDirectory(atPath: path).filter { $0.hasSuffix(".mp4") }.map { String($0.dropLast(4)) }.sorted()
    }

    private func client() -> LipReadingClient { LipReadingClient(isModelInstalled: { true }) }

    private func wait(_ what: String, seconds: Double = 60, _ condition: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 200) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Not reached: \(what)")
    }

    private func read(_ frames: [SentenceFrame], with client: LipReadingClient) async throws -> (lips: [RecordedSpeech.Phrase], movement: [Double?]) {
        try client.begin()
        try await wait("the model") { client.reading?.isReady == true }
        var movement = MouthMovement()
        var measured: [Double?] = []
        for frame in frames {
            measured.append(movement.add(frame.anchors, at: frame.time))
            client.send(frame)
        }
        client.finish(formatted: false)
        try await wait("the texts") { client.reading?.outcome != nil }
        let phrases = client.reading?.phrases ?? []
        client.end()
        let start = frames.first?.time ?? 0
        return (phrases.map { .init(start: $0.start - start, end: $0.end - start, text: $0.text) }, measured)
    }

    func testRecord() async throws {
        guard let out = environment["RELAY_BOTH_SPEECH_DIR"] else { throw XCTSkip("RELAY_BOTH_SPEECH_DIR is not set") }
        let manager = try await STTEngine.loadSTTModel(modelName: environment["RELAY_BOTH_STT_MODEL"] ?? "phonon-2") { _ in }
        let client = client()
        defer { client.stop() }
        let began = Date()
        func passed(_ step: String) { print(String(format: "both-recording:   %.0f s ", Date().timeIntervalSince(began)) + step) }
        func rounded(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        for name in names {
            let samples = try ClipReader.samples(folder.appendingPathComponent("\(name).wav"))
            let words = try await STTEngine.transcribeWords(manager, samples)
            passed("\(name) heard")
            var frames: [SentenceFrame] = []
            let processor = SentenceFrameProcessor { frames.append($0) }
            let reader = try await ClipReader(folder.appendingPathComponent("\(name).mp4"))
            var time = 1_000.0
            while let pixels = reader.next() {
                autoreleasepool { processor.process(pixels, time: time) }
                time += RecordedSpeech.step
            }
            passed("\(name) measured")
            let (lips, movement) = try await read(frames, with: client)
            passed("\(name) read")
            // The 0.4 s in which the mouth moved least, played forth and back for 12 s.
            let length = 10
            // Movement looks back over five frames.
            func most(_ first: Int) -> Double { movement[(first + 5)..<first + length].map { $0 ?? 1 }.max()! }
            let first = (0..<frames.count - length).filter { frames[$0..<$0 + length].allSatisfy { $0.anchors != nil } }
                .min { most($0) < most($1) }!
            let loop = Array(first..<first + length) + (first + 1..<first + length - 1).reversed()
            let still = (0..<300).map { index in
                var frame = frames[loop[index % loop.count]]
                frame.time = 2_000 + Double(index) * RecordedSpeech.step
                return frame
            }
            let (stillLips, stillMovement) = try await read(still, with: client)
            print("both-recording: \(name): \(words.count) words, \(lips.count) phrases, "
                + "still moving \(stillMovement.filter { ($0 ?? 0) > PhraseArbiter.Threshold.movement }.count) of 300, still phrases \(stillLips.count)")
            let count = samples.count / 640
            let speech = RecordedSpeech(
                words: words.map { .init(text: $0.text, start: rounded($0.start), end: rounded($0.end)) },
                loudness: (0..<count).map { bin in
                    let level = (samples[bin * 640..<(bin + 1) * 640].reduce(Float(0)) { $0 + $1 * $1 } / 640).squareRoot()
                    return Float(rounded(Double(level)))
                },
                movement: movement.map { $0.map(rounded) },
                lips: lips.map { .init(start: rounded($0.start), end: rounded($0.end), text: $0.text) },
                stillMovement: stillMovement.map { $0.map(rounded) },
                stillLips: stillLips
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(speech).write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).json"))
        }
    }

    // MARK: - The whole capture in real time

    /// Plays a stretch of a clip into the engine as a microphone and a camera.
    private final class Stage: AudioCaptureBackend, @unchecked Sendable {
        var onConfigurationChange: ((String) -> Void)?
        private let lock = NSLock()
        private var handler: (([Float]) -> Void)?

        func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute {
            lock.withLock { handler = sampleHandler }
            return AudioInputRoute(deviceID: 1, sampleRate: 48_000, channelCount: 1)
        }
        func stop() { lock.withLock { handler = nil } }

        final class Camera: SentenceFrameSource, @unchecked Sendable {
            var onFrame: ((SentenceFrame) -> Void)?
            var isRunning = false
            func start() throws { isRunning = true }
            func stop() { isRunning = false }
        }
        var camera = Camera()

        /// Returns when the last sample was played.
        func play(_ samples: [Float], _ video: ClipReader?, seconds: Double) async {
            let start = CACurrentMediaTime()
            let camera = camera
            let processor = SentenceFrameProcessor { camera.onFrame?($0) }
            let frames = Thread {
                for index in 0..<Int(seconds * 25) {
                    let time = start + Double(index) * RecordedSpeech.step
                    let wait = time - CACurrentMediaTime()
                    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    guard camera.isRunning, let pixels = video?.next() else { return }
                    autoreleasepool { processor.process(pixels, time: time) }
                }
            }
            frames.qualityOfService = .userInitiated
            frames.start()
            for (index, first) in stride(from: 0, to: Int(seconds * 16_000), by: 1_600).enumerated() {
                let wait = start + Double(index + 1) * 0.1 - CACurrentMediaTime()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                let chunk = first < samples.count ? Array(samples[first..<min(first + 1_600, samples.count)]) : []
                let padded = chunk + [Float](repeating: 0.0001, count: 1_600 - chunk.count)
                lock.withLock { handler }?(padded)
            }
        }
    }

    private final class Monitor: DefaultAudioInputMonitoring {
        var onDefaultInputChanged: ((AudioObjectID?) -> Void)?
        func start() throws {}
        func stop() {}
    }

    /// What Activity Monitor shows as memory, in MB.
    private func footprint(_ pid: pid_t, highest: Bool = false) -> Double {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Double(highest ? usage.ri_lifetime_max_phys_footprint : usage.ri_phys_footprint) / 1_000_000 : 0
    }

    private var servicePID: pid_t {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", "\(getpid())", "relay-lipread"]
        process.standardOutput = pipe
        try? process.run()
        process.waitUntilExit()
        return pid_t(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Voice, then Both: the time from sending to the text, and memory. Then a
    /// capture that turns to mouthing part way, one that is mouthed, and one
    /// with someone else's voice.
    func testLive() async throws {
        guard environment["RELAY_BOTH_LIVE"] != nil else { throw XCTSkip("RELAY_BOTH_LIVE is not set") }
        let address = try ClipReader.samples(folder.appendingPathComponent("address.wav"))
        let other = try ClipReader.samples(folder.appendingPathComponent("william.wav"))
        func part(_ samples: [Float], _ start: Double, _ seconds: Double) -> [Float] {
            Array(samples[Int(start * 16_000)..<Int((start + seconds) * 16_000)])
        }
        let phrases: [(start: Double, seconds: Double)] = [(22.4, 6.5), (29.2, 4.1), (38.4, 7.6)]
        print(String(format: "both-live: this process before any model: %.0f MB", footprint(getpid())))
        for mode in ["voice", "both"] {
            let stage = Stage()
            var config = SttConfig()
            config.model = environment["RELAY_BOTH_STT_MODEL"] ?? "phonon-2"
            config.activation_key = "f13"
            config.true_whisper = mode == "both"
            config.true_whisper_mode = .both
            var dependencies = STTEngineDependencies.live
            dependencies.makeCapture = { sampleHandler, isRecording in
                AudioCaptureLifecycle(backend: stage, routeMonitor: Monitor(), sampleHandler: sampleHandler, isRecording: isRecording)
            }
            dependencies.makeGesture = {
                CapsLockGesture(activationKey: $0, globalMonitorInstaller: { _, _ in nil },
                                localMonitorInstaller: { _, _ in nil }, monitorRemover: { _ in }, diagnosticLogger: { _ in })
            }
            dependencies.prepareVoiceOutput = {}
            dependencies.writeVoiceOutput = { line in
                if line.contains("True Whisper") || line.contains("Not sent") || line.contains("Nothing") { print("both-live:   \(line)") }
                return true
            }
            dependencies.log = { if $0.contains("Phrase") { print("both-live:   \($0)") } }
            dependencies.makeSentenceFrameSource = {
                stage.camera = Stage.Camera()
                return stage.camera
            }
            dependencies.makeLipReader = { LipReadingClient(isModelInstalled: { true }) }
            let engine = STTEngine(config: config, dependencies: dependencies)
            let sent = NSLock()
            var text = ""
            var time = 0.0
            engine.onTranscriptDelivered = { delivered, _ in sent.withLock { (text, time) = (delivered, CACurrentMediaTime()) } }
            try await engine.start()
            engine.setCaptureAllowed(true)

            func capture(_ name: String, _ samples: [Float], video: Double, seconds: Double) async throws {
                sent.withLock { (text, time) = ("", 0) }
                let reader = try await ClipReader(folder.appendingPathComponent("address.mp4"), from: video)
                engine.toggleRecording()
                try await wait("the capture") { engine.isRecording && !engine.partialTranscription.isEmpty }
                try await wait("the settled capture") { engine.partialTranscription.isEmpty }
                await stage.play(samples, mode == "both" ? reader : nil, seconds: seconds)
                let pressed = CACurrentMediaTime()
                engine.toggleRecording()
                try await wait("the end") { !engine.isRecording }
                let result = sent.withLock { (text, time) }
                print("both-live: \(mode) \(name): " + (result.1 > 0 ? String(format: "%.0f ms: ", (result.1 - pressed) * 1_000) : "nothing sent: ") + result.0)
            }

            // The first capture also loads the lip-reading model.
            try await capture("first, 4.1 s", part(address, 29.2, 4.1), video: 29.2, seconds: 4.1)
            if mode == "both" { try await Task.sleep(for: .seconds(8)) }
            for round in 1...2 {
                for phrase in phrases {
                    try await capture("speaking \(round), \(phrase.seconds) s", part(address, phrase.start, phrase.seconds), video: phrase.start, seconds: phrase.seconds)
                }
            }
            if mode == "both" {
                try await capture("speaking, then mouthing", part(address, 38.4, 4.3), video: 38.4, seconds: 7.6)
                try await capture("mouthing", [], video: 22.4, seconds: 6.5)
                try await capture("mouthing while someone else talks", part(other, 28.4, 6.5), video: 22.4, seconds: 6.5)
                print(String(format: "both-live: service: %.0f MB after the captures, %.0f MB at most",
                             footprint(servicePID), footprint(servicePID, highest: true)))
            }
            print(String(format: "both-live: this process with %@: %.0f MB, %.0f MB at most", mode,
                         footprint(getpid()), footprint(getpid(), highest: true)))
            engine.stop()
        }
    }
}
