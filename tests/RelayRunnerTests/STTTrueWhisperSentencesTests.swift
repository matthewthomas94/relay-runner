import CoreAudio
import FluidAudio
import XCTest
@testable import relay_runner
@testable import TrueWhisper

/// Drives the real capture loop with True Whisper's sentences mode: injected
/// frames stand in for the camera, and a stand-in service (or the real one in
/// its test mode) for the model. A fake audio backend proves the microphone
/// never opens.
final class STTTrueWhisperSentencesTests: XCTestCase {
    private final class Backend: AudioCaptureBackend {
        var onConfigurationChange: ((String) -> Void)?
        private let lock = NSLock()
        private var _starts = 0
        var starts: Int { lock.withLock { _starts } }

        func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute {
            lock.withLock { _starts += 1 }
            return AudioInputRoute(deviceID: 1, sampleRate: 48_000, channelCount: 1)
        }

        func stop() {}
    }

    private final class Monitor: DefaultAudioInputMonitoring {
        var onDefaultInputChanged: ((AudioObjectID?) -> Void)?
        func start() throws {}
        func stop() {}
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _lines: [String] = []
        var lines: [String] { lock.withLock { _lines } }
        func append(_ line: String) { lock.withLock { _lines.append(line) } }
    }

    /// Plays its frames when it starts, then waits like a camera on a still scene.
    private final class ReplaySource: SentenceFrameSource, @unchecked Sendable {
        var onFrame: ((SentenceFrame) -> Void)?
        private let lock = NSLock()
        private var _isRunning = false
        var isRunning: Bool { lock.withLock { _isRunning } }
        private let frames: [SentenceFrame]
        private let error: Error?
        /// Frames are sent once this is true.
        private let isOpen: () -> Bool

        init(frames: [SentenceFrame], error: Error? = nil, isOpen: @escaping () -> Bool = { true }) {
            self.frames = frames
            self.error = error
            self.isOpen = isOpen
        }

        func start() throws {
            if let error { throw error }
            lock.withLock { _isRunning = true }
            let send = onFrame
            DispatchQueue.global().async { [self] in
                while isRunning, !isOpen() { usleep(5_000) }
                for frame in frames where isRunning { send?(frame) }
            }
        }

        func stop() { lock.withLock { _isRunning = false } }
    }

    /// Answers requests as `answer` says, on a queue of its own.
    private final class StandInService: LipReadingTransport, @unchecked Sendable {
        var onEvent: (([String: Any]) -> Void)?
        var onClose: (() -> Void)?
        var startError: Error?
        var answer: (StandInService, [String: Any]) -> Void = { _, _ in }
        private let queue = DispatchQueue(label: "stand-in-service")
        private let lock = NSLock()
        private var _requests: [[String: Any]] = []
        private var _frames: [SentenceFrame] = []
        private var _isRunning = false
        var ops: [String] { lock.withLock { _requests.compactMap { $0["op"] as? String } } }
        var frames: [SentenceFrame] { lock.withLock { _frames } }
        var isRunning: Bool { lock.withLock { _isRunning } }

        func start() throws {
            if let startError { throw startError }
            lock.withLock { _isRunning = true }
        }

        func send(request: [String: Any]) {
            lock.withLock { _requests.append(request) }
            queue.async { [self] in
                if request["op"] as? String == "reset" { onEvent?(["event": "reset", "id": 0]) }
                answer(self, request)
            }
        }

        func send(frame: SentenceFrame) { lock.withLock { _frames.append(frame) } }
        func stop() { lock.withLock { _isRunning = false } }

        func emit(_ name: String, id: Int = 0, _ fields: [String: Any] = [:]) {
            queue.async { [self] in onEvent?(fields.merging(["event": name, "id": id]) { $1 }) }
        }

        func die() {
            lock.withLock { _isRunning = false }
            queue.async { [self] in onClose?() }
        }
    }

    private var backend: Backend!
    private var output: Lines!
    private var gesture: CapsLockGesture!
    private var sources: [ReplaySource] = []
    private var services: [StandInService] = []
    private var modelLoads = 0
    private var engines: [STTEngine] = []
    private var delivered: Lines!
    private var keyMonitor: ((NSEvent) -> NSEvent?)?

    override func setUp() {
        super.setUp()
        backend = Backend()
        output = Lines()
        delivered = Lines()
        sources = []
        services = []
        modelLoads = 0
    }

    override func tearDown() {
        engines.forEach { $0.stop() }
        engines = []
        gesture = nil
        keyMonitor = nil
        super.tearDown()
    }

    private static let face: FaceAnchors = {
        // Any complete set of landmarks; the values are set below.
        let points = { (count: Int, x: Double) in (0..<count).map { CGPoint(x: x + Double($0), y: 0) } }
        var face = FaceAnchors(imageLeftEye: points(6, 0), imageRightEye: points(6, 50), nose: points(8, 20),
                               outerLips: points(14, 20), innerLips: points(6, 20))!
        face.rightEye = CGPoint(x: 102.074, y: 94.272)
        face.leftEye = CGPoint(x: 156.361, y: 93.578)
        face.noseBase = CGPoint(x: 129.004, y: 135.903)
        face.mouth = CGPoint(x: 129.313, y: 157.823)
        face.lipOpening = 4
        face.mouthWidth = 50
        face.eyeDistance = 100
        return face
    }()

    private static func frame(_ index: Int, opening: Double? = 4) -> SentenceFrame {
        var anchors = opening == nil ? nil : face
        anchors?.lipOpening = opening ?? 0
        return SentenceFrame(time: 100 + Double(index) / 30, width: 256, height: 256,
                             luma: Data(repeating: 200, count: 256 * 256), anchors: anchors)
    }

    /// Two phrases, previews first, and punctuation as the service would add it.
    private static func reading(formatted: String? = "Open the door. Then close it.") -> (StandInService, [String: Any]) -> Void {
        { service, request in
            switch request["op"] as? String {
            case "finish_now":
                // Finals may come out of order.
                service.emit("final", id: 2, ["text": "then close it"])
                service.emit("final", id: 1, ["text": "open the door"])
                service.emit("boundary", id: 2, ["op": "finish_now"])
            case "format":
                XCTAssertEqual(request["text"] as? String, "open the door then close it")
                if let formatted { service.emit("formatted", id: request["id"] as! Int, ["text": formatted]) }
            default: break
            }
        }
    }

    private func makeEngine(
        mode: SttConfig.TrueWhisperMode = .sentences,
        frames: [SentenceFrame] = [frame(0)],
        cameraError: Error? = nil,
        cameraOpens: @escaping () -> Bool = { true },
        modelInstalled: Bool = true,
        startError: Error? = nil,
        keepAlive: TimeInterval = 300,
        makeTransport: (() -> LipReadingTransport)? = nil,
        answer: @escaping (StandInService, [String: Any]) -> Void = reading()
    ) async throws -> STTEngine {
        let backend = backend!, output = output!, delivered = delivered!
        var config = SttConfig()
        config.activation_key = "f13"
        config.true_whisper = true
        config.true_whisper_mode = mode
        var dependencies = STTEngineDependencies(
            loadModel: { [weak self] _, _ in
                self?.modelLoads += 1
                return AsrManager()
            },
            transcribe: { _, _ in "" },
            makeCapture: { sampleHandler, isRecording in
                AudioCaptureLifecycle(backend: backend, routeMonitor: Monitor(), recoveryDelay: 60,
                                      sampleHandler: sampleHandler, isRecording: isRecording)
            },
            makeGesture: { [weak self] key in
                self?.keyMonitor = nil
                let gesture = CapsLockGesture(
                    activationKey: key,
                    globalMonitorInstaller: { _, _ in nil },
                    localMonitorInstaller: { _, handler in
                        // The first is the modifier monitor; the custom key's follows.
                        if self?.keyMonitor == nil { self?.keyMonitor = handler }
                        return NSObject()
                    },
                    monitorRemover: { _ in },
                    diagnosticLogger: { _ in }
                )
                self?.gesture = gesture
                return gesture
            },
            prepareVoiceOutput: {},
            writeVoiceOutput: { output.append($0); return true }
        )
        dependencies.loadTrueWhisperTemplates = { TrueWhisperFixtures.templates(perLabel: 3) }
        dependencies.log = { _ in }
        dependencies.makeSentenceFrameSource = { [weak self] in
            let source = ReplaySource(frames: frames, error: cameraError, isOpen: cameraOpens)
            self?.sources.append(source)
            return source
        }
        dependencies.makeLipReader = { [weak self] in
            LipReadingClient(isModelInstalled: { modelInstalled }, keepAlive: keepAlive, makeTransport: makeTransport ?? {
                let service = StandInService()
                service.startError = startError
                service.answer = answer
                self?.services.append(service)
                return service
            })
        }
        let engine = STTEngine(config: config, dependencies: dependencies)
        engine.onTranscriptDelivered = { text, _ in delivered.append(text) }
        engines.append(engine)
        try await engine.start()
        engine.setCaptureAllowed(true)
        return engine
    }

    private func waitUntil(
        _ what: String, seconds: Double = 5, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<Int(seconds * 100) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached: \(what)", file: file, line: line)
    }

    private func press(_ engine: STTEngine, line: UInt = #line) async throws {
        let serial = engine.recordingStartedSerial
        engine.toggleRecording()
        try await waitUntil("recording", { engine.recordingStartedSerial == serial + 1 && gesture.isRecording }, line: line)
    }

    /// Presses, has the service report a loaded model, and sends.
    private func captureAndSend(_ engine: STTEngine, line: UInt = #line) async throws {
        try await press(engine, line: line)
        services.last?.emit("ready")
        engine.toggleRecording()
        try await waitUntil("the capture's end", { !engine.isRecording }, line: line)
    }

    private var texts: [String] { output.lines.filter { !$0.hasPrefix("__") } }

    private func assertMicrophoneStayedOff(line: UInt = #line) {
        XCTAssertEqual(backend.starts, 0, "the microphone must never open", line: line)
        XCTAssertEqual(modelLoads, 0, "the speech model must never load", line: line)
        XCTAssertFalse(sources.contains(where: \.isRunning), "the camera is off after a capture", line: line)
    }

    /// Through the gesture's key monitor, as real presses arrive.
    private func doubleTapControl() {
        for flags in [NSEvent.ModifierFlags.control, [], .control, []] {
            _ = keyMonitor?(NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!)
        }
    }

    // MARK: - Reading

    func testPreviewsShowAndSendDeliversTheFormattedFinalsOnce() async throws {
        let engine = try await makeEngine(frames: (0..<5).map { Self.frame($0) })
        XCTAssertTrue(engine.usesTrueWhisper)
        XCTAssertEqual(engine.voiceInput, .trueWhisper)
        try await press(engine)
        XCTAssertEqual(engine.partialTranscription, "Preparing\u{2026}")
        XCTAssertTrue(sources[0].isRunning)

        let service = services[0]
        service.emit("ready")
        try await waitUntil("no more Preparing") { engine.partialTranscription.isEmpty }
        service.emit("partial", id: 1, ["text": "open the"])
        try await waitUntil("the first preview") { engine.partialTranscription == "open the" }
        service.emit("partial", id: 1, ["text": "open the door"])
        service.emit("partial", id: 2, ["text": "then"])
        try await waitUntil("both phrases") { engine.partialTranscription == "open the door then" }
        XCTAssertEqual(texts, [])
        XCTAssertEqual(service.frames.count, 5)

        engine.toggleRecording()
        try await waitUntil("the text") { engine.deliveredTranscriptSerial == 1 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(texts, ["Open the door. Then close it."])
        XCTAssertEqual(delivered.lines, ["Open the door. Then close it."])
        XCTAssertFalse(engine.isRecording)
        XCTAssertEqual(engine.partialTranscription, "")
        XCTAssertEqual(service.ops, ["warm_punctuation", "reset", "finish_now", "format"])
        assertMicrophoneStayedOff()
    }

    func testMissingFormatAnswerDeliversTheUnformattedText() async throws {
        let engine = try await makeEngine(answer: Self.reading(formatted: nil))
        try await captureAndSend(engine)
        XCTAssertEqual(texts, ["open the door then close it"])
        assertMicrophoneStayedOff()
    }

    func testLateFormatAnswerIsIgnored() async throws {
        let engine = try await makeEngine { service, request in
            Self.reading(formatted: nil)(service, request)
            guard request["op"] as? String == "format" else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
                service.emit("formatted", id: request["id"] as! Int, ["text": "Late."])
            }
        }
        try await captureAndSend(engine)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(texts, ["open the door then close it"])
        XCTAssertEqual(engine.deliveredTranscriptSerial, 1)
    }

    func testTextSentWhileTheModelLoadsIsDeliveredOnceItIsReady() async throws {
        let engine = try await makeEngine(answer: { _, _ in })
        try await press(engine)
        engine.toggleRecording()
        try await waitUntil("the request") { services[0].ops.contains("finish_now") }
        XCTAssertFalse(sources[0].isRunning, "the camera goes off on send, not when the text is there")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(engine.isRecording)
        XCTAssertEqual(engine.partialTranscription, "Preparing\u{2026}")
        services[0].emit("ready")
        services[0].answer = Self.reading()
        services[0].answer(services[0], ["op": "finish_now"])
        try await waitUntil("the text") { engine.deliveredTranscriptSerial == 1 }
    }

    func testNothingReadSendsNothingAndSaysSo() async throws {
        // No face in any frame, so the service finds no phrase.
        let engine = try await makeEngine(frames: (0..<5).map { Self.frame($0, opening: nil) }) { service, request in
            if request["op"] as? String == "finish_now" { service.emit("boundary", ["op": "finish_now"]) }
        }
        try await captureAndSend(engine)
        XCTAssertEqual(services[0].frames.count, 5, "frames without a face are sent too")
        XCTAssertTrue(services[0].frames.allSatisfy { $0.anchors == nil })
        XCTAssertEqual(texts, [])
        XCTAssertEqual(engine.statusMessage, "True Whisper: nothing read")
        XCTAssertTrue(output.lines.contains("__STATUS__:True Whisper: nothing read"))
        XCTAssertFalse(services[0].ops.contains("format"))
        assertMicrophoneStayedOff()
    }

    func testTheTutorialConsumesTheTextLocally() async throws {
        let engine = try await makeEngine()
        engine.tutorialActive = true
        try await captureAndSend(engine)
        XCTAssertEqual(engine.tutorialTranscriptSerial, 1)
        XCTAssertEqual(engine.deliveredTranscriptSerial, 0)
        XCTAssertEqual(texts, [])
    }

    // MARK: - Cancelling

    func testCancelDeliversNothingAndResetsTheService() async throws {
        let engine = try await makeEngine()
        try await press(engine)
        services[0].emit("partial", id: 1, ["text": "open the"])
        doubleTapControl()
        try await waitUntil("the reset") { services[0].ops.filter { $0 == "reset" }.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(texts, [])
        XCTAssertFalse(engine.isRecording)
        XCTAssertTrue(engine.takeCancellation())
        XCTAssertTrue(output.lines.contains("__CANCEL__"))
        XCTAssertFalse(services[0].ops.contains("finish_now"))
        XCTAssertTrue(services[0].isRunning)
        assertMicrophoneStayedOff()

        // What the service still says about the old capture is not in the next one.
        try await captureAndSend(engine)
        XCTAssertEqual(texts, ["Open the door. Then close it."])
        XCTAssertEqual(services.count, 1)
    }

    func testCancelAfterSendWhileTheServiceStillReadsDeliversNothing() async throws {
        let engine = try await makeEngine(answer: { _, _ in })
        try await press(engine)
        engine.toggleRecording()
        try await waitUntil("the request") { services[0].ops.contains("finish_now") }
        doubleTapControl()
        try await waitUntil("the capture's end") { !engine.isRecording }
        Self.reading()(services[0], ["op": "finish_now"])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(texts, [])
        XCTAssertTrue(output.lines.contains("__CANCEL__"))
        XCTAssertEqual(services[0].ops.last, "reset")
    }

    /// AppState drops a recording this way when no session can take it.
    func testCancellingFromOutsideTheLoopDeliversNothing() async throws {
        let engine = try await makeEngine()
        try await press(engine)
        engine.cancelRecording()
        try await waitUntil("the camera") { !sources[0].isRunning }
        try await waitUntil("the reset") { services[0].ops.last == "reset" && services[0].ops.count == 3 }
        XCTAssertEqual(texts, [])
        XCTAssertFalse(engine.isRecording)
    }

    // MARK: - Failures

    private func assertFailure(_ engine: STTEngine, _ message: String, line: UInt = #line) async throws {
        try await waitUntil("the status", { output.lines.contains("__STATUS__:True Whisper: \(message)") }, line: line)
        XCTAssertEqual(engine.statusMessage, "True Whisper: \(message)", line: line)
        XCTAssertFalse(engine.isRecording, line: line)
        XCTAssertEqual(texts, [], line: line)
        assertMicrophoneStayedOff(line: line)
    }

    func testMissingModelMissingBinaryAndNoCameraEndWithAStatus() async throws {
        var engine = try await makeEngine(modelInstalled: false)
        engine.toggleRecording()
        try await assertFailure(engine, "the lip-reading model is not installed")
        XCTAssertTrue(services.isEmpty)

        engine = try await makeEngine(startError: LipReadingProcess.MissingBinary())
        engine.toggleRecording()
        try await assertFailure(engine, "the lip-reading service is missing. Reinstall Relay Runner")

        engine = try await makeEngine(cameraError: LipCaptureError.notAuthorized)
        engine.toggleRecording()
        try await assertFailure(engine, "camera unavailable")
    }

    func testServiceErrorsAndDeathEndTheCaptureAndTheNextOneStartsAgain() async throws {
        let engine = try await makeEngine()
        try await press(engine)
        services[0].emit("error", ["code": "model_unavailable", "message": "encoder.safetensors"])
        try await assertFailure(engine, "the lip-reading model could not be loaded")
        XCTAssertFalse(services[0].isRunning)

        try await press(engine)
        XCTAssertEqual(services.count, 2)
        services[1].die()
        try await assertFailure(engine, "lip reading failed. Try again")

        try await press(engine)
        XCTAssertEqual(services.count, 3)
        services[2].emit("error", id: 1, ["code": "decode_failed"])
        try await waitUntil("the capture's end") { !engine.isRecording }
        XCTAssertTrue(services[2].isRunning, "the service goes on after an error about one phrase")
        XCTAssertEqual(texts, [])

        try await captureAndSend(engine)
        XCTAssertEqual(services.count, 3)
        XCTAssertEqual(texts, ["Open the door. Then close it."])
        assertMicrophoneStayedOff()
    }

    // MARK: - Lifecycle

    func testServiceStartsOnFirstUseIsReusedAndStopsWhenIdle() async throws {
        let engine = try await makeEngine(keepAlive: 0.8)
        XCTAssertTrue(services.isEmpty, "nothing runs before the first capture")
        try await captureAndSend(engine)
        try await captureAndSend(engine)
        XCTAssertEqual(services.count, 1)
        XCTAssertEqual(engine.deliveredTranscriptSerial, 2)
        try await waitUntil("the idle stop") { !services[0].isRunning }
        try await captureAndSend(engine)
        XCTAssertEqual(services.count, 2)
    }

    func testEndingTheSessionStopsTheServiceAndTheCamera() async throws {
        let engine = try await makeEngine()
        try await press(engine)
        engine.setCaptureAllowed(false)
        XCTAssertFalse(services[0].isRunning)
        try await waitUntil("the camera") { !sources[0].isRunning }
        XCTAssertEqual(texts, [])
    }

    /// RR-659: Remove in Settings, also during a capture.
    func testRemovingTheModelStopsTheServiceAndTheCapture() async throws {
        let engine = try await makeEngine()
        try await press(engine)
        engine.stopLipReading()
        XCTAssertFalse(services[0].isRunning)
        try await waitUntil("the capture's end") { !engine.isRecording && !sources[0].isRunning }
        XCTAssertEqual(texts, [])
    }

    func testSwitchingToCommandsStopsTheService() async throws {
        var sentences = SttConfig()
        sentences.true_whisper = true
        sentences.true_whisper_mode = .sentences
        var commands = sentences
        commands.true_whisper_mode = .commands
        XCTAssertTrue(AppState.sttSettingsRequireRestart(old: sentences, new: commands))

        let engine = try await makeEngine()
        try await captureAndSend(engine)
        XCTAssertTrue(services[0].isRunning)
        // What the restart does with the old engine and the new settings.
        engine.stop()
        XCTAssertFalse(services[0].isRunning)
        let next = try await makeEngine(mode: .commands)
        XCTAssertTrue(next.usesTrueWhisper)
        XCTAssertEqual(services.count, 1)
    }

    // MARK: - The real service

    func testFrameMessageFollowsTheProtocol() {
        let header = LipReadingWire.frameHeader(Self.frame(0, opening: 12))
        func u32(_ offset: Int) -> UInt32 {
            header.dropFirst(offset).prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
        }
        XCTAssertEqual(header.count, 5 + 64)
        XCTAssertEqual(u32(0), 64 + 256 * 256)
        XCTAssertEqual(header[4], 1)
        XCTAssertEqual(u32(5), 100_000_000)
        XCTAssertEqual([u32(13), u32(17), u32(21)], [256, 256, 1])
        let face = (0..<11).map { Float(bitPattern: u32(25 + 4 * $0)) }
        XCTAssertEqual(face, [102.074, 94.272, 156.361, 93.578, 129.004, 135.903, 129.313, 157.823, 12, 50, 100])
        XCTAssertEqual(LipReadingWire.request(["op": "reset"]), Data([14, 0, 0, 0, 0]) + Data(#"{"op":"reset"}"#.utf8))
    }

    func testBinaryIsTheBundledOneElseTheDevelopmentFolders() {
        let environment = ["RELAY_RUST_BIN_DIR": "/rust"]
        func found(_ executables: Set<String>) -> String? {
            LipReadingProcess.binaryURL(bundled: "/app/relay-lipread", environment: environment, isExecutable: executables.contains)?.path
        }
        XCTAssertEqual(found(["/app/relay-lipread", "/rust/relay-lipread"]), "/app/relay-lipread")
        XCTAssertEqual(found(["/rust/relay-lipread"]), "/rust/relay-lipread")
        XCTAssertNil(found([]))
    }

    /// Frames through the real `relay-lipread serve`, its socket and back, with
    /// the model replaced by the service's own test mode.
    func testEndToEndWithTheRealServiceInTestMode() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = ProcessInfo.processInfo.environment["RELAY_RUST_BIN_DIR"] ?? root.appendingPathComponent("rust/target/debug").path
        let binary = URL(fileURLWithPath: folder).appendingPathComponent("relay-lipread")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw XCTSkip("relay-lipread is not built in \(folder)")
        }
        var environment = ProcessInfo.processInfo.environment
        environment["RELAY_LIPREAD_TEST_MODE"] = "1"
        // A still mouth, a phrase, the pause that ends it, and a phrase cut off by the send.
        let openings = Array(repeating: 4.0, count: 18) + (0..<30).map { $0 % 4 < 2 ? 12.0 : 4.0 }
            + Array(repeating: 4.0, count: 39) + (0..<30).map { $0 % 4 < 2 ? 12.0 : 4.0 }
        let frames = openings.enumerated().map { Self.frame($0.offset, opening: $0.element) }

        weak var client: STTEngine?
        let engine = try await makeEngine(
            frames: frames,
            // Frames sent before the connection is up are dropped.
            cameraOpens: { client.map { $0.isRecording && $0.partialTranscription.isEmpty } ?? false },
            makeTransport: { LipReadingProcess(binary: binary, environment: environment) }
        )
        client = engine
        try await press(engine)
        try await waitUntil("a preview of both phrases", seconds: 20) {
            engine.partialTranscription.components(separatedBy: "frames").count == 3
        }
        engine.toggleRecording()
        try await waitUntil("the text", seconds: 20) { engine.deliveredTranscriptSerial == 1 }

        let text = try XCTUnwrap(texts.first)
        XCTAssertEqual(texts.count, 1)
        XCTAssertNotNil(text.range(
            of: #"^load 1 text frames \d+ lip \d+ face \d+ beam 10 frames \d+ lip \d+ face \d+ beam 4$"#,
            options: .regularExpression), text)
        assertMicrophoneStayedOff()
    }
}

/// The camera side of the sentences mode, without a camera.
final class SentenceCaptureTests: XCTestCase {
    private func buffer(width: Int, height: Int, bgra: (Int, Int) -> [UInt8]) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        let made = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(made)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                for (channel, value) in bgra(x, y).enumerated() {
                    base[y * CVPixelBufferGetBytesPerRow(made) + x * 4 + channel] = value
                }
            }
        }
        return made
    }

    func testLumaHasTheReferenceWeightsAndNoRowPadding() throws {
        let colours: [[UInt8]] = [[0, 0, 0, 255], [255, 255, 255, 255], [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255]]
        let image = try buffer(width: 5, height: 2) { x, y in y == 0 ? colours[x] : colours[4 - x] }
        XCTAssertEqual([UInt8](try XCTUnwrap(SentenceFrameProcessor.luma(of: image))),
                       [0, 255, 29, 150, 76, 76, 150, 29, 255, 0])
    }

    func testFramesWithoutAFaceAreSentAndTooFrequentOnesSkipped() throws {
        let image = try buffer(width: 64, height: 48) { _, _ in [90, 90, 90, 255] }
        var frames: [SentenceFrame] = []
        let processor = SentenceFrameProcessor { frames.append($0) }
        for index in 0..<6 { processor.process(image, time: 10 + Double(index) / 60) }
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames.map(\.width), [64, 64, 64])
        XCTAssertEqual(frames.map(\.luma.count), [64 * 48, 64 * 48, 64 * 48])
        XCTAssertTrue(frames.allSatisfy { $0.anchors == nil })
    }

    func testStartWithoutCameraPermissionThrowsAndHoldsNoDevice() {
        let session = SentenceCaptureSession(authorizationStatus: { .denied })
        XCTAssertThrowsError(try session.start()) { XCTAssertEqual($0 as? LipCaptureError, .notAuthorized) }
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(session.camera.captureSession.inputs.isEmpty)
        session.stop()
    }
}
