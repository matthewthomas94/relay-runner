import CoreAudio
import FluidAudio
import XCTest
@testable import relay_runner
@testable import TrueWhisper

/// RR-663: drives the real capture loop with the microphone and the lips at
/// once. A scene is what a person does for a few seconds; it is played into a
/// fake microphone and a fake camera at the same moment.
final class STTBothCaptureTests: XCTestCase {
    private final class Microphone: AudioCaptureBackend, @unchecked Sendable {
        var onConfigurationChange: ((String) -> Void)?
        var error: Error?
        private let lock = NSLock()
        private var handler: (([Float]) -> Void)?

        func start(sampleHandler: @escaping ([Float]) -> Void) throws -> AudioInputRoute {
            if let error { throw error }
            lock.withLock { handler = sampleHandler }
            return AudioInputRoute(deviceID: 1, sampleRate: 48_000, channelCount: 1)
        }

        func stop() { lock.withLock { handler = nil } }
        func play(_ samples: [Float]) { lock.withLock { handler }?(samples) }
    }

    private final class Monitor: DefaultAudioInputMonitoring {
        var onDefaultInputChanged: ((AudioObjectID?) -> Void)?
        func start() throws {}
        func stop() {}
    }

    private final class Camera: SentenceFrameSource, @unchecked Sendable {
        var onFrame: ((SentenceFrame) -> Void)?
        var error: Error?
        private(set) var isRunning = false
        func start() throws {
            if let error { throw error }
            isRunning = true
        }
        func stop() { isRunning = false }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var _lines: [String] = []
        var lines: [String] { lock.withLock { _lines } }
        func append(_ line: String) { lock.withLock { _lines.append(line) } }
    }

    /// Plays the lip-reading service: it finds the phrases of the scene, and
    /// ends one early when asked to.
    private final class Service: LipReadingTransport, @unchecked Sendable {
        var onEvent: (([String: Any]) -> Void)?
        var onClose: (() -> Void)?
        /// Phrases of the scene, in the frames' seconds.
        var phrases: [PhraseArbiter.LipPhrase] = []
        /// Texts of the two parts of a phrase that is ended early.
        var parts: [String] = []
        /// Whether the final texts come.
        var reads = true
        private let queue = DispatchQueue(label: "both-service")
        private let lock = NSLock()
        private var _requests: [[String: Any]] = []
        private var _isRunning = false
        var requests: [[String: Any]] { lock.withLock { _requests } }
        var ops: [String] { requests.compactMap { $0["op"] as? String } }
        var isRunning: Bool { lock.withLock { _isRunning } }

        func start() throws { lock.withLock { _isRunning = true } }
        func stop() { lock.withLock { _isRunning = false } }
        func send(frame: SentenceFrame) {}

        func emit(_ name: String, id: Int = 0, _ fields: [String: Any] = [:]) {
            queue.async { [self] in onEvent?(fields.merging(["event": name, "id": id]) { $1 }) }
        }

        private func micros(_ phrase: PhraseArbiter.LipPhrase) -> [String: Any] {
            ["start": Int(phrase.start * 1e6), "end": Int(phrase.end * 1e6), "text": phrase.text]
        }

        /// What the service says while the phrases are in progress.
        func preview() { for phrase in phrases { emit("partial", id: phrase.id, micros(phrase)) } }

        func send(request: [String: Any]) {
            lock.withLock { _requests.append(request) }
            switch request["op"] as? String {
            case "reset": emit("reset")
            case "end_phrase":
                if let at = (request["at"] as? NSNumber)?.doubleValue, var last = phrases.popLast() {
                    var next = last
                    (last.end, last.text, next.start, next.text, next.id) = (at / 1e6, parts[0], at / 1e6, parts[1], last.id + 1)
                    phrases += [last, next]
                    emit("pending", id: last.id, micros(last))
                    emit("final", id: last.id, ["text": last.text])
                    emit("partial", id: next.id, micros(next))
                }
                emit("boundary", ["op": "end_phrase"])
            case "finish_now":
                for phrase in phrases { emit("pending", id: phrase.id, micros(phrase)) }
                guard reads else { return }
                for phrase in phrases { emit("final", id: phrase.id, ["text": phrase.text]) }
                emit("boundary", ["op": "finish_now"])
            case "format":
                emit("formatted", id: request["id"] as! Int, ["text": (request["text"] as! String).capitalized + "."])
            default: break
            }
        }

        func die() {
            stop()
            queue.async { [self] in onClose?() }
        }
    }

    /// What happens in front of the Mac, in steps of 1/30 s.
    private struct Scene {
        var seconds = 4.0
        /// Seconds in which the mouth moves; nil without a face.
        var mouth: [ClosedRange<Double>]?
        /// Seconds in which there is sound.
        var sound: [ClosedRange<Double>] = []
        /// Until this second the sound comes and goes with the mouth, not evenly.
        var together = 0.0
        var words: [PhraseArbiter.Word] = []

        /// The mouth opens and closes for a while, and rests for a while.
        private static func burst(_ time: Double) -> Bool { time.truncatingRemainder(dividingBy: 1) < 0.5 }

        static let start = 100.0
        static let face: FaceAnchors = {
            let points = { (count: Int, x: Double) in (0..<count).map { CGPoint(x: x + Double($0), y: 0) } }
            var face = FaceAnchors(imageLeftEye: points(6, 0), imageRightEye: points(6, 50), nose: points(8, 20),
                                   outerLips: points(14, 20), innerLips: points(6, 20))!
            (face.lipOpening, face.mouthWidth, face.eyeDistance) = (4, 50, 100)
            return face
        }()

        var frames: [SentenceFrame] {
            (0..<Int(seconds * 30)).map { index in
                let time = Double(index) / 30
                var anchors = mouth == nil ? nil : Self.face
                if mouth?.contains(where: { $0.contains(time) }) == true, Self.burst(time) || time > together, index % 4 < 2 {
                    anchors?.lipOpening = 12
                }
                return SentenceFrame(time: Self.start + time, width: 4, height: 4, luma: Data(count: 16), anchors: anchors)
            }
        }

        var samples: [Float] {
            (0..<Int(seconds * 16_000)).map { index in
                let time = Double(index) / 16_000
                guard sound.contains(where: { $0.contains(time) }), Self.burst(time) || time > together else { return 0.0001 }
                return index % 2 == 0 ? 0.1 : -0.1
            }
        }
    }

    private static func words(_ text: String, from start: Double, to end: Double) -> [PhraseArbiter.Word] {
        let words = text.split(separator: " ")
        let each = (end - start) / Double(words.count)
        return words.enumerated().map { .init(text: String($1), start: start + Double($0) * each, end: start + Double($0 + 1) * each) }
    }

    private static func phrase(_ text: String, from start: Double, to end: Double, id: Int = 1) -> PhraseArbiter.LipPhrase {
        .init(id: id, start: Scene.start + start, end: Scene.start + end, text: text, isFinal: false)
    }

    private var microphone: Microphone!
    private var camera: Camera!
    private var service: Service!
    private var output: Lines!
    private var log: Lines!
    private var delivered: Lines!
    private var deliveredKeys: Lines!
    private var gesture: CapsLockGesture!
    private var keyMonitor: ((NSEvent) -> NSEvent?)?
    private var engine: STTEngine!
    private var scene = Scene()

    override func setUp() {
        super.setUp()
        (microphone, camera, service) = (Microphone(), Camera(), Service())
        (output, log, delivered, deliveredKeys) = (Lines(), Lines(), Lines(), Lines())
        scene = Scene()
    }

    override func tearDown() {
        engine?.stop()
        engine = nil
        gesture = nil
        keyMonitor = nil
        super.tearDown()
    }

    private func start(modelInstalled: Bool = true) async throws {
        let (microphone, camera, service, output, log) = (microphone!, camera!, service!, output!, log!)
        let (delivered, deliveredKeys) = (delivered!, deliveredKeys!)
        var config = SttConfig()
        config.activation_key = "f13"
        config.true_whisper = true
        config.true_whisper_mode = .both
        var dependencies = STTEngineDependencies(
            loadModel: { _, _ in AsrManager() },
            transcribe: { _, _ in XCTFail("not the voice path"); return "" },
            makeCapture: { sampleHandler, isRecording in
                AudioCaptureLifecycle(backend: microphone, routeMonitor: Monitor(), recoveryDelay: 60,
                                      sampleHandler: sampleHandler, isRecording: isRecording)
            },
            makeGesture: { [weak self] key in
                self?.keyMonitor = nil
                let gesture = CapsLockGesture(
                    activationKey: key,
                    globalMonitorInstaller: { _, _ in nil },
                    localMonitorInstaller: { _, handler in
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
        dependencies.transcribeWords = { [weak self] _, audio in
            let heard = Double(audio.count) / 16_000
            return self?.scene.words.filter { $0.end <= heard + 0.01 } ?? []
        }
        dependencies.log = { log.append($0) }
        dependencies.makeSentenceFrameSource = { camera }
        dependencies.makeLipReader = {
            LipReadingClient(isModelInstalled: { modelInstalled }, makeTransport: { service })
        }
        engine = STTEngine(config: config, dependencies: dependencies)
        engine.onTranscriptDelivered = { text, key in
            delivered.append(text)
            deliveredKeys.append(key ?? "none")
        }
        try await engine.start()
        engine.setCaptureAllowed(true)
    }

    private func waitUntil(_ what: String, seconds: Double = 5, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<Int(seconds * 100) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached: \(what)", line: line)
    }

    /// Presses and waits until the media has settled.
    private func press(line: UInt = #line) async throws {
        let serial = engine.recordingStartedSerial
        engine.toggleRecording()
        try await waitUntil("recording", line: line) { engine.recordingStartedSerial == serial + 1 && gesture.isRecording }
        service.emit("ready")
        try await waitUntil("the settled microphone", line: line) { engine.partialTranscription.isEmpty }
    }

    /// Plays the scene into both, as if it had just happened.
    private func play() {
        let (frames, samples) = (scene.frames, scene.samples)
        microphone.play(samples)
        for frame in frames { camera.onFrame?(frame) }
        service.preview()
    }

    private func send(line: UInt = #line) async throws {
        engine.toggleRecording()
        try await waitUntil("the capture's end", line: line) { !engine.isRecording }
    }

    private func captureAndSend(line: UInt = #line) async throws {
        try await start()
        try await press(line: line)
        play()
        try await send(line: line)
        XCTAssertFalse(camera.isRunning, "the camera is off after a capture", line: line)
    }

    private var texts: [String] { output.lines.filter { !$0.hasPrefix("__") } }
    private var reasons: [String] {
        log.lines.compactMap { line in line.range(of: "reason=").map { String(line[$0.upperBound...].components(separatedBy: " seconds=")[0]) } }
    }

    private func doubleTapControl() {
        for flags in [NSEvent.ModifierFlags.control, [], .control, []] {
            _ = keyMonitor?(NSEvent.keyEvent(
                with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59)!)
        }
    }

    private func speakingScene() {
        scene.mouth = [0.5...3.5]
        scene.sound = [0.6...3.4]
        scene.words = Self.words("Open the door, please.", from: 0.7, to: 3.3)
        service.phrases = [Self.phrase("open the door please", from: 0.1, to: 3.8)]
    }

    // MARK: - The table

    func testAgreeingTextsComeFromTheMicrophoneWithoutWaitingForTheLips() async throws {
        speakingScene()
        service.reads = false
        try await captureAndSend()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(delivered.lines, texts)
        XCTAssertEqual(reasons, ["texts agree"])
        XCTAssertFalse(service.ops.contains("format"), "the microphone's text is punctuated already")
        XCTAssertFalse(log.lines.contains { $0.lowercased().contains("door") }, "the log never has the text")
        XCTAssertFalse(engine.usesTrueWhisper)
        XCTAssertTrue(engine.readsLips)
        XCTAssertEqual(engine.voiceInput, .both)
    }

    func testMouthingWithoutASoundComesFromTheLipsFormatted() async throws {
        scene.mouth = [0.5...3.5]
        service.phrases = [Self.phrase("close the window", from: 0.1, to: 3.8)]
        try await captureAndSend()
        XCTAssertEqual(texts, ["Close The Window."])
        XCTAssertEqual(reasons, ["no speech"])
    }

    func testSomeoneElseTalkingWhileTheLipsAreStillSendsNothingAndSaysSo() async throws {
        scene.mouth = []
        scene.sound = [0.6...3.4]
        scene.words = Self.words("did you see the game", from: 0.7, to: 3.3)
        try await captureAndSend()
        XCTAssertEqual(texts, [])
        XCTAssertEqual(reasons, ["mouth still"])
        XCTAssertEqual(engine.statusMessage, "Not sent: your lips did not move")
    }

    func testSpeakingOutOfViewComesFromTheMicrophone() async throws {
        scene.sound = [0.6...3.4]
        scene.words = Self.words("Open the door, please.", from: 0.7, to: 3.3)
        try await captureAndSend()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(reasons, ["face not in view"])
    }

    func testDisagreeingTextsComeFromTheLipsWhenTheMouthIgnoresTheSound() async throws {
        scene.mouth = [0.5...2.2]
        scene.sound = [2.0...3.9]
        scene.words = Self.words("did you see the game", from: 1.9, to: 3.9)
        service.phrases = [Self.phrase("close the window", from: 0.1, to: 3.9)]
        try await captureAndSend()
        XCTAssertEqual(texts, ["Close The Window."])
        XCTAssertEqual(reasons, ["texts disagree, movement does not follow the sound"])
    }

    func testDisagreeingTextsComeFromTheMicrophoneWhenTheMouthFollowsTheSound() async throws {
        speakingScene()
        scene.together = 4
        service.phrases = [Self.phrase("nothing like it at all", from: 0.1, to: 3.8)]
        try await captureAndSend()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(reasons, ["texts disagree, movement follows the sound"])
    }

    func testNothingHeardAndNothingReadSendsNothing() async throws {
        scene.mouth = []
        try await captureAndSend()
        XCTAssertEqual(texts, [])
        XCTAssertEqual(engine.statusMessage, "Nothing heard or read")
    }

    // MARK: - The agent

    /// The controls a recording writes before anything else.
    private var controls: [String] {
        output.lines.filter { $0 == "__TTS_STOP__" || $0.hasPrefix("__VOICE_TARGET__:") }
    }

    func testARecordingStopsPlaybackAndStaysWithTheAgentItStartedWith() async throws {
        speakingScene()
        try await start()
        engine.voiceTargetSessionKey = "session-a"
        try await press()
        engine.voiceTargetSessionKey = "session-b"
        play()
        try await send()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(controls, ["__TTS_STOP__", "__VOICE_TARGET__:session-a"])
        let target = try XCTUnwrap(output.lines.firstIndex(of: "__VOICE_TARGET__:session-a"))
        XCTAssertLessThan(target, try XCTUnwrap(output.lines.firstIndex(of: "Open the door, please.")))
        XCTAssertEqual(deliveredKeys.lines, ["session-a"])
    }

    func testARecordingFromTheWheelGoesToTheAgentAskedFor() async throws {
        speakingScene()
        try await start()
        engine.voiceTargetSessionKey = "session-b"
        engine.toggleRecording(forSessionKey: "session-a")
        try await waitUntil("recording") { engine.recordingStartedSerial == 1 && gesture.isRecording }
        service.emit("ready")
        try await waitUntil("the settled microphone") { engine.partialTranscription.isEmpty }
        play()
        try await send()
        XCTAssertEqual(controls, ["__TTS_STOP__", "__VOICE_TARGET__:session-a"])
        XCTAssertEqual(deliveredKeys.lines, ["session-a"])
    }

    // MARK: - More than one phrase

    func testChangingFromSpeakingToMouthingPartWaySplitsThePhrase() async throws {
        scene.seconds = 6
        scene.mouth = [0.5...5.5]
        scene.sound = [0.6...2.9]
        scene.together = 2.9
        scene.words = Self.words("Open the door.", from: 0.7, to: 2.8)
        service.phrases = [Self.phrase("open the door then close it", from: 0.1, to: 5.9)]
        service.parts = ["open the door", "then close it"]
        try await start()
        try await press()
        play()
        try await waitUntil("the cut") { service.requests.contains { $0["at"] != nil } }
        let at = try XCTUnwrap((service.requests.first { $0["at"] != nil }?["at"] as? NSNumber)?.doubleValue) / 1e6
        XCTAssertEqual(at, Scene.start + 2.9, accuracy: 0.15, "where the speech ended")
        try await waitUntil("the live text") { engine.partialTranscription == "Open the door. then close it" }
        try await send()
        XCTAssertEqual(texts, ["Open the door. Then Close It."])
        XCTAssertEqual(reasons, ["texts agree", "no speech"])
        XCTAssertEqual(service.requests.filter { $0["at"] != nil }.count, 1)
    }

    func testPhrasesAreJoinedInTheOrderTheyWereMade() async throws {
        scene.seconds = 8
        scene.mouth = [0.5...2.5, 5...7]
        scene.sound = [5.1...6.9]
        scene.words = Self.words("Then close it.", from: 5.2, to: 6.8)
        service.phrases = [Self.phrase("open the door", from: 0.1, to: 2.8), Self.phrase("then close it", from: 4.6, to: 7.3, id: 2)]
        try await captureAndSend()
        XCTAssertEqual(texts, ["Open The Door. Then close it."])
        XCTAssertEqual(reasons, ["no speech", "texts agree"])
    }

    func testLiveTextIsTheSourceThatIsAhead() async throws {
        speakingScene()
        let words = scene.words
        scene.words = []
        try await start()
        try await press()
        play()
        try await waitUntil("the lips' preview") { engine.partialTranscription == "open the door please" }
        scene.words = words
        try await waitUntil("the microphone's words") { engine.partialTranscription == "Open the door, please." }
        XCTAssertEqual(texts, [])
        XCTAssertGreaterThan(engine.speechDetectedSerial, 0)
    }

    // MARK: - One side fails

    private func statuses(_ text: String) -> Int { output.lines.filter { $0 == "__STATUS__:\(text)" }.count }

    func testWithoutTheCameraTheCaptureGoesOnWithTheMicrophone() async throws {
        speakingScene()
        camera.error = LipCaptureError.notAuthorized
        try await captureAndSend()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(statuses("True Whisper: camera unavailable. Using the microphone"), 1)
    }

    func testWithoutTheModelTheCaptureGoesOnWithTheMicrophone() async throws {
        speakingScene()
        try await start(modelInstalled: false)
        try await press()
        play()
        try await send()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(statuses("True Whisper: the lip-reading model is not installed. Using the microphone"), 1)
    }

    func testAServiceThatStopsLeavesTheMicrophone() async throws {
        speakingScene()
        // Without the lips' evidence even a still mouth's speech counts.
        scene.mouth = []
        service.phrases = []
        try await start()
        try await press()
        play()
        service.die()
        try await waitUntil("the status") { statuses("True Whisper: lip reading failed. Try again. Using the microphone") == 1 }
        XCTAssertTrue(engine.isRecording)
        XCTAssertFalse(camera.isRunning)
        try await send()
        XCTAssertEqual(texts, ["Open the door, please."])
        XCTAssertEqual(statuses("True Whisper: lip reading failed. Try again. Using the microphone"), 1)
    }

    func testAServiceThatStopsAfterSendingStillLeavesTheMicrophone() async throws {
        speakingScene()
        service.phrases = [Self.phrase("nothing like it at all", from: 0.1, to: 3.8)]
        scene.mouth = [0.5...2.0]
        scene.sound = [2.0...3.9]
        scene.words = Self.words("Open the door, please.", from: 1.9, to: 3.9)
        service.reads = false
        try await start()
        try await press()
        play()
        engine.toggleRecording()
        try await waitUntil("the request") { service.ops.contains("finish_now") }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(engine.isRecording, "it waits for the lips' text")
        service.die()
        try await waitUntil("the text") { !engine.isRecording }
        XCTAssertEqual(texts, ["Open the door, please."])
    }

    func testWithoutAMicrophoneTheCaptureGoesOnWithTheLips() async throws {
        scene.mouth = [0.5...3.5]
        service.phrases = [Self.phrase("close the window", from: 0.1, to: 3.8)]
        microphone.error = AudioCaptureFailure.noInput
        try await start()
        engine.voiceTargetSessionKey = "session-a"
        XCTAssertFalse(engine.isMicrophoneCaptureReady)
        engine.toggleRecording()
        try await waitUntil("recording") { gesture.isRecording && engine.isRecording }
        service.emit("ready")
        try await Task.sleep(for: .milliseconds(100))
        play()
        try await waitUntil("the live text") { engine.partialTranscription == "close the window" }
        try await send()
        XCTAssertEqual(texts, ["Close The Window."])
        XCTAssertEqual(statuses("Microphone unavailable. Reading your lips"), 1)
        XCTAssertEqual(controls, ["__TTS_STOP__", "__VOICE_TARGET__:session-a"])
        XCTAssertEqual(deliveredKeys.lines, ["session-a"])
    }

    func testAMicrophoneThatGoesAwayLeavesTheLipsAndWhatWasHeard() async throws {
        scene.seconds = 8
        scene.mouth = [0.5...2.5, 5...7]
        scene.sound = [0.6...2.4]
        scene.words = Self.words("Open the door.", from: 0.7, to: 2.3)
        service.phrases = [Self.phrase("open the door", from: 0.1, to: 2.8), Self.phrase("then close it", from: 4.6, to: 7.3, id: 2)]
        try await start()
        try await press()
        play()
        try await waitUntil("both phrases") { engine.partialTranscription == "Open the door. then close it" }
        microphone.onConfigurationChange?("device-removed")
        try await waitUntil("the status") { statuses("Microphone unavailable. Reading your lips") == 1 }
        XCTAssertTrue(engine.isRecording, "the capture goes on")
        XCTAssertFalse(output.lines.contains("__CANCEL__"))
        try await send()
        XCTAssertEqual(texts, ["Open the door. Then Close It."])
        XCTAssertEqual(statuses("Microphone unavailable. Reading your lips"), 1)
    }

    func testWithNeitherSideTheCaptureEndsAndSaysWhy() async throws {
        microphone.error = AudioCaptureFailure.noInput
        camera.error = LipCaptureError.notAuthorized
        try await start()
        engine.toggleRecording()
        try await waitUntil("the status") { statuses("No microphone, and True Whisper: camera unavailable") == 1 }
        XCTAssertFalse(engine.isRecording)
        XCTAssertEqual(texts, [])
    }

    // MARK: - Ending

    func testCancelDeliversNothing() async throws {
        speakingScene()
        try await start()
        try await press()
        play()
        doubleTapControl()
        try await waitUntil("the end") { !engine.isRecording }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(texts, [])
        XCTAssertTrue(output.lines.contains("__CANCEL__"))
        XCTAssertTrue(engine.takeCancellation())
        XCTAssertFalse(camera.isRunning)
        XCTAssertFalse(service.ops.contains("finish_now"))

        // The next capture starts clean.
        try await press()
        play()
        try await send()
        XCTAssertEqual(texts, ["Open the door, please."])
    }

    func testEndingTheSessionStopsBothSides() async throws {
        speakingScene()
        try await start()
        try await press()
        engine.setCaptureAllowed(false)
        try await waitUntil("the camera") { !camera.isRunning }
        XCTAssertFalse(service.isRunning)
        XCTAssertFalse(engine.isRecording)
        XCTAssertEqual(texts, [])
    }

    func testTheTutorialConsumesTheTextLocally() async throws {
        speakingScene()
        try await start()
        engine.tutorialActive = true
        try await press()
        play()
        try await send()
        XCTAssertEqual(engine.tutorialTranscriptSerial, 1)
        XCTAssertEqual(texts, [])
    }

    func testDictationIntoTheChatKeepsTheMicrophone() async throws {
        try await start()
        XCTAssertNil(engine.dictationUnavailableReason)
    }
}
